import MatKit
import MapKit
import SwiftUI

/// Full screen on black: swiping between photos, pinching and double tapping to zoom, a tap shows and hides the bars, videos play. An Editor of the library
/// gives the photo shown its marks (Info), moves it, puts it on a list or into the trash; the heart belongs to the account.
struct ViewerView: View {
    let library: PhotoLibrary
    let api: PhotoAPI
    /// The list the photos were opened from: a photo may be taken off it here.
    let list: ListEntry?
    /// The photos around the one opened: a viewer of a few hundred pages stays light however large the library is.
    @State private var items: [PhotoItem]
    private let startID: String

    @Environment(\.dismiss) private var dismiss
    @WideLayout private var wide
    @State private var current: String?
    @State private var zoomed = false
    @State private var chrome = true
    @State private var showInfo = false
    @State private var sharing: ShareFile?
    /// The original is being loaded to be shared.
    @State private var preparing: Task<Void, Never>?
    /// A video that was edited in MatPhoto: which one, that or what the camera made?
    @State private var askingWhich: PhotoItem?
    /// The edited one is being made and loaded, and what MatPhoto said of it last.
    @State private var isMaking = false
    @State private var made: VideoAnswer?
    @State private var moving: MoveRequest?
    @State private var naming: PhotoItem?
    @State private var improving: PhotoItem?
    @State private var listName = ""
    @State private var failure: String?
    /// Where the bars end on the screen (global): the bottom of the top bar, the top of the bottom bar. A video plays between them, so the controls of
    /// the player are never under them.
    @State private var topBar: CGFloat = 0
    @State private var bottomBar: CGFloat = .infinity
    /// The photo VoiceOver is on (its id).
    @AccessibilityFocusState private var focused: String?

    init(library: PhotoLibrary, items: [PhotoItem], start: PhotoItem, api: PhotoAPI, list: ListEntry? = nil) {
        self.library = library
        self.api = api
        self.list = list
        let index = items.firstIndex { $0.id == start.id } ?? 0
        let lower = max(0, index - 300)
        let upper = min(items.count, index + 301)
        _items = State(initialValue: items.isEmpty ? [start] : Array(items[lower..<upper]))
        startID = start.id
        _current = State(initialValue: start.id)
    }

