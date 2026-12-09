import MatKit
import SwiftUI

/// The albums – the folders of the libraries – as cards, a folder opening the albums in it and its own photos. An Editor makes, renames and trashes albums here.
struct AlbumsView: View {
    let library: PhotoLibrary
    let api: PhotoAPI
    @Environment(AppModel.self) private var model

    var body: some View {
        NavigationStack {
            Group {
                if library.index.albums.isEmpty {
                    ContentUnavailableView("No albums", systemImage: "rectangle.stack",
                                           description: Text("Every folder with photos is an album in MatPhoto."))
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 24) {
                            ForEach(library.shownLibraries) { lib in
                                let top = library.albums(in: lib.id, below: "")
                                if !top.isEmpty {
                                    VStack(alignment: .leading, spacing: 8) {
                                        if library.shownLibraries.count > 1 {
                                            Text(lib.name)
                                                .font(.title3.weight(.semibold))
                                                .padding(.horizontal)
                                        }

                                        AlbumCards(albums: top, library: library, api: api)
                                    }
                                }
                            }
                        }
                        .padding(.vertical)
                    }
                }
            }
            .navigationTitle(library.filterName ?? String(localized: "Albums"))
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: AlbumEntry.self) { album in
                FolderView(album: album, library: library, api: api)
            }
            .toolbar {
                if LibrarySwitcher.useful(library, model) {
                    ToolbarItem(placement: .topBarLeading) {
                        LibrarySwitcher(library: library)
                    }
                }
                ToolbarItem(placement: .principal) {
                    CollectionsSwitch()
                }
                ToolbarItem(placement: .topBarTrailing) {
                    CollectionsAddMenu(library: library, api: api)
                }
            }
            .refreshable { await library.sync() }
        }
    }
}

/// The one "+" at the top right of Albums and Lists: a menu of what can be made there – a new album, a new list (in which library, when several may get
/// one), an import. What was made shows: a new list switches to the lists, a new album to the albums.
struct CollectionsAddMenu: View {
    let library: PhotoLibrary
    let api: PhotoAPI
    @AppStorage("albums.segment") private var segment = "albums"

    @State private var albumIn: String?
    @State private var listIn: String?
    @State private var name = ""
    @State private var importing = false
    @State private var failure: String?

    private var writable: [Library] {
        library.shownLibraries.filter(\.canWrite)
    }

    var body: some View {
        if library.libraries.contains(where: \.canWrite) {
            Menu {
                choose("New album", systemImage: "rectangle.stack.badge.plus", id: "newAlbum") { albumIn = $0 }
                choose("New list", systemImage: "text.badge.plus", id: "newList") { listIn = $0 }
                Divider()
                Button("Import", systemImage: "tray.and.arrow.down") { importing = true }
                    .accessibilityIdentifier("import")
            } label: {
                Image(systemName: "plus")
            }
            .accessibilityLabel("Add")
            .accessibilityIdentifier("add")
            .alert("New album", isPresented: Binding(get: { albumIn != nil }, set: { if !$0 { albumIn = nil } })) {
                TextField("Name", text: $name)
                Button("Create") {
                    guard let target = albumIn else { return }
                    albumIn = nil
                    let clean = AlbumPath.clean(name)
                    guard !clean.isEmpty else { return }
                    run {
                        try await library.createAlbum(in: target, path: clean)
                        segment = "albums"
                    }
                }
                Button("Cancel", role: .cancel) { albumIn = nil }
            }
            .alert("New list", isPresented: Binding(get: { listIn != nil }, set: { if !$0 { listIn = nil } })) {
                TextField("Name", text: $name)
                Button("Create") {
                    guard let target = listIn else { return }
                    listIn = nil
                    let clean = name.trimmingCharacters(in: .whitespaces)
                    guard !clean.isEmpty else { return }
                    run {
                        try await library.saveList(PhotoList(id: UUID().uuidString.lowercased(), name: clean, description: nil, mediaIds: [], smartFilter: nil,
                                                             updateDate: nil),
                                                   in: target)
                        segment = "lists"
                    }
                }
                Button("Cancel", role: .cancel) { listIn = nil }
            }
            .alert("That did not work", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(failure ?? "")
            }
            .sheet(isPresented: $importing) {
                ImportStartView(library: library, api: api) { importing = false }
            }
        }
    }

