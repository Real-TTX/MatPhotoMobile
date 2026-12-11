import MatKit
import SwiftUI

/// The trash of a library: what was put there (here, in MatPhoto or by another device), brought back to where it was, or deleted for good.
struct TrashView: View {
    let library: PhotoLibrary
    let lib: Library

    @State private var items: [TrashItem] = []
    @State private var loaded = false
    @State private var selection: Set<String> = []
    @State private var editMode: EditMode = .inactive
    @State private var confirmEmpty = false
    @State private var working = false
    @State private var failure: String?

    var body: some View {
        Group {
            if loaded && items.isEmpty {
                ContentUnavailableView("The trash is empty", systemImage: "trash", description: Text("Photos you move to the trash wait here until it is emptied."))
            } else {
                List(selection: $selection) {
                    ForEach(items) { item in
                        TrashRow(item: item)
                            .swipeActions(edge: .leading) {
                                if lib.canWrite {
                                    Button("Restore", systemImage: "arrow.uturn.backward") { restore([item.id]) }
                                        .tint(.green)
                                }
                            }
                    }
                }
                .matReadableWidth()
                .environment(\.editMode, $editMode)
            }
        }
        .overlay {
            if !loaded || working {
                ProgressView()
            }
        }
        .navigationTitle(String(localized: "Trash of \(lib.name)"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if lib.canWrite && !items.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(editMode.isEditing ? "Done" : "Select") {
                        editMode = editMode.isEditing ? .inactive : .active
                        selection = []
                    }
                }
                ToolbarItemGroup(placement: .bottomBar) {
                    if editMode.isEditing {
                        Button("Restore") { restore(Array(selection)) }
                            .disabled(selection.isEmpty)
                    }
                    Spacer()
                    Button("Empty trash", role: .destructive) { confirmEmpty = true }
                }
            }
        }
        .task { await load() }
        .refreshable { await load() }
        .confirmationDialog("Empty the trash?", isPresented: $confirmEmpty, titleVisibility: .visible) {
            Button("Delete \(items.count) photos for good", role: .destructive) {
                run { try await library.emptyTrash(of: lib.id) }
            }
        } message: {
            Text("They are deleted from the storage. This cannot be undone.")
        }
        .alert("That did not work", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
    }

    private func load() async {
        do {
            items = try await library.trashItems(of: lib.id).sorted { $0.deletedDate > $1.deletedDate }
        } catch {
            failure = error.localizedDescription
        }

        loaded = true
    }

    private func restore(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        run { try await library.restore(ids, in: lib.id) }
    }

    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        working = true
        Task { @MainActor in
            defer { working = false }
            do {
                try await work()
                editMode = .inactive
                selection = []
            } catch {
                failure = error.localizedDescription
            }

            await load()
        }
    }
}

struct TrashRow: View {
    let item: TrashItem

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: item.kind == "video" ? "video" : "photo")
                .foregroundStyle(.secondary)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.fileName)
                    .lineLimit(1)
                Text(folder)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text(facts)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// The album it came from (its path without the file).
    private var folder: String {
        guard let slash = item.originalPath.lastIndex(of: "/") else { return "–" }
        return String(item.originalPath[..<slash])
    }

    private var facts: String {
        let size = ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file)
        guard let date = Self.date(item.deletedDate) else { return size }
        return "\(date.formatted(date: .abbreviated, time: .shortened)) · \(size)"
    }

    static func date(_ text: String) -> Date? {
        let plain = ISO8601DateFormatter()
        if let date = plain.date(from: text) {
            return date
        }

        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: text)
    }
}
