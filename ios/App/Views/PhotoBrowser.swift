import MatKit
import SwiftUI
import UniformTypeIdentifiers

/// Photos day by day in a grid, with "Select" and what the chosen ones may get: onto a list, into another album, into the trash (in a list also off it).
/// Opens the viewer. The timeline, an album and a list show their photos through it; `header` goes above the grid (the albums inside an album). A long
/// grid has the scrubber of months and years at its right edge (`TimelineScrubber`).
struct PhotoBrowser<Header: View>: View {
    let library: PhotoLibrary
    let api: PhotoAPI
    let sections: [DaySection]
    var list: ListEntry?
    /// An album or a list: its rejected photos are shown dimmed.
    var dimRejected = false
    @ViewBuilder var header: () -> Header

    @AppStorage("timeline.columns") private var columns = 4
    @WideLayout private var wide
    /// The width of the grid: on a wide screen more columns of the size of the phone's (`MatLayout.columns`), not larger tiles.
    @State private var width: CGFloat = 0
    @State private var selecting = false
    @State private var selection: Set<String> = []
    @State private var opened: PhotoItem?
    @State private var moving: MoveRequest?
    @State private var naming: [PhotoItem]?
    @State private var listName = ""
    @State private var confirmTrash = false
    @State private var working = false
    @State private var failure: String?
    /// Where the grid is scrolled, for the scrubber at the right edge (only the scrubber reads it while scrolling).
    @State private var scrubber = ScrubberState()

    init(library: PhotoLibrary, api: PhotoAPI, sections: [DaySection], list: ListEntry? = nil, dimRejected: Bool = false,
         @ViewBuilder header: @escaping () -> Header = { EmptyView() }) {
        self.library = library
        self.api = api
        self.sections = sections
        self.list = list
        self.dimRejected = dimRejected
        self.header = header
    }

    /// The columns shown: the size chosen (Large, Medium, Small) on a phone; as many of that size as fit on a wide screen.
    private var shownColumns: Int {
        wide ? MatLayout.columns(columns, width: width) : columns
    }

    private var chosen: [PhotoItem] {
        sections.flatMap(\.items).filter { selection.contains($0.id) }
    }

    /// The one library of the chosen photos (an album or a list belongs to one); nil when they come from several.
    private var chosenLibrary: String? {
        let libraries = Set(chosen.map(\.library))
        return libraries.count == 1 ? libraries.first : nil
    }