    /// One entry, or a submenu of the libraries shown that may get it.
    @ViewBuilder
    private func choose(_ title: LocalizedStringKey, systemImage: String, id: String, start: @escaping (String) -> Void) -> some View {
        if writable.count > 1 {
            Menu(title, systemImage: systemImage) {
                ForEach(writable) { lib in
                    Button(lib.name) {
                        name = ""
                        start(lib.id)
                    }
                }
            }
            .accessibilityIdentifier(id)
        } else if let only = writable.first {
            Button(title, systemImage: systemImage) {
                name = ""
                start(only.id)
            }
            .accessibilityIdentifier(id)
        }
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

struct AlbumCards: View {
    let albums: [AlbumEntry]
    let library: PhotoLibrary
    let api: PhotoAPI

    @State private var renaming: AlbumEntry?
    @State private var newName = ""
    @State private var trashing: AlbumEntry?
    @State private var working = false
    @State private var failure: String?

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 14)], spacing: 18) {
            ForEach(albums) { album in
                NavigationLink(value: album) {
                    VStack(alignment: .leading, spacing: 4) {
                        Color.clear
                            .aspectRatio(1, contentMode: .fit)
                            .overlay {
                                if let cover = cover(of: album) {
                                    RemoteImage(item: cover, kind: .thumb, api: api)
                                } else {
                                    Rectangle()
                                        .fill(Color(.secondarySystemFill))
                                        .overlay { Image(systemName: "folder").font(.largeTitle).foregroundStyle(.secondary) }
                                }
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                        Text(album.name)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text("\(album.photoCount) photos")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("album")
                .contextMenu {
                    if library.canWrite(album.library) {
                        Button("Rename", systemImage: "pencil") {
                            newName = album.name
                            renaming = album
                        }
                        Button("Move to trash", systemImage: "trash", role: .destructive) {
                            trashing = album
                        }
                    }
                }
            }
        }
        .padding(.horizontal)
        .overlay {
            if working {
                ProgressView()
            }
        }
        .alert("Rename album", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Rename") {
                guard let album = renaming else { return }
                let path = AlbumPath.sibling(of: album, named: newName)
                renaming = nil
                guard !AlbumPath.clean(newName).isEmpty, path != album.path else { return }
                run { try await library.renameAlbum(album, to: path) }
            }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
        .confirmationDialog(String(localized: "Move “\(trashing?.name ?? "")” to the trash?"), isPresented: Binding(get: { trashing != nil }, set: { if !$0 { trashing = nil } }),
                            titleVisibility: .visible) {
            Button("Move to trash", role: .destructive) {
                guard let album = trashing else { return }
                trashing = nil
                run { try await library.trashAlbum(album) }
            }
        } message: {
            Text("The folder goes with all its photos and the albums in it into the trash folder of its storage.")
        }
        .alert("That did not work", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
    }

    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        working = true
        Task { @MainActor in
            defer { working = false }
            do {
                try await work()
            } catch {
                failure = error.localizedDescription
            }
        }
    }

    /// The newest photo of the album that is not rejected, else of the first album below it that has one.
    private func cover(of album: AlbumEntry) -> PhotoItem? {
        if let first = library.items(inAlbum: album).first(where: { !$0.media.isRejected }) {
            return first
        }

        let prefix = album.path + "/"
        return library.index.albums.lazy
            .filter { $0.library == album.library && $0.path.hasPrefix(prefix) }
            .compactMap { library.items(inAlbum: $0).first(where: { !$0.media.isRejected }) }
            .first
    }
}

/// "+" of a folder: a new album inside it (at the top of a library it is an entry of `CollectionsAddMenu`).
struct NewAlbumButton: View {
    let library: PhotoLibrary
    let parent: AlbumEntry?

    @State private var target: String?
    @State private var name = ""
    @State private var failure: String?

    private var writable: [Library] {
        if let parent {
            return library.libraries.filter { $0.id == parent.library && $0.canWrite }
        }

        return library.shownLibraries.filter(\.canWrite)
    }

    var body: some View {
        Group {
            if writable.count > 1 {
                Menu {
                    ForEach(writable) { lib in
                        Button(lib.name) { start(lib.id) }
                    }
                } label: {
                    Image(systemName: "plus")
                }
            } else if let only = writable.first {
                Button {
                    start(only.id)
                } label: {
                    Image(systemName: "plus")
                }
            }
        }
        .accessibilityLabel("New album")
        .alert("New album", isPresented: Binding(get: { target != nil }, set: { if !$0 { target = nil } })) {
            TextField("Name", text: $name)
            Button("Create") {
                guard let libraryID = target else { return }
                target = nil
                let clean = AlbumPath.clean(name)
                guard !clean.isEmpty else { return }
                let path = parent.map { "\($0.path)/\(clean)" } ?? clean
                Task { @MainActor in
                    do {
                        try await library.createAlbum(in: libraryID, path: path)
                    } catch {
                        failure = error.localizedDescription
                    }
                }
            }
            Button("Cancel", role: .cancel) { target = nil }
        } message: {
            if let parent {
                Text("Inside “\(parent.name)”.")
            }
        }
        .alert("That did not work", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
    }

    private func start(_ library: String) {
        name = ""
        target = library
    }
}

/// A folder: the albums in it, then its own photos (with "Select").
struct FolderView: View {
    let album: AlbumEntry
    let library: PhotoLibrary
    let api: PhotoAPI
    @AppStorage(RejectedToggle.key) private var hideRejected = false

    var body: some View {
        let children = library.albums(in: album.library, below: album.path)
        let all = library.items(inAlbum: album)
        let items = RejectedToggle.shown(all, hide: hideRejected)
        Group {
            if children.isEmpty && items.isEmpty {
                ContentUnavailableView("This album is empty", systemImage: "photo.on.rectangle",
                                       description: Text(all.isEmpty ? String(localized: "Move photos here: choose them in any grid and tap Move.")
                                                                      : String(localized: "Its photos are rejected and hidden.")))
            } else {
                PhotoBrowser(library: library, api: api, sections: LibraryIndex.sections(of: items), dimRejected: true) {
                    if !children.isEmpty {
                        AlbumCards(albums: children, library: library, api: api)
                            .padding(.vertical, 12)
                    }
                }
            }
        }
        .navigationTitle(album.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NewAlbumButton(library: library, parent: album)
            }
            if all.contains(where: \.media.isRejected) {
                ToolbarItem(placement: .topBarTrailing) {
                    RejectedToggle()
                }
            }
        }
    }
}

/// "Hide rejected" of an album or a list: its rejected photos are shown dimmed, or not at all – remembered on the device for every album and list.
struct RejectedToggle: View {
    nonisolated static let key = "albums.hideRejected"
    @AppStorage(RejectedToggle.key) private var hide = false

    /// The photos of an album or a list as shown: without the rejected ones while they are hidden.
    nonisolated static func shown(_ items: [PhotoItem], hide: Bool) -> [PhotoItem] {
        hide ? LibraryIndex.memories(items) : items
    }

    var body: some View {
        Menu {
            Toggle("Hide rejected", systemImage: "hand.thumbsdown", isOn: $hide)
                .accessibilityIdentifier("hideRejected")
        } label: {
            Image(systemName: "line.3.horizontal.decrease.circle")
        }
        .accessibilityLabel("Filter")
        .accessibilityIdentifier("rejectedMenu")
    }
}

/// The tab Albums: the albums of the libraries or MatPhoto's lists, switched at the top.
struct CollectionsView: View {
    let library: PhotoLibrary
    let api: PhotoAPI
    @AppStorage("albums.segment") private var segment = "albums"

    var body: some View {
        if segment == "lists" {
            ListsView(library: library, api: api)
        } else {
            AlbumsView(library: library, api: api)
        }
    }
}

/// "Albums | Lists" at the top of the tab Albums.
struct CollectionsSwitch: View {
    @AppStorage("albums.segment") private var segment = "albums"

    var body: some View {
        Picker("Show", selection: $segment) {
            Text("Albums").tag("albums")
            Text("Lists").tag("lists")
        }
        .pickerStyle(.segmented)
        .frame(width: 200)
        .accessibilityIdentifier("collectionsSwitch")
    }
}
