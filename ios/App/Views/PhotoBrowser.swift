import MatKit
import SwiftUI
import UniformTypeIdentifiers

/// Photos day by day in a grid, with "Select" and what the chosen ones may get: into another album, onto a list, a heart, the share sheet, rejected, into the
/// trash (in a list also off it) – begun here, done by the library (`PhotoLibrary+Moves`), said by the bar at the bottom of every page (`MoveBar`).
/// Opens the viewer. The timeline, an album and a list show their photos through it; `header` goes above the grid (the albums inside an album). A long
/// grid has the scrubber of months and years at its right edge (`TimelineScrubber`).
struct PhotoBrowser<Header: View>: View {
    let library: PhotoLibrary
    let api: PhotoAPI
    let sections: [DaySection]
    var list: ListEntry?
    /// An album or a list: its rejected photos are shown dimmed.
    var dimRejected = false
    /// The grid only gives photos to an album ("Add photos"): choosing from the beginning, and nothing else can be done with them.
    var adding: AddingPhotos?
    @ViewBuilder var header: () -> Header

    @AppStorage("timeline.columns") private var columns = 4
    @WideLayout private var wide
    /// The width of the grid: on a wide screen more columns of the size of the phone's (`MatLayout.columns`), not larger tiles.
    @State private var width: CGFloat = 0
    @State private var selecting: Bool
    @State private var selection: Set<String> = []
    /// Where the tiles are and what a finger drawn over them began with.
    @State private var tiles = TileFrames()
    @State private var drawn: DrawnSelection?
    @State private var opened: PhotoItem?
    @State private var moving: MoveRequest?
    @State private var naming: [PhotoItem]?
    @State private var listName = ""
    /// The originals of the chosen ones are being loaded to be shared.
    @State private var preparing: Task<Void, Never>?
    @State private var loaded: WorkProgress?
    @State private var sharing: ShareFiles?
    @State private var failure: String?
    /// Where the grid is scrolled, for the scrubber at the right edge (only the scrubber reads it while scrolling).
    @State private var scrubber = ScrubberState()

