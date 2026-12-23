import MatKit
import SwiftUI

/// The trash of a library: what was put there (here, in MatPhoto or by another device), brought back to where it was, or deleted for good.
struct TrashView: View {
    let library: PhotoLibrary
    let lib: Library

    @State private var items: [TrashItem] = []
    @State private var loaded = false
    /// Why the trash could not be read, while nothing of it is known.
    @State private var unread: String?
    @State private var selection: Set<String> = []
    @State private var editMode: EditMode = .inactive
    @State private var confirmEmpty = false
    @State private var working = false
    @State private var progress: WorkProgress?
    @State private var failure: String?

    /// "Restore" and "Empty trash".
    private var hasBottomBar: Bool { lib.canWrite && !items.isEmpty }

    var body: some View {
        Group {
            if !loaded, let unread {
                FailedPage(text: unread) {
                    self.unread = nil
                    await load()
                }
            } else if loaded && items.isEmpty {
                ContentUnavailableView("The trash is empty", systemImage: "trash", description: Text("Photos you move to the trash wait here until it is emptied."))
            } else {
                List(selection: $selection) {
                    ForEach(items) { item in
                        TrashRow(item: item, library: lib.name)
                            .swipeActions(edge: .leading) {
                                if lib.canWrite && !working {
                                    Button("Restore", systemImage: "arrow.uturn.backward") { restore([item.id]) }
                                        .tint(.green)
                                }
                            }
                    }
                }
                .matReadableWidth()
                .matGroupedBackground()
                .environment(\.editMode, $editMode)
            }
        }
        .overlay {
            if working {
                WorkingOverlay(progress: progress)
            } else if !loaded && unread == nil {
                ProgressView()
            }
        }
        .navigationTitle(String(localized: "Trash of \(lib.name)"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if hasBottomBar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(editMode.isEditing ? "Done" : "Select") {
                        editMode = editMode.isEditing ? .inactive : .active
                        selection = []
                    }
                    .disabled(working)
                }
                ToolbarItemGroup(placement: .bottomBar) {
                    if editMode.isEditing {
                        Button("Restore") { restore(Array(selection)) }
                            .disabled(selection.isEmpty || working)
                    }
                    Spacer()
                    Button("Empty trash", role: .destructive, action: askToEmpty)
                        .disabled(working)
                }
            }
        }
        // (the tab bar of the phone would lie over "Empty trash")
        .toolbar(hasBottomBar ? .hidden : .visible, for: .tabBar)
        .onAppear { library.moves.hasBottomBar = hasBottomBar }
        .onChange(of: hasBottomBar) { _, has in library.moves.hasBottomBar = has }
        .onDisappear { library.moves.hasBottomBar = false }
        .task { await load() }
        // ("Undo" of the bar, or something put there: the page shows what is in the trash now)
        .onChange(of: library.moves.trashCounts[lib.id]) { _, count in
            if count == nil && loaded { Task { await load() } }
        }
        .refreshable { await load() }
        .confirmationDialog("Empty the trash?", isPresented: $confirmEmpty, titleVisibility: .visible) {
            Button("Delete \(items.count) photos for good", role: .destructive) {
                run { try await library.emptyTrash(of: lib.id, items) }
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

    /// Answers whether the page shows the trash as it is now.
    @discardableResult
    private func load() async -> Bool {
        do {
            items = try await library.trashItems(of: lib.id).sorted { $0.deletedDate > $1.deletedDate }
        } catch {
            // the page went before the answer came: it loads again when it is back
            guard let text = ErrorText.of(error) else { return false }
            if loaded {
                failure = text
            } else {
                unread = text
            }

            return false
        }

        unread = nil
        loaded = true
        library.moves.trashCounts[lib.id] = items.count
        return true
    }

    /// Everything goes that is in the trash by then, also what others have put there since the page was loaded: it is read again, and the question names the number
    /// of now.
    private func askToEmpty() {
        working = true
        progress = nil
        Task { @MainActor in
            defer { working = false }
            confirmEmpty = await load() && !items.isEmpty
        }
    }

    private func restore(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        run { try await library.restore(ids, in: lib.id) { progress = $0 } }
    }

    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        working = true
        progress = nil
        Task { @MainActor in
            defer { working = false }
            do {
                try await work()
                editMode = .inactive
                selection = []
            } catch {
                failure = ErrorText.of(error)
            }

            await load()
            // what came back is no longer chosen: the same again brings the rest
            selection.formIntersection(items.map(\.id))
        }
    }
}

struct TrashRow: View {
    let item: TrashItem
    /// The name of the library.
    let library: String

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

    /// The album it came from (its path without the file); at the top of the library that is the one called like it.
    private var folder: String {
        guard let slash = item.originalPath.lastIndex(of: "/") else { return library }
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
