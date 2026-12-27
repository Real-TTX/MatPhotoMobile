import SwiftUI

/// "Improve" while it is open: the values, the pictures of them, one at a time and always of the newest.
@MainActor @Observable
final class ImproveModel {
    let item: PhotoItem
    private let api: PhotoAPI

    /// What the sidecar has; nil until MatPhoto answered.
    private(set) var opened: Development?
    private(set) var draft = Development()
    private(set) var looks: [PhotoLook] = []

    private(set) var picture: UIImage?
    private(set) var before: UIImage?
    private(set) var tiles: [String: UIImage] = [:]
    /// The last picture asked for did not come.
    private(set) var failed = false

    /// The longest edge of the photo on the screen, in pixels.
    @ObservationIgnored var edge = 1280
    @ObservationIgnored private var isSliding = false
    @ObservationIgnored private var updating = false
    /// The address of the picture shown.
    @ObservationIgnored private var shown: URL?

    /// A slider moves: a smaller picture is there sooner.
    static let slidingEdge = 800
    static let tileEdge = 240

    init(item: PhotoItem, api: PhotoAPI) {
        self.item = item
        self.api = api
        // what the viewer shows, until the first one is there
        picture = ImagePipeline.shared.cached(ImagePipeline.key(item, .preview)) ?? ImagePipeline.shared.cached(ImagePipeline.key(item, .thumb))
    }

    var changes: [String: JSONValue] { opened.map { draft.changes(since: $0) } ?? [:] }

    /// The look whose values these are.
    var worn: String? { looks.first { $0.develop.tone == draft.tone }?.key }

    /// The development and the looks, the photo, then the small pictures one after the other.
    func load() async throws {
        if opened == nil {
            let tone = try await api.tone(item.library, item.media.id)
            opened = tone.develop
            draft = tone.develop
            looks = [.original] + tone.looks
        }

        await update()
        for look in looks where tiles[look.key] == nil {
            guard !Task.isCancelled else { return }
            tiles[look.key] = await image(look.develop, edge: Self.tileEdge)
        }
    }

    func set(_ field: String, _ value: Double, sliding: Bool) {
        guard opened != nil, draft[field] != value || sliding != isSliding else { return }
        draft[field] = value
        isSliding = sliding
        Task { await update() }
    }

    /// The finger left the slider: the photo in full.
    func rest() {
        guard isSliding else { return }
        isSliding = false
        Task { await update() }
    }

    func wear(_ look: PhotoLook) {
        guard opened != nil else { return }
        draft.wear(look.develop)
        isSliding = false
        Task { await update() }
    }

    func loadBefore() async {
        guard before == nil else { return }
        before = await image(Development(), edge: edge)
        if before == nil {
            failed = true
        }
    }

    /// One picture at a time: what was changed while it was on its way is asked for right after, only the newest.
    func update() async {
        guard !updating, opened != nil else { return }
        updating = true
        defer { updating = false }
        while !Task.isCancelled {
            let edge = isSliding ? min(Self.slidingEdge, edge) : edge
            let request = api.draft(item.library, item.media.id, draft, edge: edge)
            guard request.url != shown || failed else { return }
            guard let image = await image(draft, edge: edge) else {
                failed = !Task.isCancelled
                return
            }

            failed = false
            shown = request.url
            picture = image
        }
    }

    private func image(_ develop: Development, edge: Int) async -> UIImage? {
        guard let data = try? await api.client.send(api.draft(item.library, item.media.id, develop, edge: edge)).0 else { return nil }
        return await Task.detached(priority: .userInitiated) { UIImage(data: data)?.preparingForDisplay() }.value
    }
}

/// A few sliders and a row of looks for a photo, the same as in MatPhoto and MatPhoto Desktop: the photo, the looks below it, the sliders under them – beside them
/// on a wide screen. "Done" saves the values that changed into the development of the photo; the file stays as it is.
struct ImproveView: View {
    let library: PhotoLibrary
    let api: PhotoAPI
    /// The photo as it is after "Done".
    let saved: (PhotoItem) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var model: ImproveModel
    @ScaledMetric(relativeTo: .caption2) private var lookWords: CGFloat = 92
    @State private var compares = false
    /// Where the line between before and after is, over the width of the photo.
    @State private var split: CGFloat = 0.5
    @State private var askingToDiscard = false
    @State private var saving = false
    @State private var failure: String?
    /// It never got what it starts with: the page closes after the message.
    @State private var cannotOpen = false