    /// The photo shown, as the library has it now (its marks and heart after a change).
    private var currentItem: PhotoItem? {
        items.first { $0.id == current }.map { library.current($0) ?? $0 }
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            // a scroll position given at the start is not where a lazy stack starts: it is scrolled there once it is laid out
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 0) {
                        ForEach(items) { item in
                            ViewerPage(item: item, api: api, isCurrent: item.id == current, zoomed: $zoomed,
                                       bars: chrome ? topBar...max(topBar, bottomBar) : nil, focused: $focused, step: stepSpoken) {
                                withAnimation(.easeInOut(duration: 0.2)) { chrome.toggle() }
                            }
                            .containerRelativeFrame([.horizontal, .vertical])
                            .id(item.id)
                        }
                    }
                    .scrollTargetLayout()
                }
                .scrollTargetBehavior(.paging)
                .scrollPosition(id: $current)
                .scrollDisabled(zoomed)
                .scrollIndicators(.hidden)
                // (a scroll view draws on below the safe area: the photo beside shone through the glass of the info, and its values could not be read)
                .clipped()
                // (beside its info a photo ends where the column begins: iOS 26 lays that over whatever ignores the safe area)
                .ignoresSafeArea(edges: showInfo && wide ? [.vertical, .leading] : .all)
                .onAppear { proxy.scrollTo(startID) }
            }

            if chrome {
                bars
                    .transition(.opacity)
            }

            // where the photo went, and back with it
            MoveBar(library: library) { dismiss() }
                .padding(.bottom, chrome ? 56 : 0)
                .frame(maxHeight: .infinity, alignment: .bottom)

            if isMaking {
                makingNote
            }

            // a keyboard on the iPad: the arrows go to the photo before and after
            Group {
                Button("Previous photo") { step(-1) }
                    .keyboardShortcut(.leftArrow, modifiers: [])
                Button("Next photo") { step(1) }
                    .keyboardShortcut(.rightArrow, modifiers: [])
            }
            .frame(width: 0, height: 0)
            .opacity(0)
            .accessibilityHidden(true)
        }
        .statusBarHidden(!chrome)
        .preferredColorScheme(.dark)
        // the info: a sheet on a phone; on a wide screen a column beside the photo (the inspector), which stays open while swiping on
        .sheet(isPresented: Binding(get: { showInfo && !wide }, set: { showInfo = $0 })) {
            if let item = currentItem {
                InfoSheet(library: library, item: item)
                    .presentationDetents([.medium, .large])
                    // (half open iOS 26 makes it glass: the text on it is hard to read over a photo)
                    .presentationBackground(Color(.systemGroupedBackground))
            }
        }
        // (it only closes the info: when a large iPhone is turned upright again iOS says it was open, and the sheet came up uninvited, over "Improve" too)
        .inspector(isPresented: Binding(get: { showInfo && wide }, set: { if !$0 { showInfo = false } })) {
            if let item = currentItem {
                InfoSheet(library: library, item: item) { showInfo = false }
                    .id(item.id)
                    .inspectorColumnWidth(min: 320, ideal: 380, max: 460)
            }
        }
        .sheet(item: $sharing) { file in
            ShareSheet(urls: [file.url])
                .onDisappear { OriginalFiles.remove(file.url) }
        }
        .onDisappear { preparing?.cancel() }
        .sheet(item: $moving) { request in
            AlbumPicker(moving: request.items, in: request.library, of: library) { path in
                library.startMove(request.items, to: path, in: request.library)
            }
        }
        .fullScreenCover(item: $improving) { item in
            ImproveView(library: library, api: api, item: item) { saved in
                // (the page of the viewer goes by the version of the picture)
                if let index = items.firstIndex(where: { $0.id == saved.id }) {
                    items[index] = saved
                }
            }
        }
        .alert("New list", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
            TextField("Name", text: $listName)
            Button("Create") {
                guard let item = naming else { return }
                naming = nil
                let name = listName.trimmingCharacters(in: .whitespaces)
                guard !name.isEmpty else { return }
                library.startList(name, with: [item], in: item.library)
            }
            Button("Cancel", role: .cancel) { naming = nil }
        }
        .alert("That did not work", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
    }

    private var bars: some View {
        VStack {
            HStack {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.title3.weight(.semibold))
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("Close")
                .accessibilityIdentifier("closeViewer")
                .keyboardShortcut(.cancelAction)
                Spacer()
                if let item = currentItem {
                    VStack(spacing: 2) {
                        Text(Self.title(item))
                            .font(.subheadline.weight(.semibold))
                        Text(Self.subtitle(item))
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.8))
                        if item.media.isRejected {
                            Label("Rejected", systemImage: "hand.thumbsdown.fill")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.white.opacity(0.8))
                                .accessibilityIdentifier("rejectedMark")
                        }
                    }
                    .multilineTextAlignment(.center)
                }
                Spacer()
                Color.clear.frame(width: 44, height: 44)
            }
            .padding(.horizontal, 8)
            .viewerBar()
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { topBar = $0 }

            Spacer()

            HStack(spacing: 16) {
                Button {
                    guard let item = currentItem else { return }
                    if VideoPlan.isEdited(item.media) {
                        askingWhich = item
                    } else {
                        share(item)
                    }
                } label: {
                    Group {
                        if preparing != nil {
                            ProgressView()
                        } else {
                            Image(systemName: "square.and.arrow.up")
                        }
                    }
                    .viewerButton()
                }
                .accessibilityLabel("Share")
                .accessibilityIdentifier("share")
                .disabled(preparing != nil)
                .confirmationDialog("Share", isPresented: Binding(get: { askingWhich != nil }, set: { if !$0 { askingWhich = nil } }),
                                    titleVisibility: .visible, presenting: askingWhich) { item in
                    Button("Edited") { shareEdited(item) }
                    Button("Original") { share(item) }
                }

                // the heart: only from a MatPhoto that has favorites in its API
                if let item = currentItem, let favorite = item.media.favorite {
                    Button {
                        run { try await library.setFavorite(item, !favorite) }
                    } label: {
                        Image(systemName: favorite ? "heart.fill" : "heart")
                            .viewerButton()
                    }
                    .accessibilityLabel(favorite ? "Favorite" : "Not a favorite")
                    .accessibilityIdentifier("favorite")
                }

                // a few sliders and the looks: an Editor, with a MatPhoto that makes the pictures for it
                if let item = currentItem, library.canDevelop(item) {
                    Button {
                        improving = item
                    } label: {
                        Image(systemName: "wand.and.stars")
                            .viewerButton()
                    }
                    .accessibilityLabel("Improve")
                    .accessibilityIdentifier("improve")
                    .keyboardShortcut("e", modifiers: [])
                }

                Button {
                    showInfo.toggle()
                } label: {
                    Image(systemName: "info.circle")
                        .viewerButton()
                }
                .accessibilityLabel("Info")
                .accessibilityIdentifier("info")
                .keyboardShortcut("i", modifiers: .command)

                if let item = currentItem, library.canWrite(item.library) {
                    // rejected: out of the memories (the timeline, the favourites, Explore, the people), into the view Rejected
                    Button {
                        run { try await library.setRejected(item, !item.media.isRejected) }
                    } label: {
                        Image(systemName: item.media.isRejected ? "hand.thumbsdown.fill" : "hand.thumbsdown")
                            .viewerButton()
                    }
                    .accessibilityLabel(Text(item.media.isRejected ? String(localized: "Undo rejection") : String(localized: "Reject")))
                    .accessibilityIdentifier("rejectButton")

                    more(item)
                }
            }
            .font(.title3)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 2)
            .viewerBar()
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { bottomBar = $0 }
        }
        .foregroundStyle(.white)
    }

    private func more(_ item: PhotoItem) -> some View {
        Menu {
            Button("Move to album …", systemImage: "folder") {
                moving = MoveRequest(library: item.library, items: [item])
            }

            Menu("Add to a list", systemImage: "text.badge.plus") {
                ForEach(library.lists(of: item.library).filter { !$0.list.isSmart }) { entry in
                    Button(entry.list.name) { library.startAdding([item], to: entry) }
                }

                Button("New list …", systemImage: "plus") {
                    listName = ""
                    naming = item
                }
            }

            RejectButton(rejected: item.media.isRejected) {
                run { try await library.setRejected(item, !item.media.isRejected) }
            }

            if let list, !list.list.isSmart {
                Button("Remove from this list", systemImage: "minus.circle") {
                    run {
                        try await library.remove([item], from: library.current(list) ?? list)
                        drop(item)
                    }
                }
            }

            // (no question: "Undo" of the bar brings it back)
            Button("Move to trash", systemImage: "trash", role: .destructive) {
                library.startTrash([item])
                drop(item)
            }
            .tint(.red)
        } label: {
            Image(systemName: "ellipsis.circle")
                .viewerButton()
        }
        .accessibilityLabel("More")
        .accessibilityIdentifier("more")
    }

    /// The photo `offset` places on (a key of the keyboard), none past the ends; not while zoomed in.
    private func step(_ offset: Int) {
        guard !zoomed, let index = items.firstIndex(where: { $0.id == current }), items.indices.contains(index + offset) else { return }
        withAnimation(.easeInOut(duration: 0.25)) { current = items[index + offset].id }
    }

    /// The same with VoiceOver, a swipe up or down on the photo: it goes on with the photo shown then, once that is on the screen.
    private func stepSpoken(_ offset: Int) {
        let before = current
        step(offset)
        guard current != before, let shown = current else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(400))
            if current == shown { focused = shown }
        }
    }

    /// A photo that left what the viewer shows (into the trash, off the list); after the last one the viewer closes.
    private func drop(_ item: PhotoItem) {
        let left = Self.remove(item.id, from: items, current: current)
        guard !left.items.isEmpty else {
            dismiss()
            return
        }

        items = left.items
        if left.current != current {
            current = left.current
        }
    }

    /// The photos without one of them and the photo shown then: the next one when it was that one (the one before it when it was the last). Any other photo
    /// shown stays: it may take MatPhoto a while to move a file, and the person has gone on.
    static func remove(_ id: String, from items: [PhotoItem], current: String?) -> (items: [PhotoItem], current: String?) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return (items, current) }
        var left = items
        left.remove(at: index)
        guard current == nil || current == id else { return (left, current) }
        return (left, left.isEmpty ? nil : left[min(index, left.count - 1)].id)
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

    /// Shares the original (what the camera made, the development of MatPhoto is not in it), loaded into a temporary file first.
    private func share(_ item: PhotoItem) {
        prepare { try await OriginalFiles.load(item, api: api) }
    }

    /// Shares a video as it was edited in MatPhoto. MatPhoto may have to make it first, for minutes: `makingNote` says how far it is.
    private func shareEdited(_ item: PhotoItem) {
        made = nil
        isMaking = true
        prepare {
            defer { isMaking = false }
            return try await OriginalFiles.loadEdited(item, api: api) { made = $0 }
        }
    }

    private func prepare(_ load: @escaping @MainActor () async throws -> URL) {
        preparing = Task { @MainActor in
            defer { preparing = nil }
            do {
                sharing = ShareFile(url: try await load())
            } catch {
                failure = ErrorText.of(error)
            }
        }
    }

    private var makingNote: some View {
        VStack(spacing: 12) {
            ProgressView()
            if case .preparing(let percent?, _) = made {
                Text("Preparing the video … \((Double(percent) / 100).formatted(.percent))")
            } else {
                Text("Preparing the video …")
            }
            Button("Cancel") { preparing?.cancel() }
                .buttonStyle(.bordered)
        }
        .tint(.white)
        .padding(24)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("makingVideo")
    }

    static func title(_ item: PhotoItem) -> String {
        guard let date = CameraTime.day(item.media.day) else {
            return item.media.day
        }

        return date.formatted(CameraTime.style().day().month(.wide).year())
    }

    static func subtitle(_ item: PhotoItem) -> String {
        let time = item.media.takenDate.count >= 16 ? String(item.media.takenDate.dropFirst(11).prefix(5)) : ""
        let album = item.media.albumPath.split(separator: "/").last.map(String.init) ?? ""
        return [time, album].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

extension View {
    /// The ground of a bar of the viewer: dark enough for its white writing over snow, too.
    fileprivate func viewerBar() -> some View {
        background(.ultraThinMaterial)
            .background(Color.black.opacity(0.45))
    }

    /// What a finger hits of a symbol in the bars.
    fileprivate func viewerButton() -> some View {
        frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }
}

struct ShareFile: Identifiable {
    let url: URL
    var id: URL { url }
}

struct ShareSheet: UIViewControllerRepresentable {
    let urls: [URL]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: urls, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// One page of the viewer: a photo (the thumbnail at once, the preview over it) or a video.
struct ViewerPage: View {
    let item: PhotoItem
    let api: PhotoAPI
    let isCurrent: Bool
    @Binding var zoomed: Bool
    /// The band of the screen (global) between the bars of the viewer, nil when they are hidden: a video plays inside it.
    var bars: ClosedRange<CGFloat>?
    let focused: AccessibilityFocusState<String?>.Binding
    /// To the photo before (-1) or after (1), as VoiceOver asks for it.
    let step: (Int) -> Void
    let tap: () -> Void

    @State private var picture = ShownPicture()
    /// The preview did not come (it is asked for again by itself).
    @State private var failed = false
    /// Counts "Try again".
    @State private var tries = 0
    @State private var playing = false
    /// The page from top to bottom on the screen (global; not its x: that changes with every swipe).
    @State private var frame: ClosedRange<CGFloat> = 0...0

    /// What the bars cover of this page. A video lies between them, also its still picture before it plays: it would jump otherwise.
    private var videoInsets: EdgeInsets { Self.insets(video: item.media.isVideo, bars: bars, frame: frame) }

    static func insets(video: Bool, bars: ClosedRange<CGFloat>?, frame: ClosedRange<CGFloat>) -> EdgeInsets {
        guard video, let bars, frame.upperBound > frame.lowerBound else { return EdgeInsets() }
        return EdgeInsets(top: max(0, min(bars.lowerBound, frame.upperBound) - frame.lowerBound), leading: 0,
                          bottom: max(0, frame.upperBound - max(min(bars.upperBound, frame.upperBound), frame.lowerBound)), trailing: 0)
    }

    var body: some View {
        ZStack {
            // (the still picture stays until the player over it has one)
            ZoomableImage(image: picture.image, zoomed: $zoomed, onTap: tap)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(ThumbnailTile.spoken(item))
                .accessibilityAddTraits(.isImage)
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment: step(1)
                    case .decrement: step(-1)
                    @unknown default: break
                    }
                }
                .accessibilityAction(named: bars == nil ? Text("Show the buttons") : Text("Hide the buttons"), tap)
                .accessibilityFocused(focused, equals: item.id)
                .accessibilityIdentifier("viewerPhoto")
                .accessibilityHidden(!isCurrent || playing)
            if item.media.isVideo {
                if playing {
                    VideoPage(item: item, api: api, tap: tap)
                } else if !zoomed {
                    Button {
                        playing = true
                    } label: {
                        Image(systemName: "play.circle.fill")
                            .font(.system(size: 64))
                            .foregroundStyle(.white.opacity(0.9))
                            .shadow(radius: 6)
                    }
                    .accessibilityLabel("Play")
                    .accessibilityHidden(!isCurrent)
                }
            }

            if !playing { pictureState }
        }
        .padding(videoInsets)
        .animation(.easeInOut(duration: 0.2), value: bars)
        .onGeometryChange(for: ClosedRange<CGFloat>.self) { proxy in
            let global = proxy.frame(in: .global)
            return global.minY...max(global.minY, global.maxY)
        } action: { frame = $0 }
        .onAppear(perform: showKept)
        .task(id: ImagePipeline.key(item, .preview) + "#\(tries)") { await load() }
        .onDisappear { picture.image = nil }
        .onChange(of: isCurrent) { _, current in
            if !current {
                playing = false
            }
        }
    }

    /// A black page says nothing: that the photo is on its way, or that it did not come. With the thumbnail there already only a small button.
    @ViewBuilder
    private var pictureState: some View {
        if picture.image == nil {
            if failed {
                VStack(spacing: 14) {
                    Label("Not reachable", systemImage: "wifi.exclamationmark")
                        .font(.headline)
                        .foregroundStyle(.white)
                    retryButton
                }
            } else {
                ProgressView()
                    .controlSize(.large)
                    .tint(.white)
            }
        } else if failed && !zoomed && bars != nil {
            VStack {
                Spacer()
                retryButton
            }
            // (a video lies between the bars already)
            .padding(.bottom, (item.media.isVideo ? 0 : Self.insets(video: true, bars: bars, frame: frame).bottom) + 12)
        }
    }

    private var retryButton: some View {
        Button("Try again") { tries += 1 }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .frame(minHeight: 44)
            .background(.white.opacity(0.18), in: Capsule())
            .accessibilityHidden(!isCurrent)
            .accessibilityIdentifier("photoTryAgain")
    }

    private func showKept() {
        guard picture.image == nil else { return }
        picture.image = ImagePipeline.shared.cached(ImagePipeline.key(item, .preview)) ?? ImagePipeline.shared.cached(ImagePipeline.key(item, .thumb))
    }

    /// The thumbnail at once, the preview as soon as it is there. (Held only while the page is on the screen: a preview takes 15 MB – `ShownPicture`.)
    private func load() async {
        failed = false
        let preview = await PictureRetry.untilThere(failed: { failed = true }) {
            if picture.image == nil {
                let thumb = await ImagePipeline.shared.image(api.picture(item.library, item.media.id, .thumb), key: ImagePipeline.key(item, .thumb), maxPixel: 360)
                guard !Task.isCancelled else { return nil }
                picture.image = thumb
            }

            return await ImagePipeline.shared.image(api.picture(item.library, item.media.id, .preview), key: ImagePipeline.key(item, .preview), maxPixel: 2400)
        }
        guard !Task.isCancelled, let preview else { return }
        failed = false
        picture.image = preview
    }
}