    init(library: PhotoLibrary, api: PhotoAPI, sections: [DaySection], list: ListEntry? = nil, dimRejected: Bool = false, adding: AddingPhotos? = nil,
         @ViewBuilder header: @escaping () -> Header = { EmptyView() }) {
        self.library = library
        self.api = api
        self.sections = sections
        self.list = list
        self.dimRejected = dimRejected
        self.adding = adding
        self.header = header
        _selecting = State(initialValue: adding != nil)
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
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: shownColumns), spacing: 2, pinnedViews: selecting ? [] : [.sectionHeaders]) {
                    // (while choosing the header of a day is a button: pinned it would lie over the tiles, which are buttons, too)
                    ForEach(sections) { section in
                        Section {
                            ForEach(section.items) { item in
                                tile(item)
                            }
                        } header: {
                            DayHeader(section: section, mark: selecting ? DayMark(on: section.items.allSatisfy { selection.contains($0.id) }) { choose(section) } : nil)
                                .id(section.id)
                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { scrubber.measured(dayHeader: $0) }
                        }
                    }
                }
                .coordinateSpace(.named(TileSpace.name))
                .background(alignment: .topLeading) {
                    GridPan(enabled: selecting, began: begin, moved: draw)
                        .frame(width: 1, height: 1)
                        .accessibilityHidden(true)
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
            .task {
                // near the days the album is about (a lazy grid knows its days once it is laid out)
                guard let day = adding?.day, sections.first?.id != day else { return }
                try? await Task.sleep(for: .milliseconds(50))
                proxy.scrollTo(day, anchor: .top)
            }
        }
        .toolbar {
            if adding == nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(selecting ? "Done" : "Select") {
                        selecting.toggle()
                        selection = []
                    }
                    .accessibilityIdentifier("select")
                }
            }

            if selecting {
                ToolbarItem(placement: .principal) {
                    Text(Self.title(chosen.count))
                        .font(.headline)
                        .monospacedDigit()
                        .accessibilityIdentifier("chosenCount")
                }

                if adding == nil {
                    ToolbarItem(placement: .topBarLeading) {
                        let all = chosen.count == sections.reduce(0) { $0 + $1.items.count }
                        ChooseAllButton(all: all, short: !wide) {
                            selection = all ? [] : Set(sections.flatMap { $0.items.map(\.id) })
                        }
                        .accessibilityIdentifier("selectAll")
                    }
                }
            }
        }
        .bottomButtons(selecting, Color(.systemBackground)) {
            if let adding {
                Button("Add") { adding.add(chosen.items) }
                    .fontWeight(.semibold)
                    .disabled(chosen.count == 0)
                    .accessibilityIdentifier("addPhotos")
            } else {
                actions(chosen)
            }
        }
        .toolbar(selecting ? .hidden : .visible, for: .tabBar)
        .navigationBarBackButtonHidden(selecting && adding == nil)
        // (the pages take their own buttons away meanwhile, and the bar of the moves keeps clear of the one with the actions)
        .onAppear { if adding == nil { library.moves.choosing = selecting } }
        .onChange(of: selecting) { _, selecting in if adding == nil { library.moves.choosing = selecting } }
        .onDisappear { if adding == nil && selecting { library.moves.choosing = false } }
        .closesForLinks {
            opened = nil
            moving = nil
            naming = nil
            sharing = nil
            preparing?.cancel()
        }
        .onChange(of: chosen.count < selection.count) { _, isLess in
            // a photo chosen left the grid (deleted elsewhere, another library is shown)
            if isLess { selection = chosen.ids }
        }
        .overlay {
            if preparing != nil {
                WorkingOverlay(progress: loaded) { preparing?.cancel() }
            }
        }
        .fullScreenCover(item: $opened) { item in
            ViewerView(library: library, items: sections.flatMap(\.items), start: item, api: api, list: list)
        }
        .sheet(item: $moving) { request in
            AlbumPicker(moving: request.items, in: request.library, of: library) { path in
                library.startMove(request.items, to: path, in: request.library)
                end()
            }
        }
        .sheet(item: $sharing) { files in
            ShareSheet(urls: files.urls)
                .onDisappear { files.urls.forEach { OriginalFiles.remove($0) } }
        }
        .alert("New list", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
            TextField("Name", text: $listName)
            Button("Create") {
                let items = naming ?? []
                let name = listName.trimmingCharacters(in: .whitespaces)
                naming = nil
                guard let target = Set(items.map(\.library)).first, !name.isEmpty else { return }
                library.startList(name, with: items, in: target)
                end()
            }
            Button("Cancel", role: .cancel) { naming = nil }
        }
        .alert("That did not work", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
    }

    static func title(_ count: Int) -> String {
        switch count {
        case 0: String(localized: "Select photos")
        case 1: String(localized: "1 selected")
        default: String(localized: "\(count) selected")
        }
    }

    // MARK: - a photo

    private func tile(_ item: PhotoItem) -> some View {
        ThumbnailTile(item: item, api: api, dimRejected: dimRejected, showsLength: !selecting || width / CGFloat(max(shownColumns, 1)) >= 80)
            .overlay(alignment: .bottomLeading) {
                if selecting {
                    SelectionMark(on: selection.contains(item.id))
                }
            }
            .background {
                // (measured only while a finger may be drawn over it)
                if selecting {
                    Color.clear
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(TileSpace.name)) } action: { tiles[item.id] = $0 }
                        .onDisappear { tiles[item.id] = nil }
                }
            }
            // (one element for VoiceOver, below what may be done with it: a tap, the menu)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(ThumbnailTile.spoken(item))
            .accessibilityAddTraits(selection.contains(item.id) ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { tap(item) }
            .onTapGesture { tap(item) }
            .hoverEffect(.highlight)
            .modifier(PhotoDragSource(item: item, api: api, enabled: wide, chosen: selection.contains(item.id) ? selection : [item.id]))
            .contextMenu {
                if !selecting {
                    Button("Select", systemImage: "checkmark.circle") {
                        selection = [item.id]
                        selecting = true
                    }
                    .accessibilityIdentifier("selectFromMenu")
                    if library.canWrite(item.library) {
                        Button("Move to album …", systemImage: "folder") { moving = MoveRequest(library: item.library, items: [item]) }
                            .accessibilityIdentifier("moveFromMenu")
                        RejectButton(rejected: item.media.isRejected) { library.startRejecting([item], !item.media.isRejected) }
                    }
                }
            }
            .accessibilityIdentifier("tile")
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

    /// The mark in the header of a day: all its photos, or none of them.
    private func choose(_ day: DaySection) {
        let ids = day.items.map(\.id)
        if ids.allSatisfy(selection.contains) {
            selection.subtract(ids)
        } else {
            selection.formUnion(ids)
        }
    }

    // MARK: - a finger drawn over the tiles

    private func begin(_ place: CGPoint) -> Bool {
        guard selecting, let id = tiles.tile(at: place) else { return false }
        tiles.last = nil
        drawn = DrawnSelection(from: id, order: sections.flatMap { $0.items.map(\.id) }, selection: selection)
        return drawn != nil
    }

    private func draw(_ place: CGPoint) {
        guard let drawn, let id = tiles.tile(at: place), id != tiles.last, drawn.knows(id) else { return }
        tiles.last = id
        let new = drawn.selection(to: id)
        if new != selection {
            selection = new
            UISelectionFeedbackGenerator().selectionChanged()
        }
    }

    // MARK: - what is done with them

    @ViewBuilder
    private func actions(_ chosen: ChosenPhotos) -> some View {
        let mayChange = chosen.count > 0 && chosen.libraries.allSatisfy(library.canWrite)
        // (an account that may only look shares them and gives them a heart)
        if ChosenPhotos.mayChange(sections, in: library.libraries) {
            Button {
                if let target = chosen.library {
                    moving = MoveRequest(library: target, items: chosen.items)
                }
            } label: {
                Label("Move", systemImage: "folder")
            }
            .disabled(!mayChange || chosen.library == nil)
            .accessibilityIdentifier("move")

            Spacer()

            Menu {
                if let target = chosen.library {
                    ForEach(library.lists(of: target).filter { !$0.list.isSmart }) { entry in
                        Button(entry.list.name) {
                            library.startAdding(chosen.items, to: entry)
                            end()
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

            Spacer()
        }

        // (only from a MatPhoto that has favorites in its API)
        if chosen.items.isEmpty || chosen.items.contains(where: { $0.media.favorite != nil }) {
            let areFavorites = chosen.count > 0 && chosen.items.allSatisfy { $0.media.favorite ?? false }
            Button {
                library.startFavorites(chosen.items, !areFavorites)
                end()
            } label: {
                Label(areFavorites ? "Not a favorite any more" : "Favorite these", systemImage: areFavorites ? "heart.slash" : "heart")
            }
            .disabled(chosen.count == 0)
            .accessibilityIdentifier("favoriteChosen")

            Spacer()
        }

        Button { share(chosen.items) } label: {
            Label("Share", systemImage: "square.and.arrow.up")
        }
        .disabled(chosen.count == 0 || preparing != nil)
        .accessibilityIdentifier("shareChosen")

        if ChosenPhotos.mayChange(sections, in: library.libraries) {
            Spacer()

            Menu {
                if chosen.libraries.count > 1 {
                    // why the album and the list are grey
                    Text("Photos of one library only")
                }

                if let list, !list.list.isSmart {
                    Button("Remove from this list", systemImage: "minus.circle") {
                        takeOff(chosen.items, list)
                    }
                    .accessibilityIdentifier("removeFromList")
                }

                let areRejected = chosen.count > 0 && chosen.items.allSatisfy(\.media.isRejected)
                RejectButton(rejected: areRejected) {
                    library.startRejecting(chosen.items, !areRejected)
                    end()
                }

                Button("Move to trash", systemImage: "trash", role: .destructive) {
                    library.startTrash(chosen.items)
                    end()
                }
                .tint(.red)
                .accessibilityIdentifier("trash")
            } label: {
                Label("More", systemImage: "ellipsis.circle")
            }
            .disabled(!mayChange)
            .accessibilityIdentifier("moreChosen")
        }
    }

    private func end() {
        selecting = false
        selection = []
    }

    private func takeOff(_ items: [PhotoItem], _ list: ListEntry) {
        end()
        Task { @MainActor in
            do {
                try await library.remove(items, from: list)
            } catch {
                failure = ErrorText.of(error)
            }
        }
    }

    /// The originals, one after the other into files of their own, then the share sheet of iOS with all of them.
    private func share(_ items: [PhotoItem]) {
        loaded = WorkProgress(done: 0, total: items.count)
        preparing = Task { @MainActor in
            defer { preparing = nil }
            var urls: [URL] = []
            do {
                for item in items {
                    urls.append(try await OriginalFiles.load(item, api: api))
                    try Task.checkCancellation()
                    loaded = WorkProgress(done: urls.count, total: items.count)
                }

                sharing = ShareFiles(urls: urls)
            } catch {
                urls.forEach { OriginalFiles.remove($0, after: .zero) }
                failure = ErrorText.of(error)
            }
        }
    }
}

/// The space the tiles of a grid are measured in.
private enum TileSpace {
    static let name = "tiles"
}

/// "Add photos" of an album: what the grid of `AddPhotosView` gives back, and near which day it opens.
struct AddingPhotos {
    var day: String?
    let add: ([PhotoItem]) -> Void
}

/// Files for the share sheet of iOS.
struct ShareFiles: Identifiable {
    let id = UUID()
    let urls: [URL]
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

/// Something takes its time: a wheel over the page, below it how far it is when it goes over hundreds of photos. What can be stopped has "Cancel", and says it always.
struct WorkingOverlay: View {
    var progress: WorkProgress?
    var cancel: (() -> Void)?

    var body: some View {
        VStack(spacing: 12) {
            ProgressView()
                .controlSize(.large)
            if let progress, progress.total > (cancel == nil ? PhotoLibrary.piece : 1) {
                Text("\(progress.done) of \(progress.total)")
                    .font(.subheadline)
                    .monospacedDigit()
                    .accessibilityIdentifier("workProgress")
            }
            if let cancel {
                Button("Cancel", action: cancel)
                    .buttonStyle(.bordered)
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
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
            // (the tile says whether it is chosen)
            .accessibilityHidden(true)
    }
}

/// Photos of one library that go into another album.
struct MoveRequest: Identifiable {
    let id = UUID()
    let library: String
    let items: [PhotoItem]
}

/// A photo dragged out of a grid on the iPad – into Mail, Notes, Files or another app beside MatPhoto: its original (what the camera made), loaded from
/// MatPhoto only when it is dropped. Onto an album of MatPhoto the chosen ones go with it (`AlbumDrop`). On a phone a tile is not dragged (a long press is its
/// menu).
struct PhotoDragSource: ViewModifier {
    let item: PhotoItem
    let api: PhotoAPI
    let enabled: Bool
    /// The photos that go with it inside the app.
    var chosen: Set<String> = []

    func body(content: Content) -> some View {
        if enabled {
            content.onDrag {
                let provider = Self.provider(item, api: api)
                AlbumDrop.register(chosen.isEmpty ? [item.id] : chosen, in: provider)
                return provider
            }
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

/// "Select all" while photos are chosen. A short word on the phone: the number of those chosen stands beside it, with large letters it had no room at all.
struct ChooseAllButton: View {
    let all: Bool
    let short: Bool
    let action: () -> Void

    var body: some View {
        let words = all ? String(localized: "Clear selection") : String(localized: "Select all")
        let word = all ? String(localized: "None (chosen)", defaultValue: "None") : String(localized: "All")
        Button(short ? word : words, action: action)
            .accessibilityLabel(Text(verbatim: words))
    }
}
