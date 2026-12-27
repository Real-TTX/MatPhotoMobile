import MatKit
import SwiftUI

/// The albums – the folders of the libraries – as cards, the newest first, a folder opening the albums in it and its own photos. An Editor makes, renames, moves,
/// merges and trashes albums here. A search goes over all of them; at the end wait the rejected photos and the trash.
struct AlbumsView: View {
    let library: PhotoLibrary
    let api: PhotoAPI
    @Environment(AppModel.self) private var model
    @WideLayout private var wide
    @State private var path = NavigationPath()
    @State private var search = ""

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if library.index.albums.isEmpty {
                    NothingToShow(library: library) {
                        ContentUnavailableView("No albums", systemImage: "rectangle.stack",
                                               description: Text("Every folder with photos is an album in MatPhoto."))
                    }
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 24) {
                            if AlbumChoices.words(search).isEmpty {
                                all
                            } else {
                                found
                            }
                        }
                        .padding(.vertical)
                    }
                    .pageSearch($search, prompt: Text("Search albums"))
                }
            }
            .waitingLine()
            .libraryBanner(library)
            .collectionsSwitch(on: Color(.systemBackground))
            .navigationTitle(library.filterName ?? String(localized: "Albums"))
            .navigationBarTitleDisplayMode(.inline)
            .solidBar(Color(.systemBackground))
            .navigationDestination(for: AlbumEntry.self) { album in
                FolderView(album: album, library: library, api: api)
                    .matPushedPage(ground: nil)
            }
            .toolbar {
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
        }
        // the album photos have just gone into, tapped in the bar
        .onChange(of: library.moves.opening, initial: true) { _, album in
            guard let album else { return }
            path = NavigationPath([album])
            library.moves.opening = nil
        }
    }

    @ViewBuilder
    private var all: some View {
        ForEach(library.shownLibraries) { lib in
            let top = library.topAlbums(of: lib.id)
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

        if !wide {
            SetAsideRows(library: library)
        }
    }

    @ViewBuilder
    private var found: some View {
        let hits = library.albums(matching: search)
        if hits.isEmpty {
            ContentUnavailableView.search(text: search)
        } else {
            AlbumCards(albums: hits, library: library, api: api, showsFolder: true)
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
                    guard !AlbumPath.named(name).isEmpty else { return }
                    run {
                        try await library.createAlbum(name, in: target)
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
                        try await library.createList(clean, in: target)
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
            .closesForLinks { importing = false }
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
                failure = ErrorText.of(error)
            }
        }
    }
}

struct AlbumCards: View {
    let albums: [AlbumEntry]
    let library: PhotoLibrary
    let api: PhotoAPI
    /// A search shows albums of every folder: below the name stands which.
    var showsFolder = false

    @State private var action = AlbumAction()

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 14, alignment: .top)], spacing: 18) {
            ForEach(albums) { album in
                AlbumCard(album: album, library: library, api: api, folder: showsFolder ? album.parent : "", action: action)
            }
        }
        .padding(.horizontal)
        .albumActions(action, of: library)
    }
}

/// An album with its newest photo, its name and "…". Photos can be dropped on it.
private struct AlbumCard: View {
    let album: AlbumEntry
    let library: PhotoLibrary
    let api: PhotoAPI
    let folder: String
    let action: AlbumAction
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let mayChange = library.canChange(album)
        // (large letters: the name has the whole width, else its date was broken in two)
        let large = typeSize.isAccessibilitySize
        VStack(alignment: .leading, spacing: 4) {
            if mayChange {
                // links, the picture and the words: "…" stands beside the words, not on a link
                link { cover }
                if large { link { words { name } }.accessibilityHidden(true) }
                HStack(alignment: .top, spacing: 0) {
                    // (VoiceOver has them with the picture)
                    link {
                        words {
                            if !large { name }
                            facts
                        }
                    }
                    .accessibilityHidden(true)
                    Menu {
                        AlbumMenuItems(album: album, library: library, action: action)
                    } label: {
                        Image(systemName: "ellipsis")
                            .foregroundStyle(MatTheme.orchidText)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    // (into the gap between the cards: the words keep their room)
                    .padding(.trailing, -8)
                    .accessibilityLabel(Text("More for “\(album.name)”"))
                    .accessibilityIdentifier("albumMenu")
                }
            } else {
                link {
                    VStack(alignment: .leading, spacing: 4) {
                        cover
                        words {
                            name
                            facts
                        }
                    }
                    .contentShape(Rectangle())
                }
            }
        }
        .contextMenu {
            if mayChange { AlbumMenuItems(album: album, library: library, action: action) }
        }
        .albumDrop(album, library)
    }