    private var mayChange: Bool {
        !selection.isEmpty && Set(chosen.map(\.library)).allSatisfy(library.canWrite)
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                header()
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: shownColumns), spacing: 2, pinnedViews: [.sectionHeaders]) {
                    ForEach(sections) { section in
                        Section {
                            ForEach(section.items) { item in
                                ThumbnailTile(item: item, api: api, dimRejected: dimRejected)
                                    .overlay(alignment: .bottomLeading) {
                                        if selecting {
                                            SelectionMark(on: selection.contains(item.id))
                                        }
                                    }
                                    .onTapGesture { tap(item) }
                                    .hoverEffect(.highlight)
                                    .modifier(PhotoDragSource(item: item, api: api, enabled: wide && !selecting))
                                    .contextMenu {
                                        if !selecting && library.canWrite(item.library) {
                                            RejectButton(rejected: item.media.isRejected) {
                                                run { try await library.setRejected(item, !item.media.isRejected) }
                                            }
                                        }
                                    }
                                    .accessibilityIdentifier("tile")
                                    .accessibilityAddTraits(selection.contains(item.id) ? .isSelected : [])
                            }
                        } header: {
                            DayHeader(section: section)
                                .id(section.id)
                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { scrubber.measured(dayHeader: $0) }
                        }
                    }
                }
                .scrubberContent(scrubber)
            }
            .scrubberScroll(scrubber)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .scrollIndicators(scrubber.available ? .hidden : .automatic)
            .overlay {
                // the months and years at the right edge; a jump goes to the newest day of a month (its header, pinned at the top)
                TimelineScrubber(sections: sections, columns: shownColumns, state: scrubber) { day in
                    proxy.scrollTo(day, anchor: .top)
                }
            }
        }
        .toolbar {
            if !sections.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(selecting ? "Done" : "Select") {
                        selecting.toggle()
                        selection = []
                    }
                    .accessibilityIdentifier("select")
                }
            }

            if selecting {
                ToolbarItemGroup(placement: .bottomBar) {
                    actions
                }
            }
        }
        .toolbar(selecting ? .hidden : .visible, for: .tabBar)
        .overlay {
            if working {
                ProgressView()
                    .controlSize(.large)
                    .padding(24)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            }
        }
        .fullScreenCover(item: $opened) { item in
            ViewerView(library: library, items: sections.flatMap(\.items), start: item, api: api, list: list)
        }
        .sheet(item: $moving) { request in
            AlbumPicker(albums: library.index.albums.filter { $0.library == request.library }) { path in
                run { try await library.move(request.items, toAlbum: path, in: request.library) }
            }
        }
        .confirmationDialog(selection.count == 1 ? String(localized: "Move this photo to the trash?") : String(localized: "Move \(selection.count) photos to the trash?"),
                            isPresented: $confirmTrash, titleVisibility: .visible) {
            Button("Move to trash", role: .destructive) {
                let items = chosen
                run { try await library.trash(items) }
            }
        } message: {
            Text("They go into the trash folder of their storage. You get them back under Settings › Trash.")
        }
        .alert("New list", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
            TextField("Name", text: $listName)
            Button("Create") {
                let items = naming ?? []
                let name = listName.trimmingCharacters(in: .whitespaces)
                naming = nil
                guard let target = Set(items.map(\.library)).first, !name.isEmpty else { return }
                run {
                    let list = PhotoList(id: UUID().uuidString.lowercased(), name: name, description: nil, mediaIds: items.map(\.media.id), smartFilter: nil, updateDate: nil)
                    try await library.saveList(list, in: target)
                }
            }
            Button("Cancel", role: .cancel) { naming = nil }
        }
        .alert("That did not work", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
    }

    @ViewBuilder
    private var actions: some View {
        Text(selection.count == 1 ? String(localized: "1 selected") : String(localized: "\(selection.count) selected"))
            .font(.subheadline)
            .fixedSize()

        Spacer()

        if let list, !list.list.isSmart {
            Button {
                let items = chosen
                run { try await library.remove(items, from: list) }
            } label: {
                Label("Remove from this list", systemImage: "minus.circle")
            }
            .disabled(!mayChange)
        }

        Menu {
            if let target = chosenLibrary {
                ForEach(library.index.lists.filter { $0.library == target && !$0.list.isSmart }) { entry in
                    Button(entry.list.name) {
                        let items = chosen
                        run { try await library.add(items, to: entry) }
                    }
                }
            }

            Button("New list …", systemImage: "plus") {
                listName = ""
                naming = chosen
            }
        } label: {
            Label("Add to a list", systemImage: "text.badge.plus")
        }
        .disabled(!mayChange || chosenLibrary == nil)
        .accessibilityIdentifier("addToList")

        Button {
            if let target = chosenLibrary {
                moving = MoveRequest(library: target, items: chosen)
            }
        } label: {
            Label("Move", systemImage: "folder")
        }
        .disabled(!mayChange || chosenLibrary == nil)
        .accessibilityIdentifier("move")

        Button(role: .destructive) {
            confirmTrash = true
        } label: {
            Label("Move to trash", systemImage: "trash")
        }
        .disabled(!mayChange)
        .accessibilityIdentifier("trash")
    }

    private func tap(_ item: PhotoItem) {
        guard selecting else {
            opened = item
            return
        }

        if selection.contains(item.id) {
            selection.remove(item.id)
        } else {
            selection.insert(item.id)
        }
    }

    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        working = true
        Task { @MainActor in
            defer { working = false }
            do {
                try await work()
                selecting = false
                selection = []
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}

/// "Reject" or "Undo rejection" of a photo (the context menu of a tile, the viewer): a rejected photo leaves the timeline, the favourites, Explore and the
/// people, and waits in the view Rejected.
struct RejectButton: View {
    let rejected: Bool
    let action: () -> Void

    var body: some View {
        Button(rejected ? String(localized: "Undo rejection") : String(localized: "Reject"),
               systemImage: rejected ? "arrow.uturn.backward.circle" : "hand.thumbsdown",
               action: action)
            .accessibilityIdentifier(rejected ? "unreject" : "reject")
    }
}

/// The round mark of a tile while photos are chosen.
struct SelectionMark: View {
    let on: Bool

    var body: some View {
        Image(systemName: on ? "checkmark.circle.fill" : "circle")
            .font(.title3)
            .symbolRenderingMode(.palette)
            .foregroundStyle(.white, on ? MatTheme.orchid : .clear)
            .shadow(radius: 2)
            .padding(5)
    }
}

/// Photos of one library that go into another album.
struct MoveRequest: Identifiable {
    let id = UUID()
    let library: String
    let items: [PhotoItem]
}

/// Where photos go: an album of their library, or a new one (a path with `/` makes it inside a folder).
struct AlbumPicker: View {
    let albums: [AlbumEntry]
    let choose: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var newName = ""

    private var shown: [AlbumEntry] {
        let text = search.trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? albums : albums.filter { $0.path.localizedCaseInsensitiveContains(text) }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        TextField("Name of the new album", text: $newName)
                            .autocorrectionDisabled()
                            .submitLabel(.done)
                            .onSubmit(createNew)
                        Button("Create", action: createNew)
                            .disabled(AlbumPath.clean(newName).isEmpty)
                    }
                } header: {
                    Text("New album")
                } footer: {
                    Text("A / puts it into a folder, e.g. 2026/2026.12.24 Christmas.")
                }

                Section("Albums") {
                    ForEach(shown) { album in
                        Button {
                            pick(album.path)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(album.name)
                                    .foregroundStyle(.primary)
                                if !album.parent.isEmpty {
                                    Text(album.parent)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .accessibilityIdentifier("albumChoice")
                    }
                }
            }
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always))
            .navigationTitle("Move to")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }

    private func createNew() {
        let path = AlbumPath.clean(newName)
        guard !path.isEmpty else { return }
        pick(path)
    }

    private func pick(_ path: String) {
        dismiss()
        choose(path)
    }
}