/// The facts of a photo: its marks (set here by an Editor of its library), when, where, with what.
struct InfoSheet: View {
    let library: PhotoLibrary
    let opened: PhotoItem
    /// Closes the inspector of a wide screen (a sheet closes itself).
    var onClose: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var failure: String?

    init(library: PhotoLibrary, item: PhotoItem, onClose: (() -> Void)? = nil) {
        self.library = library
        opened = item
        self.onClose = onClose
    }

    /// The photo as the library has it now: a mark set here shows at once.
    private var item: PhotoItem {
        library.current(opened) ?? opened
    }

    var body: some View {
        NavigationStack {
            Group {
                if onClose == nil {
                    facts
                        .solidBar()
                } else {
                    // (the column of a wide screen gives its bar no ground: the list begins below the bar, so nothing of it scrolls under the cross)
                    VStack(spacing: 0) {
                        Color.clear.frame(height: 1)
                        facts
                    }
                    .background { Color(.systemGroupedBackground).ignoresSafeArea() }
                }
            }
            .navigationTitle("Info")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        if let onClose { onClose() } else { dismiss() }
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel("Close")
                    .accessibilityIdentifier("closeInfo")
                }
            }
            .alert("That did not work", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(failure ?? "")
            }
        }
    }

    private var facts: some View {
        List {
            MarksSection(marks: library.marks(of: item), editable: library.canWrite(item.library)) { change in
                let item = item
                Task { @MainActor in
                    do {
                        try await library.changeMarks(item, change)
                    } catch {
                        failure = ErrorText.of(error)
                    }
                }
            }

            FacesSection(item: item, library: library)

            Section {
                LabeledContent("Taken", value: Self.takenText(item.media.takenDate))
                LabeledContent("File", value: item.media.fileName)
                LabeledContent("Album", value: library.albumText(of: item))
                if let width = item.media.width, let height = item.media.height, width > 0 {
                    LabeledContent("Size", value: "\(width) × \(height)" + (item.media.size.map { " · " + ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? ""))
                }
            }

            if let camera = cameraText {
                Section("Camera") {
                    Text(camera)
                    if let lens = item.media.lensModel, !lens.isEmpty {
                        Text(lens).foregroundStyle(.secondary)
                    }
                    if let exposure = Self.exposureText(of: item.media) {
                        Text(exposure).foregroundStyle(.secondary)
                    }
                }
            }

            if let keywords = item.media.marks?.keywords, !keywords.isEmpty {
                Section("Keywords") {
                    Text(keywords.joined(separator: ", "))
                }
            }

            if let place = Self.place(of: item.media) {
                Section("Place") {
                    Map(initialPosition: .region(MKCoordinateRegion(center: place, latitudinalMeters: 3000, longitudinalMeters: 3000))) {
                        Marker(item.media.fileName, coordinate: place)
                    }
                    .frame(height: 220)
                    .listRowInsets(EdgeInsets())
                }
            }
        }
    }

    static func takenText(_ taken: String) -> String {
        CameraTime.moment(taken)?.formatted(CameraTime.style(date: .long, time: .shortened)) ?? String(taken.replacingOccurrences(of: "T", with: " ").prefix(16))
    }

    private var cameraText: String? {
        let parts = [item.media.cameraMake, item.media.cameraModel].compactMap { $0 }.filter { !$0.isEmpty }
        guard !parts.isEmpty else {
            return nil
        }

        // "Canon Canon EOS R6" → "Canon EOS R6"
        if parts.count == 2, parts[1].lowercased().hasPrefix(parts[0].lowercased()) {
            return parts[1]
        }

        return parts.joined(separator: " ")
    }

    /// The exposure as a camera says it. A fact no camera has (a damaged file) is left out: a number larger than an `Int` ended the app.
    static func exposureText(of media: Media) -> String? {
        var parts: [String] = []
        if let f = media.fNumber, f > 0 {
            parts.append(String(format: "ƒ/%.1f", f))
        }
        if let t = media.exposureTime, t >= 1 {
            parts.append(String(format: "%.1f s", t))
        } else if let t = media.exposureTime, t > 0, let part = Int(exactly: (1 / t).rounded()) {
            parts.append("1/\(part) s")
        }
        if let iso = media.iso, iso > 0 {
            parts.append("ISO \(iso)")
        }
        if let focal = media.focalLength, focal > 0, let length = Int(exactly: focal.rounded()) {
            parts.append("\(length) mm")
        }
        return parts.isEmpty ? nil : parts.joined(separator: "  ")
    }

    /// Where it was taken. A place outside of the world (a damaged file) is none; the map is not asked to show it.
    static func place(of media: Media) -> CLLocationCoordinate2D? {
        guard let latitude = media.latitude, let longitude = media.longitude else { return nil }
        let place = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        return CLLocationCoordinate2DIsValid(place) ? place : nil
    }
}