    init(library: PhotoLibrary, api: PhotoAPI, item: PhotoItem, saved: @escaping (PhotoItem) -> Void) {
        self.library = library
        self.api = api
        self.saved = saved
        _model = State(initialValue: ImproveModel(item: item, api: api))
    }

    var body: some View {
        NavigationStack {
            GeometryReader { screen in
                let beside = screen.size.width > screen.size.height
                let layout = beside ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
                layout {
                    VStack(spacing: 0) {
                        photo
                        looks(small: beside && screen.size.height < 500)
                    }
                    sliders
                        .frame(width: beside ? min(380, max(300, screen.size.width * 0.34)) : nil)
                        .frame(height: beside ? nil : Self.slidersHeight(on: screen.size.height))
                }
            }
            .background(Color.black)
            .navigationTitle("Improve")
            .navigationBarTitleDisplayMode(.inline)
            .solidBar(.black)
            .toolbar { bar }
            .alert("Discard the changes?", isPresented: $askingToDiscard) {
                Button("Discard", role: .destructive) { dismiss() }
                Button("Cancel", role: .cancel) {}
            }
        }
        .preferredColorScheme(.dark)
        .task { await open() }
        .alert("That did not work", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK", role: .cancel) {
                if cannotOpen { dismiss() }
            }
        } message: {
            Text(failure ?? "")
        }
    }

    @ToolbarContentBuilder
    private var bar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("Cancel") {
                if model.changes.isEmpty { dismiss() } else { askingToDiscard = true }
            }
            .disabled(saving)
            .keyboardShortcut(.cancelAction)
            .accessibilityIdentifier("cancelImprove")
        }
        ToolbarItem(placement: .confirmationAction) {
            if saving {
                ProgressView()
            } else {
                Button("Done") { save() }
                    .disabled(model.opened == nil)
                    .accessibilityIdentifier("saveImprove")
            }
        }
    }

    // MARK: - the photo

    private var photo: some View {
        GeometryReader { box in
            let rect = Self.fit(model.picture?.size ?? .zero, into: box.size)
            ZStack(alignment: .topLeading) {
                Color.black
                if let picture = model.picture {
                    Image(uiImage: picture)
                        .resizable()
                        .frame(width: rect.width, height: rect.height)
                        .accessibilityLabel(ThumbnailTile.spoken(model.item))
                        .accessibilityIdentifier("improvedPhoto")
                    if compares, let before = model.before {
                        comparison(before, rect.size)
                    }
                } else {
                    ProgressView()
                        .controlSize(.large)
                        .frame(width: box.size.width, height: box.size.height)
                }
            }
            .frame(width: rect.width, height: rect.height, alignment: .topLeading)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                guard rect.width > 0 else { return }
                split = min(max(drag.location.x / rect.width, 0), 1)
            }, including: compares ? .all : .none)
            .position(x: box.size.width / 2, y: box.size.height / 2)
            .overlay(alignment: .bottom) { problem }
            .onAppear { measure(box.size) }
            .onChange(of: box.size) { _, size in measure(size) }
        }
        .environment(\.layoutDirection, .leftToRight)
        .clipped()
    }

    /// Before on the left of the line, after on the right of it.
    private func comparison(_ before: UIImage, _ size: CGSize) -> some View {
        ZStack(alignment: .topLeading) {
            Image(uiImage: before)
                .resizable()
                .frame(width: size.width, height: size.height)
                .mask(alignment: .leading) { Rectangle().frame(width: size.width * split) }
                .accessibilityHidden(true)
            HStack {
                badge("Before")
                Spacer()
                badge("After")
            }
            .padding(10)
            .frame(width: size.width)
            Rectangle()
                .fill(.white)
                .frame(width: 2, height: size.height)
                .shadow(radius: 2)
                .overlay {
                    Image(systemName: "arrow.left.and.right")
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(.black)
                        .frame(width: 44, height: 44)
                        .background(.white, in: Circle())
                        .shadow(radius: 3)
                }
                .offset(x: size.width * split - 1)
                .accessibilityElement()
                .accessibilityLabel("Before and after")
                .accessibilityValue(Text(Double(split).formatted(.percent.precision(.fractionLength(0)))))
                .accessibilityAdjustableAction { direction in
                    split = min(max(split + (direction == .increment ? 0.1 : -0.1), 0), 1)
                }
                .accessibilityIdentifier("compareLine")
        }
    }

    private func badge(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(.black.opacity(0.6), in: Capsule())
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private var problem: some View {
        if model.failed {
            Button("Try again") { Task { try? await model.load() } }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .frame(minHeight: 44)
                .background(.black.opacity(0.6), in: Capsule())
                .padding(.bottom, 12)
                .accessibilityIdentifier("improveTryAgain")
        }
    }

    // MARK: - the looks

    private func looks(small: Bool) -> some View {
        let width: CGFloat = small ? 64 : 92
        // (large letters: two lines of its name have room below the picture)
        let words = min(132, max(width, lookWords))
        return ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 10) {
                    ForEach(model.looks) { look in
                        let isWorn = model.worn == look.key
                        Button {
                            model.wear(look)
                            withAnimation { proxy.scrollTo(look.key) }
                        } label: {
                            VStack(spacing: 5) {
                                Color(white: 0.14)
                                    .overlay {
                                        if let tile = model.tiles[look.key] {
                                            Image(uiImage: tile).resizable().scaledToFill()
                                        }
                                    }
                                    .frame(width: width, height: width * 0.75)
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                                    .overlay {
                                        RoundedRectangle(cornerRadius: 10)
                                            .stroke(isWorn ? AnyShapeStyle(.tint) : AnyShapeStyle(.clear), lineWidth: 2.5)
                                            .padding(-3)
                                    }
                                if !small {
                                    Text(look.title)
                                        .font(.caption2)
                                        .foregroundStyle(isWorn ? .white : Color(white: 0.75))
                                        .multilineTextAlignment(.center)
                                        .lineLimit(2, reservesSpace: true)
                                        .frame(width: words)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(look.title)
                        .accessibilityAddTraits(isWorn ? .isSelected : [])
                        .accessibilityIdentifier("look-\(look.key)")
                        .id(look.key)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, small ? 12 : 4)
            }
            .scrollIndicators(.hidden)
        }
        // (as high as its names need: with large letters the second line lay below the sliders)
        .fixedSize(horizontal: false, vertical: true)
        .frame(minHeight: small ? 72 : 118)
        .disabled(saving)
    }

    // MARK: - the sliders

    private var sliders: some View {
        ScrollView {
            VStack(spacing: 14) {
                ForEach(ToneSlider.all) { slider in
                    if slider.startsGroup {
                        Divider()
                    }
                    ToneRow(slider: slider, value: model.draft[slider.field]) { value, sliding in
                        model.set(slider.field, value, sliding: sliding)
                    } rested: {
                        model.rest()
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
        }
        .scrollBounceBehavior(.basedOnSize)
        .disabled(model.opened == nil || saving)
        // (a row of its own: the bar at the bottom of iOS 26 floats, and its buttons lay on the name of a slider)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            ViewThatFits(in: .horizontal) {
                actions.labelStyle(.titleAndIcon)
                actions.labelStyle(.titleOnly)
                actions.labelStyle(.iconOnly)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color(.secondarySystemBackground))
            // (no Divider: across the page is an HStack, there it would stand upright)
            .overlay(alignment: .top) { Color(.separator).frame(height: 0.5) }
        }
        .background(Color(.secondarySystemBackground))
    }

    private var actions: some View {
        HStack(spacing: 8) {
            Button {
                model.wear(.original)
            } label: {
                Label("Reset", systemImage: "arrow.counterclockwise")
            }
            .buttonStyle(ActionStyle())
            .disabled(model.draft.tone.isEmpty || saving)
            .accessibilityIdentifier("resetImprove")
            Spacer(minLength: 0)
            Button {
                compare(!compares)
            } label: {
                Label("Before and after", systemImage: "rectangle.split.2x1")
            }
            .buttonStyle(ActionStyle(isOn: compares))
            .accessibilityAddTraits(compares ? .isSelected : [])
            .disabled(model.opened == nil)
            .keyboardShortcut("y", modifiers: [])
            .accessibilityIdentifier("compare")
        }
    }

    // MARK: - what it does

    private func open() async {
        do {
            try await model.load()
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            cannotOpen = true
            failure = ErrorText.of(error)
        }
    }

    private func compare(_ on: Bool) {
        Task {
            if on { await model.loadBefore() }
            withAnimation(.easeInOut(duration: 0.15)) { compares = on && model.before != nil }
        }
    }

    private func save() {
        let changes = model.changes
        guard !changes.isEmpty else {
            dismiss()
            return
        }

        saving = true
        Task { @MainActor in
            defer { saving = false }
            do {
                let item = try await library.develop(model.item, changes)
                // the viewer shows it at once, not the old one first
                _ = await ImagePipeline.shared.image(api.picture(item.library, item.media.id, .preview), key: ImagePipeline.key(item, .preview), maxPixel: 2400)
                saved(item)
                dismiss()
            } catch {
                failure = ErrorText.of(error)
            }
        }
    }

    /// How large a picture fills the screen: in steps, so a small change of the room asks for no other one.
    private func measure(_ size: CGSize) {
        model.edge = Self.edge(size, scale: UITraitCollection.current.displayScale)
        Task { await model.update() }
    }

    static func edge(_ size: CGSize, scale: CGFloat) -> Int {
        min(1920, max(640, Int((max(size.width, size.height) * max(scale, 1) / 160).rounded(.up)) * 160))
    }

    /// How much of an upright screen the sliders take: on an iPad all of them are in sight, on an iPhone the photo comes first and they scroll.
    static func slidersHeight(on height: CGFloat) -> CGFloat {
        height > 900 ? min(600, height * 0.54) : height * 0.46
    }

    /// A picture as large as it fits, in the middle.
    static func fit(_ picture: CGSize, into box: CGSize) -> CGRect {
        guard picture.width > 0, picture.height > 0, box.width > 0, box.height > 0 else { return CGRect(origin: .zero, size: box) }
        let scale = min(box.width / picture.width, box.height / picture.height)
        let size = CGSize(width: picture.width * scale, height: picture.height * scale)
        return CGRect(x: (box.width - size.width) / 2, y: (box.height - size.height) / 2, width: size.width, height: size.height)
    }
}

/// A button in the row under the sliders, filled while it is on.
private struct ActionStyle: ButtonStyle {
    var isOn = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline)
            .lineLimit(1)
            .padding(.horizontal, 14)
            .frame(minWidth: 44, minHeight: 44)
            .foregroundStyle(isOn ? AnyShapeStyle(Color.black) : AnyShapeStyle(.tint))
            .background(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(Color(.tertiarySystemFill)), in: Capsule())
            .contentShape(Capsule())
            .opacity(!isEnabled ? 0.4 : configuration.isPressed ? 0.6 : 1)
    }
}