    private func link(@ViewBuilder _ label: () -> some View) -> some View {
        NavigationLink(value: album, label: label)
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: spoken))
            .accessibilityIdentifier("album")
    }

    private var cover: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let cover = library.cover(of: album) {
                    RemoteImage(item: cover, kind: .thumb, api: api)
                } else {
                    Rectangle()
                        .fill(Color(.secondarySystemFill))
                        .overlay { Image(systemName: "folder").font(.largeTitle).foregroundStyle(.secondary) }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))
            // (the photo is larger than its square: a tap beside it opened the album next to it)
            .contentShape(Rectangle())
    }

    private func words(@ViewBuilder _ lines: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 2, content: lines)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
    }

    private var name: some View {
        Text(library.name(of: album))
            .font(.subheadline.weight(.medium))
            .foregroundStyle(.primary)
            .lineLimit(typeSize.isAccessibilitySize ? 4 : 2)
    }

    @ViewBuilder
    private var facts: some View {
        if !folder.isEmpty {
            Text(folder)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        Text("\(album.photoCount) photos")
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    private var spoken: String {
        [library.name(of: album), folder, String(localized: "\(album.photoCount) photos")].filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

/// A folder: the albums in it, then its own photos (with "Select"). Renamed, moved or merged while it is open it shows the album it is now; gone into the trash it
/// closes.
struct FolderView: View {
    let opened: AlbumEntry
    let library: PhotoLibrary
    let api: PhotoAPI
    @AppStorage(RejectedToggle.key) private var hideRejected = false
    @Environment(\.dismiss) private var dismiss
    @State private var action = AlbumAction()
    @State private var isAdding = false
    @State private var isNaming = false
    @State private var name = ""

    init(album: AlbumEntry, library: PhotoLibrary, api: PhotoAPI) {
        opened = album
        self.library = library
        self.api = api
    }

    var body: some View {
        let now = library.follow(opened)
        let album = now ?? opened
        let children = library.albums(below: album)
        let all = library.items(inAlbum: album)
        let items = RejectedToggle.shown(all, hide: hideRejected)
        let mayAdd = library.canWrite(album.library) && !album.isTop
        let hasRejected = all.contains(where: \.media.isRejected)
        Group {
            if children.isEmpty && items.isEmpty {
                ContentUnavailableView {
                    Label("This album is empty", systemImage: "photo.on.rectangle")
                } description: {
                    if !all.isEmpty { Text("All photos here are rejected and hidden.") }
                } actions: {
                    if all.isEmpty && mayAdd {
                        Button("Add photos") { isAdding = true }
                            .buttonStyle(.borderedProminent)
                            .tint(MatTheme.orchid)
                    }
                }
            } else {
                PhotoBrowser(library: library, api: api, sections: LibraryIndex.sections(of: items), dimRejected: true) {
                    if !children.isEmpty {
                        AlbumCards(albums: children, library: library, api: api)
                            .padding(.vertical, 12)
                    }
                }
            }
        }
        .navigationTitle(library.name(of: album))
        // (beside the buttons of a phone only the date of "2026.12.24 Christmas" had room)
        .pageBar(Color(.systemBackground), title: library.moves.choosing ? .inline : .large)
        .toolbar {
            if !library.moves.choosing {
                if mayAdd {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { isAdding = true } label: { Image(systemName: "plus") }
                            .accessibilityLabel("Add photos")
                            .accessibilityIdentifier("addPhotosToAlbum")
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Button("Add photos", systemImage: "photo.badge.plus") { isAdding = true }
                            Button("New album", systemImage: "rectangle.stack.badge.plus") {
                                name = ""
                                isNaming = true
                            }
                            .accessibilityIdentifier("newAlbumInside")
                            // (no button of its own beside "+" and "…": on the phone the name of the album would have no room)
                            if hasRejected {
                                Divider()
                                Toggle("Hide rejected", systemImage: "hand.thumbsdown", isOn: $hideRejected)
                                    .accessibilityIdentifier("hideRejected")
                            }
                            if library.canChange(album) {
                                Divider()
                                AlbumMenuItems(album: album, library: library, action: action)
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                        .accessibilityLabel("More")
                        .accessibilityIdentifier("folderMenu")
                    }
                }
                if hasRejected && !mayAdd {
                    ToolbarItem(placement: .topBarTrailing) {
                        RejectedToggle()
                    }
                }
            }
        }
        .albumActions(action, of: library)
        .alert("New album", isPresented: $isNaming) {
            TextField("Name", text: $name)
            Button("Create") {
                guard !AlbumChoices.name(name).isEmpty else { return }
                Task { @MainActor in
                    do {
                        try await library.createAlbum(name, in: album.library, below: album)
                    } catch {
                        action.failure = ErrorText.of(error)
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Inside “\(album.name)”.")
        }
        .sheet(isPresented: $isAdding) {
            AddPhotosView(album: album, library: library, api: api)
        }
        .closesForLinks { isAdding = false }
        .onChange(of: now == nil) { _, isGone in
            if isGone { dismiss() }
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

/// The tab Albums: the albums of the libraries or MatPhoto's lists, switched below the bar.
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

extension View {
    /// "Albums | Lists" below the bar of the tab Albums. On a wide screen each has its row in the sidebar.
    func collectionsSwitch(on ground: Color) -> some View { modifier(CollectionsSwitch(ground: ground)) }
}

/// (never in the bar: since iOS 26 a segmented control has a glass of its own there and stuck out of the group, over the buttons beside it)
private struct CollectionsSwitch: ViewModifier {
    let ground: Color
    @WideLayout private var wide
    @AppStorage("albums.segment") private var segment = "albums"

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .top, spacing: 0) {
            if !wide {
                Picker("Show", selection: $segment) {
                    Text("Albums").tag("albums")
                    Text("Lists").tag("lists")
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("collectionsSwitch")
                .padding(.horizontal)
                .padding(.vertical, 6)
                .background(ground, ignoresSafeAreaEdges: .horizontal)
            }
        }
    }
}
