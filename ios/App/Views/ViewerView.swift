import AVKit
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
    @State private var preparingShare = false
    @State private var moving: MoveRequest?
    @State private var confirmTrash = false
    @State private var naming: PhotoItem?
    @State private var listName = ""
    @State private var failure: String?
    /// Where the bars end on the screen (global): the bottom of the top bar, the top of the bottom bar. A video plays between them, so the controls of
    /// the player are never under them.
    @State private var topBar: CGFloat = 0
    @State private var bottomBar: CGFloat = .infinity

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
                                       bars: chrome ? topBar...max(topBar, bottomBar) : nil) {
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
                .ignoresSafeArea()
                .onAppear { proxy.scrollTo(startID) }
            }

            if chrome {
                bars
                    .transition(.opacity)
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
            }
        }
        .inspector(isPresented: Binding(get: { showInfo && wide }, set: { showInfo = $0 })) {
            if let item = currentItem {
                InfoSheet(library: library, item: item) { showInfo = false }
                    .id(item.id)
                    .inspectorColumnWidth(min: 320, ideal: 380, max: 460)
            }
        }
        .sheet(item: $sharing) { file in
            ShareSheet(url: file.url)
        }
        .sheet(item: $moving) { request in
            AlbumPicker(albums: library.index.albums.filter { $0.library == request.library }) { path in
                run { try await library.move(request.items, toAlbum: path, in: request.library) }
            }
        }
        .confirmationDialog("Move this photo to the trash?", isPresented: $confirmTrash, titleVisibility: .visible) {
            Button("Move to trash", role: .destructive) {
                guard let item = currentItem else { return }
                run {
                    try await library.trash([item])
                    drop(item)
                }
            }
        } message: {
            Text("They go into the trash folder of their storage. You get them back under Settings › Trash.")
        }
        .alert("New list", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
            TextField("Name", text: $listName)
            Button("Create") {
                guard let item = naming else { return }
                naming = nil
                let name = listName.trimmingCharacters(in: .whitespaces)
                guard !name.isEmpty else { return }
                run {
                    try await library.saveList(PhotoList(id: UUID().uuidString.lowercased(), name: name, description: nil, mediaIds: [item.media.id], smartFilter: nil, updateDate: nil),
                                               in: item.library)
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
                            .foregroundStyle(.secondary)
                        if item.media.isRejected {
                            Label("Rejected", systemImage: "hand.thumbsdown.fill")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .accessibilityIdentifier("rejectedMark")
                        }
                    }
                }
                Spacer()
                Color.clear.frame(width: 44, height: 44)
            }
            .padding(.horizontal, 8)
            .background(.ultraThinMaterial.opacity(0.6))
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { topBar = $0 }

            Spacer()

            HStack(spacing: 36) {
                Button {
                    share()
                } label: {
                    if preparingShare {
                        ProgressView()
                    } else {
                        Image(systemName: "square.and.arrow.up")
                    }
                }
                .accessibilityLabel("Share")
                .disabled(preparingShare)

                // the heart: only from a MatPhoto that has favorites in its API
                if let item = currentItem, let favorite = item.media.favorite {
                    Button {
                        run { try await library.setFavorite(item, !favorite) }
                    } label: {
                        Image(systemName: favorite ? "heart.fill" : "heart")
                    }
                    .accessibilityLabel(favorite ? "Favorite" : "Not a favorite")
                    .accessibilityIdentifier("favorite")
                }

                Button {
                    showInfo.toggle()
                } label: {
                    Image(systemName: "info.circle")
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
                    }
                    .accessibilityLabel(Text(item.media.isRejected ? String(localized: "Undo rejection") : String(localized: "Reject")))
                    .accessibilityIdentifier("rejectButton")

                    more(item)
                }
            }
            .font(.title3)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .background(.ultraThinMaterial.opacity(0.6))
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
                ForEach(library.index.lists.filter { $0.library == item.library && !$0.list.isSmart }) { entry in
                    Button(entry.list.name) {
                        run { try await library.add([item], to: entry) }
                    }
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

            Button("Move to trash", systemImage: "trash", role: .destructive) {
                confirmTrash = true
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .accessibilityLabel("More")
        .accessibilityIdentifier("more")
    }

    /// The photo `offset` places on (a key of the keyboard), none past the ends; not while zoomed in.
    private func step(_ offset: Int) {
        guard !zoomed, let index = items.firstIndex(where: { $0.id == current }), items.indices.contains(index + offset) else { return }
        withAnimation(.easeInOut(duration: 0.25)) { current = items[index + offset].id }
    }

    /// A photo that left what the viewer shows (into the trash, off the list): the next one comes, the viewer closes after the last.
    private func drop(_ item: PhotoItem) {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        items.remove(at: index)
        guard !items.isEmpty else {
            dismiss()
            return
        }

        current = items[min(index, items.count - 1)].id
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

    /// Shares the original (what the camera made, the development of MatPhoto is not in it), loaded into a temporary file first.
    private func share() {
        guard let item = currentItem else {
            return
        }

        preparingShare = true
        Task {
            defer { preparingShare = false }
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Share", isDirectory: true)
            try? FileManager.default.removeItem(at: folder)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent(item.media.fileName)
            guard let (temp, response) = try? await URLSession.shared.download(for: api.original(item.library, item.media.id)),
                  (response as? HTTPURLResponse)?.statusCode == 200 else {
                return
            }

            try? FileManager.default.moveItem(at: temp, to: file)
            sharing = ShareFile(url: file)
        }
    }

    static func title(_ item: PhotoItem) -> String {
        guard let date = LibraryIndex.dayFormatter.date(from: item.media.day) else {
            return item.media.day
        }

        return date.formatted(.dateTime.day().month(.wide).year())
    }

    static func subtitle(_ item: PhotoItem) -> String {
        let time = item.media.takenDate.count >= 16 ? String(item.media.takenDate.dropFirst(11).prefix(5)) : ""
        let album = item.media.albumPath.split(separator: "/").last.map(String.init) ?? ""
        return [time, album].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

struct ShareFile: Identifiable {
    let url: URL
    var id: URL { url }
}

struct ShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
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
    let tap: () -> Void

    @State private var image: UIImage?
    @State private var playing = false
    /// The page from top to bottom on the screen (global; not its x: that changes with every swipe).
    @State private var frame: ClosedRange<CGFloat> = 0...0

    /// What the bars cover of this page.
    private var videoInsets: EdgeInsets {
        guard let bars, frame.upperBound > frame.lowerBound else { return EdgeInsets() }
        return EdgeInsets(top: max(0, min(bars.lowerBound, frame.upperBound) - frame.lowerBound), leading: 0,
                          bottom: max(0, frame.upperBound - max(min(bars.upperBound, frame.upperBound), frame.lowerBound)), trailing: 0)
    }

    var body: some View {
        ZStack {
            if item.media.isVideo && playing {
                VideoPage(url: api.play(item.library, item.media.id), headers: api.authorizationHeaders, isCurrent: isCurrent)
                    .padding(videoInsets)
                    .animation(.easeInOut(duration: 0.2), value: bars)
            } else {
                ZoomableImage(image: image, zoomed: $zoomed, onTap: tap)
                if item.media.isVideo {
                    Button {
                        playing = true
                    } label: {
                        Image(systemName: "play.circle.fill")
                            .font(.system(size: 64))
                            .foregroundStyle(.white.opacity(0.9))
                            .shadow(radius: 6)
                    }
                    .accessibilityLabel("Play")
                }
            }
        }
        .onGeometryChange(for: ClosedRange<CGFloat>.self) { proxy in
            let global = proxy.frame(in: .global)
            return global.minY...max(global.minY, global.maxY)
        } action: { frame = $0 }
        .task(id: item.id) {
            let thumbKey = ImagePipeline.key(item, .thumb)
            if image == nil {
                image = ImagePipeline.shared.cached(thumbKey)
            }

            if image == nil {
                image = await ImagePipeline.shared.image(api.picture(item.library, item.media.id, .thumb), key: thumbKey, maxPixel: 360)
            }

            if let preview = await ImagePipeline.shared.image(api.picture(item.library, item.media.id, .preview), key: ImagePipeline.key(item, .preview), maxPixel: 2400) {
                image = preview
            }
        }
        .onChange(of: isCurrent) { _, current in
            if !current {
                playing = false
            }
        }
    }
}

/// A video of MatPhoto, played from the server (with the token in the header of the player). Played with sound also when the iPhone is on silent (it was
/// started by a tap on Play, as in Photos); music of another app pauses and goes on afterwards.
struct VideoPage: View {
    let url: URL
    let headers: [String: String]
    let isCurrent: Bool
    @State private var player: AVPlayer?

    var body: some View {
        VideoPlayer(player: player)
            .onAppear {
                let session = AVAudioSession.sharedInstance()
                try? session.setCategory(.playback, mode: .moviePlayback)
                try? session.setActive(true)
                let asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
                let player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
                self.player = player
                player.play()
            }
            .onDisappear {
                player?.pause()
                player = nil
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            }
            .onChange(of: isCurrent) { _, current in
                if !current {
                    player?.pause()
                }
            }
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

    private var marks: Marks {
        item.media.marks ?? Marks()
    }

    /// The date of the API is the local time of the camera without a zone: read as it is, shown in the words of the language.
    private static let takenFormat: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm"
        return formatter
    }()

    var body: some View {
        NavigationStack {
            List {
                MarksSection(marks: marks, editable: library.canWrite(item.library)) { changed in
                    let item = item
                    Task { @MainActor in
                        do {
                            try await library.setMarks(item, changed)
                        } catch {
                            failure = error.localizedDescription
                        }
                    }
                }

                FacesSection(item: item, library: library)

                Section {
                    LabeledContent("Taken", value: takenText)
                    LabeledContent("File", value: item.media.fileName)
                    LabeledContent("Album", value: item.media.albumPath.isEmpty ? "–" : item.media.albumPath)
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
                        if let exposure = exposureText {
                            Text(exposure).foregroundStyle(.secondary)
                        }
                    }
                }

                if let keywords = item.media.marks?.keywords, !keywords.isEmpty {
                    Section("Keywords") {
                        Text(keywords.joined(separator: ", "))
                    }
                }

                if let latitude = item.media.latitude, let longitude = item.media.longitude {
                    Section("Place") {
                        let place = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
                        Map(initialPosition: .region(MKCoordinateRegion(center: place, latitudinalMeters: 3000, longitudinalMeters: 3000))) {
                            Marker(item.media.fileName, coordinate: place)
                        }
                        .frame(height: 220)
                        .listRowInsets(EdgeInsets())
                    }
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

    private var takenText: String {
        if let date = Self.takenFormat.date(from: String(item.media.takenDate.prefix(16))) {
            return date.formatted(date: .long, time: .shortened)
        }

        return String(item.media.takenDate.replacingOccurrences(of: "T", with: " ").prefix(16))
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

    private var exposureText: String? {
        var parts: [String] = []
        if let f = item.media.fNumber, f > 0 {
            parts.append(String(format: "ƒ/%.1f", f))
        }
        if let t = item.media.exposureTime, t > 0 {
            parts.append(t >= 1 ? String(format: "%.1f s", t) : "1/\(Int((1 / t).rounded())) s")
        }
        if let iso = item.media.iso, iso > 0 {
            parts.append("ISO \(iso)")
        }
        if let focal = item.media.focalLength, focal > 0 {
            parts.append("\(Int(focal.rounded())) mm")
        }
        return parts.isEmpty ? nil : parts.joined(separator: "  ")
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