/// A slider with its name and its value; a double tap on the name sets it back.
private struct ToneRow: View {
    let slider: ToneSlider
    let value: Double
    let set: (Double, Bool) -> Void
    let rested: () -> Void
    @State private var sliding = false

    var body: some View {
        VStack(spacing: 2) {
            HStack {
                Text(slider.title)
                Spacer()
                Text(slider.text(value))
                    .monospacedDigit()
                    .foregroundStyle(value == 0 ? .secondary : .primary)
                    .fontWeight(value == 0 ? .regular : .semibold)
            }
            .font(.subheadline)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { set(0, false) }
            .accessibilityHidden(true)
            track
                .accessibilityLabel(slider.title)
                .accessibilityValue(slider.text(value))
                .accessibilityIdentifier("tone-\(slider.field)")
        }
    }

    private var binding: Binding<Double> {
        Binding(get: { value }, set: { set(slider.rounded($0), sliding) })
    }

    @ViewBuilder
    private var track: some View {
        // (the filled part begins at 0, also in the middle of the track: iOS 26)
        if #available(iOS 26.0, *) {
            Slider(value: binding, in: slider.range, neutralValue: 0) {
                Text(slider.title)
            } currentValueLabel: {
                Text(slider.text(value))
            } minimumValueLabel: {
                EmptyView()
            } maximumValueLabel: {
                EmptyView()
            } onEditingChanged: { edited($0) }
        } else {
            Slider(value: binding, in: slider.range) { Text(slider.title) } onEditingChanged: { edited($0) }
        }
    }

    private func edited(_ now: Bool) {
        sliding = now
        if !now { rested() }
    }
}