/// A picture in a UIScrollView: pinch and double tap zoom it, a single tap calls `onTap`; `zoomed` tells the pages to stop swiping while it is.
struct ZoomableImage: UIViewRepresentable {
    let image: UIImage?
    @Binding var zoomed: Bool
    let onTap: () -> Void

    func makeUIView(context: Context) -> ZoomScrollView {
        ZoomScrollView()
    }

    func updateUIView(_ view: ZoomScrollView, context: Context) {
        view.onZoom = { value in
            if zoomed != value {
                zoomed = value
            }
        }
        view.onTap = onTap
        view.setImage(image)
    }
}

final class ZoomScrollView: UIScrollView, UIScrollViewDelegate {
    private let imageView = UIImageView()
    var onZoom: ((Bool) -> Void)?
    var onTap: (() -> Void)?

    init() {
        super.init(frame: .zero)
        delegate = self
        minimumZoomScale = 1
        maximumZoomScale = 6
        bouncesZoom = true
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        backgroundColor = .clear
        imageView.contentMode = .scaleAspectFit
        addSubview(imageView)

        let double = UITapGestureRecognizer(target: self, action: #selector(doubleTapped(_:)))
        double.numberOfTapsRequired = 2
        addGestureRecognizer(double)
        let single = UITapGestureRecognizer(target: self, action: #selector(singleTapped))
        single.require(toFail: double)
        addGestureRecognizer(single)
    }

    required init?(coder: NSCoder) {
        fatalError("not used")
    }

    func setImage(_ image: UIImage?) {
        guard imageView.image !== image else {
            return
        }

        let sameShape = imageView.image.map { old in image.map { abs(old.size.width / old.size.height - $0.size.width / $0.size.height) < 0.01 } ?? false } ?? false
        imageView.image = image
        if !sameShape {
            setZoomScale(1, animated: false)
            fit()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if zoomScale <= minimumZoomScale {
            fit()
        }
        center()
    }

    /// The picture as large as it fits, in the middle.
    private func fit() {
        guard let image = imageView.image, image.size.width > 0, image.size.height > 0, bounds.width > 0 else {
            return
        }

        let scale = min(bounds.width / image.size.width, bounds.height / image.size.height)
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        imageView.frame = CGRect(origin: .zero, size: size)
        contentSize = size
        center()
    }

    private func center() {
        let x = max(0, (bounds.width - contentSize.width) / 2)
        let y = max(0, (bounds.height - contentSize.height) / 2)
        contentInset = UIEdgeInsets(top: y, left: x, bottom: y, right: x)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        imageView
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        center()
        onZoom?(zoomScale > minimumZoomScale + 0.01)
    }

    @objc private func doubleTapped(_ gesture: UITapGestureRecognizer) {
        if zoomScale > minimumZoomScale + 0.01 {
            setZoomScale(minimumZoomScale, animated: true)
            return
        }

        let point = gesture.location(in: imageView)
        let scale: CGFloat = 2.5
        let size = CGSize(width: bounds.width / scale, height: bounds.height / scale)
        zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height), animated: true)
    }

    @objc private func singleTapped() {
        onTap?()
    }
}
