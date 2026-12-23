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
    @State private var progress: WorkProgress?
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

    var body: some View {
        // (looked for once: every tap on a tile draws the page again)
        let chosen = ChosenPhotos(selection, in: sections)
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
                                    // (one element for VoiceOver, below what may be done with it: a tap, the menu)
                                    .accessibilityElement(children: .ignore)
                                    .accessibilityLabel(ThumbnailTile.spoken(item))
                                    .accessibilityAddTraits(selection.contains(item.id) ? [.isButton, .isSelected] : .isButton)
                                    .accessibilityAction { tap(item) }
                                    .onTapGesture { tap(item) }
                                    .hoverEffect(.highlight)
                                    .modifier(PhotoDragSource(item: item, api: api, enabled: wide && !selecting))
                                    .contextMenu {
                                        if !selecting && library.canWrite(item.library) {
                                            RejectButton(rejected: item.media.isRejected) {
                                                run { try await library.setRejected(item, !item.media.isRejected) }
                                            }
                                            .disabled(working)
                                        }
                                    }
                                    .accessibilityIdentifier("tile")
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
            // (an account that may only look could choose photos, and then do nothing with them)
            if ChosenPhotos.mayChange(sections, in: library.libraries) {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(selecting ? "Done" : "Select") {
                        selecting.toggle()
                        selection = []
                    }
                    .disabled(working)
                    .accessibilityIdentifier("select")
                }
            }

            if selecting {
                ToolbarItemGroup(placement: .bottomBar) {
                    actions(chosen)
                }
            }
        }
        .toolbar(selecting ? .hidden : .visible, for: .tabBar)
        .closesForLinks {
            opened = nil
            moving = nil
            naming = nil
            confirmTrash = false
        }
        .onChange(of: chosen.count < selection.count) { _, isLess in
            // a photo chosen left the grid (deleted elsewhere, another library is shown)
            if isLess { selection = chosen.ids }
        }
        .overlay {
            if working {
                WorkingOverlay(progress: progress)
            }
        }
        .fullScreenCover(item: $opened) { item in
            ViewerView(library: library, items: sections.flatMap(\.items), start: item, api: api, list: list)
        }
        .sheet(item: $moving) { request in
            AlbumPicker(albums: library.albums(of: request.library)) { path in
                run { try await library.move(request.items, toAlbum: path, in: request.library) { progress = $0 } }
            }
        }
        .confirmationDialog(chosen.count == 1 ? String(localized: "Move this photo to the trash?") : String(localized: "Move \(chosen.count) photos to the trash?"),
                            isPresented: $confirmTrash, titleVisibility: .visible) {
            Button("Move to trash", role: .destructive) {
                run { try await library.trash(chosen.items) { progress = $0 } }
            }
        } message: {
            Text("Restore from Settings › Trash.")
        }
        .alert("New list", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
            TextField("Name", text: $listName)
            Button("Create") {
                let items = naming ?? []
                let name = listName.trimmingCharacters(in: .whitespaces)
                naming = nil
                guard let target = Set(items.map(\.library)).first, !name.isEmpty else { return }
                run { try await library.createList(name, with: items, in: target) }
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
    private func actions(_ chosen: ChosenPhotos) -> some View {
        let mayChange = !working && chosen.count > 0 && chosen.libraries.allSatisfy(library.canWrite)
        if chosen.libraries.count > 1 {
            // why the list and the album are grey
            Text("Photos of one library only")
                .font(.footnote)
                .lineLimit(2)
                .accessibilityIdentifier("oneLibrary")
        } else {
            Text(chosen.count == 1 ? String(localized: "1 selected") : String(localized: "\(chosen.count) selected"))
                .font(.subheadline)
                .fixedSize()
        }

        Spacer()

        if let list, !list.list.isSmart {
            Button {
                run { try await library.remove(chosen.items, from: list) }
            } label: {
                Label("Remove from this list", systemImage: "minus.circle")
            }
            .disabled(!mayChange)
        }

        Menu {
            if let target = chosen.library {
                ForEach(library.lists(of: target).filter { !$0.list.isSmart }) { entry in
                    Button(entry.list.name) {
                        run { try await library.add(chosen.items, to: entry) }
                    }
                }
            }

            Button("New list …", systemImage: "plus") {
                listName = ""
                naming = chosen.items
            }
        } label: {
            Label("Add to a list", systemImage: "text.badge.plus")
        }
        .disabled(!mayChange || chosen.library == nil)
        .accessibilityIdentifier("addToList")

        Button {
            if let target = chosen.library {
                moving = MoveRequest(library: target, items: chosen.items)
            }
        } label: {
            Label("Move", systemImage: "folder")
        }
        .disabled(!mayChange || chosen.library == nil)
        .accessibilityIdentifier("move")

        Button(role: .destructive) {
            confirmTrash = true
        } label: {
            Label("Move to trash", systemImage: "trash")
                .foregroundStyle(mayChange ? AnyShapeStyle(MatTheme.errorText) : AnyShapeStyle(.tertiary))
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
        progress = nil
        Task { @MainActor in
            defer { working = false }
            do {
                try await work()
                selecting = false
                selection = []
            } catch {
                // those that made it are no longer chosen: the same again does the rest
                if let left = (error as? WorkLeft)?.photos {
                    selection = left
                }

                failure = ErrorText.of(error)
            }
        }
    }
}

/// The photos chosen in a grid. A sync may take one of them away meanwhile: only those still in the grid count, for the number said as well as for what is done
/// with them.
struct ChosenPhotos {
    let items: [PhotoItem]
    /// The libraries they are of.
    let libraries: Set<String>

    init(_ ids: Set<String>, in sections: [DaySection]) {
        var open = ids
        var items: [PhotoItem] = []
        for section in sections {
            if open.isEmpty { break }
            for item in section.items where open.remove(item.id) != nil {
                items.append(item)
            }
        }

        self.items = items
        libraries = Set(items.map(\.library))
    }

    /// Whether something can be done with any photo of these: the account is an Editor of its library.
    static func mayChange(_ sections: [DaySection], in libraries: [Library]) -> Bool {
        let writable = Set(libraries.filter(\.canWrite).map(\.id))
        if sections.isEmpty || writable.isEmpty { return false }
        return writable.count == libraries.count || sections.contains { $0.items.contains { writable.contains($0.library) } }
    }

    var count: Int { items.count }
    var ids: Set<String> { Set(items.map(\.id)) }

    /// The one library of all of them (an album or a list belongs to one); nil when they come from several.
    var library: String? { libraries.count == 1 ? libraries.first : nil }
}

/// Something takes its time: a wheel over the page, below it how far it is when it goes over hundreds of photos.
struct WorkingOverlay: View {
    var progress: WorkProgress?

    var body: some View {
        VStack(spacing: 12) {
            ProgressView()
                .controlSize(.large)
            if let progress, progress.total > PhotoLibrary.piece {
                Text("\(progress.done) of \(progress.total)")
                    .font(.subheadline)
                    .monospacedDigit()
                    .accessibilityIdentifier("workProgress")
            }
        }
        .padding(24)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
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

    /// (Not the album of the photos at the top: MatPhoto moves photos into a folder, not out of all of them.)
    private var shown: [AlbumEntry] {
        let text = search.trimmingCharacters(in: .whitespaces)
        return albums.filter { !$0.isTop && (text.isEmpty || $0.path.localizedCaseInsensitiveContains(text)) }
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
                            .disabled(AlbumPath.named(newName).isEmpty)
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
        let path = AlbumPath.named(newName)
        guard !path.isEmpty else { return }
        pick(path)
    }

    private func pick(_ path: String) {
        dismiss()
        choose(path)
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
            let task = api.client.session.downloadTask(with: request) { loaded, response, error in
                guard let loaded, (response as? HTTPURLResponse)?.statusCode == 200 else {
                    done(nil, false, error ?? URLError(.badServerResponse))
                    return
                }

                do {
                    // under its own name: the receiving app shows it
                    let file = try OriginalFiles.keep(loaded, as: name)
                    done(file, false, nil)
                    OriginalFiles.remove(file)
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