/// The paths of albums as people type them.
enum AlbumPath {
    /// `" 2026 / Christmas "` → `2026/Christmas`: no empty parts, no spaces around them.
    static func clean(_ text: String) -> String {
        text.split(separator: "/").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: "/")
    }

    /// The path of an album of that name beside `album` (in the same folder).
    static func sibling(of album: AlbumEntry, named name: String) -> String {
        let clean = clean(name)
        return album.parent.isEmpty ? clean : "\(album.parent)/\(clean)"
    }
}

/// A photo dragged out of a grid on the iPad – into Mail, Notes, Files or another app beside MatPhoto: its original (what the camera made), loaded from
/// MatPhoto only when it is dropped. On a phone and while choosing photos a tile is not dragged (a long press is its menu).
struct PhotoDragSource: ViewModifier {
    let item: PhotoItem
    let api: PhotoAPI
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled {
            content.onDrag { Self.provider(item, api: api) }
        } else {
            content
        }
    }

    static func provider(_ item: PhotoItem, api: PhotoAPI) -> NSItemProvider {
        let provider = NSItemProvider()
        let name = item.media.fileName
        provider.suggestedName = (name as NSString).deletingPathExtension
        let type = UTType(filenameExtension: (name as NSString).pathExtension) ?? (item.media.isVideo ? .movie : .image)
        let request = api.original(item.library, item.media.id)
        provider.registerFileRepresentation(forTypeIdentifier: type.identifier, fileOptions: [], visibility: .all) { done in
            let task = URLSession.shared.downloadTask(with: request) { temp, response, error in
                guard let temp, (response as? HTTPURLResponse)?.statusCode == 200 else {
                    done(nil, false, error ?? URLError(.badServerResponse))
                    return
                }

                // the file under its own name (the receiving app shows it); the system copies it before this returns
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Drag-\(UUID().uuidString)", isDirectory: true)
                let file = folder.appendingPathComponent(name)
                do {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    try FileManager.default.moveItem(at: temp, to: file)
                    done(file, false, nil)
                } catch {
                    done(nil, false, error)
                }
            }
            task.resume()
            return task.progress
        }
        return provider
    }
}
