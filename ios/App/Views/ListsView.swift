import MatKit
import SwiftUI

/// The lists of MatPhoto: photos of any album collected for a project, shared or the person's own; smart lists gather by a filter.
struct ListsView: View {
    let library: PhotoLibrary
    let api: PhotoAPI
    @Environment(AppModel.self) private var model

    @State private var name = ""
    @State private var renaming: ListEntry?
    @State private var deleting: ListEntry?
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            Group {
                if library.index.lists.isEmpty {
                    NothingToShow(library: library) {
                        ContentUnavailableView("No lists yet", systemImage: "list.bullet.rectangle",
                                               description: Text("A list collects photos from any album for a project, e.g. a birthday. Choose photos in any grid and tap Add to a list."))
                    }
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
                    .matReadableWidth()
                }
            }
            .libraryBanner(library)
            .navigationTitle(library.filterName ?? String(localized: "Lists"))
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: ListEntry.self) { entry in
                ListDetailView(entry: entry, library: library, api: api)
                    .matPushedPage(ground: nil)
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
                    CollectionsAddMenu(library: library, api: api)
                }
            }
            .refreshable { await library.sync() }
            .alert("Rename list", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                TextField("Name", text: $name)
                Button("Rename") {
                    guard let entry = renaming else { return }
                    renaming = nil
                    let clean = name.trimmingCharacters(in: .whitespaces)
                    guard !clean.isEmpty, clean != entry.list.name else { return }
                    run { try await library.renameList(entry, to: clean) }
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
                        if let cover = (entry.list.smartFilter?.asksForRejected ?? false) ? items.first : items.first(where: { !$0.media.isRejected }) {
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
                    .tint(.red)
            }
        }
    }

    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        Task { @MainActor in
            do {
                try await work()
            } catch {
                failure = ErrorText.of(error)
            }
        }
    }
}

/// The photos of one list, newest first, with "Select" (and "Remove from this list" for a plain list).
struct ListDetailView: View {
    let entry: ListEntry
    let library: PhotoLibrary
    let api: PhotoAPI
    @AppStorage(RejectedToggle.key) private var hideRejected = false

    var body: some View {
        let current = library.current(entry) ?? entry
        let all = Self.newestFirst(library.items(inList: current))
        // a smart list of the rejected photos shows them as they are
        let ofRejected = current.list.smartFilter?.asksForRejected ?? false
        let items = ofRejected ? all : RejectedToggle.shown(all, hide: hideRejected)
        Group {
            if items.isEmpty {
                ContentUnavailableView("This list is empty", systemImage: "list.bullet.rectangle",
                                       description: Text(!all.isEmpty ? String(localized: "All photos here are rejected and hidden.")
                                                         : current.list.isSmart ? String(localized: "No photo matches its filter yet.") : String(localized: "Choose photos in any grid and tap Add to a list.")))
            } else {
                PhotoBrowser(library: library, api: api, sections: LibraryIndex.sections(of: items), list: current, dimRejected: !ofRejected)
            }
        }
        .navigationTitle(current.list.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !ofRejected && all.contains(where: \.media.isRejected) {
                ToolbarItem(placement: .topBarTrailing) {
                    RejectedToggle()
                }
            }
        }
    }

    private static func newestFirst(_ items: [PhotoItem]) -> [PhotoItem] {
        var items = items
        LibraryIndex.sort(&items)
        return items
    }
}
