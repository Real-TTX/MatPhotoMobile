import MatKit
import SwiftUI

/// The lists of MatPhoto: photos of any album collected for a project, shared or the person's own; smart lists gather by a filter.
struct ListsView: View {
    let library: PhotoLibrary
    let api: PhotoAPI
    @Environment(AppModel.self) private var model

    @State private var creatingIn: String?
    @State private var name = ""
    @State private var renaming: ListEntry?
    @State private var deleting: ListEntry?
    @State private var failure: String?

    private var writable: [Library] {
        library.shownLibraries.filter(\.canWrite)
    }

    var body: some View {
        NavigationStack {
            Group {
                if library.index.lists.isEmpty {
                    ContentUnavailableView("No lists yet", systemImage: "list.bullet.rectangle",
                                           description: Text("A list collects photos from any album for a project, e.g. a birthday. Choose photos in any grid and tap Add to a list."))
                } else {
                    List {
                        ForEach(library.shownLibraries) { lib in
                            let lists = library.index.lists.filter { $0.library == lib.id }
                            if !lists.isEmpty {
                                Section {
                                    ForEach(lists) { entry in
                                        row(entry)
                                    }
                                } header: {
                                    if library.shownLibraries.count > 1 {
                                        Text(lib.name)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle(library.filterName ?? String(localized: "Lists"))
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: ListEntry.self) { entry in
                ListDetailView(entry: entry, library: library, api: api)
            }
            .toolbar {
                ToolbarItem(placement: .principal) {
                    CollectionsSwitch()
                }
                if LibrarySwitcher.useful(library, model) {
                    ToolbarItem(placement: .topBarLeading) {
                        LibrarySwitcher(library: library)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if writable.count > 1 {
                        Menu {
                            ForEach(writable) { lib in
                                Button(lib.name) { startNew(in: lib.id) }
                            }
                        } label: {
                            Image(systemName: "plus")
                        }
                        .accessibilityLabel("New list")
                    } else if let only = writable.first {
                        Button {
                            startNew(in: only.id)
                        } label: {
                            Image(systemName: "plus")
                        }
                        .accessibilityLabel("New list")
                    }
                }
            }
            .refreshable { await library.sync() }
            .alert("New list", isPresented: Binding(get: { creatingIn != nil }, set: { if !$0 { creatingIn = nil } })) {
                TextField("Name", text: $name)
                Button("Create") {
                    guard let target = creatingIn else { return }
                    creatingIn = nil
                    let clean = name.trimmingCharacters(in: .whitespaces)
                    guard !clean.isEmpty else { return }
                    run {
                        try await library.saveList(PhotoList(id: UUID().uuidString.lowercased(), name: clean, description: nil, mediaIds: [], smartFilter: nil, updateDate: nil),
                                                   in: target)
                    }
                }
                Button("Cancel", role: .cancel) { creatingIn = nil }
            }
            .alert("Rename list", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                TextField("Name", text: $name)
                Button("Rename") {
                    guard let entry = renaming else { return }
                    renaming = nil
                    let clean = name.trimmingCharacters(in: .whitespaces)
                    guard !clean.isEmpty, clean != entry.list.name else { return }
                    var list = entry.list
                    list.name = clean
                    run { try await library.saveList(list, in: entry.library) }
                }
                Button("Cancel", role: .cancel) { renaming = nil }
            }
            .confirmationDialog(String(localized: "Delete the list “\(deleting?.list.name ?? "")”?"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                                titleVisibility: .visible) {
                Button("Delete list", role: .destructive) {
                    guard let entry = deleting else { return }
                    deleting = nil
                    run { try await library.deleteList(entry) }
                }
            } message: {
                Text("Its photos stay in their albums.")
            }
            .alert("That did not work", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(failure ?? "")
            }
        }
    }

    private func row(_ entry: ListEntry) -> some View {
        let items = library.items(inList: entry)
        return NavigationLink(value: entry) {
            HStack(spacing: 12) {
                Color.clear
                    .frame(width: 52, height: 52)
                    .overlay {
                        if let cover = items.first {
                            RemoteImage(item: cover, kind: .thumb, api: api)
                        } else {
                            Rectangle()
                                .fill(Color(.secondarySystemFill))
                                .overlay { Image(systemName: "photo.on.rectangle").foregroundStyle(.secondary) }
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.list.name)
                        .lineLimit(1)
                    HStack(spacing: 4) {
                        if entry.list.isSmart {
                            Image(systemName: "sparkles")
                            Text("Smart list")
                            Text("·")
                        }
                        Text("\(items.count) photos")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
        }
        .accessibilityIdentifier("list")
        .swipeActions {
            if library.canWrite(entry.library) {
                Button("Delete", systemImage: "trash", role: .destructive) { deleting = entry }
                Button("Rename", systemImage: "pencil") {
                    name = entry.list.name
                    renaming = entry
                }
            }
        }
        .contextMenu {
            if library.canWrite(entry.library) {
                Button("Rename", systemImage: "pencil") {
                    name = entry.list.name
                    renaming = entry
                }
                Button("Delete list", systemImage: "trash", role: .destructive) { deleting = entry }
            }
        }
    }

    private func startNew(in library: String) {
        name = ""
        creatingIn = library
    }

    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        Task { @MainActor in
            do {
                try await work()
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}

/// The photos of one list, newest first, with "Select" (and "Remove from this list" for a plain list).
struct ListDetailView: View {
    let entry: ListEntry
    let library: PhotoLibrary
    let api: PhotoAPI

    var body: some View {
        let current = library.current(entry) ?? entry
        let items = Self.newestFirst(library.items(inList: current))
        Group {
            if items.isEmpty {
                ContentUnavailableView("This list is empty", systemImage: "list.bullet.rectangle",
                                       description: Text(current.list.isSmart ? String(localized: "No photo matches its filter yet.") : String(localized: "Choose photos in any grid and tap Add to a list.")))
            } else {
                PhotoBrowser(library: library, api: api, sections: LibraryIndex.sections(of: items), list: current)
            }
        }
        .navigationTitle(current.list.name)
        .navigationBarTitleDisplayMode(.inline)
    }

    private static func newestFirst(_ items: [PhotoItem]) -> [PhotoItem] {
        var items = items
        LibraryIndex.sort(&items)
        return items
    }
}
