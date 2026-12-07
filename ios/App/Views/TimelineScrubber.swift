import Observation
import SwiftUI

// MARK: - The months along the track

/// The months of a grid of days (newest first) and where each one starts in it: the model of the scrubber at the right edge. The grid is not laid out
/// for this – its height is reckoned from the rows of each day (the tiles are square) –, so it stays cheap with tens of thousands of photos.
struct ScrubberTrack: Equatable {
    /// How the grid is drawn.
    struct Layout: Hashable {
        var columns: Int
        var width: CGFloat
        /// The height of the header of a day.
        var dayHeader: CGFloat = 32
        var spacing: CGFloat = 2
    }

    /// The content of the scroll view as it is now: its height and the part of it on the screen.
    struct Frame: Equatable {
        var content: CGFloat
        var visible: CGFloat
    }

    struct Month: Equatable {
        /// `2026-12`
        let key: String
        /// The newest day of the month: where a jump goes to.
        let section: String
        /// Where the month starts in the content, in points.
        let top: CGFloat
        /// "December 2026"
        let label: String

        var year: String { String(key.prefix(4)) }
    }

    /// A year written along the track.
    struct YearMark: Equatable, Identifiable {
        /// Its newest month.
        let month: Int
        let year: String
        /// 0 at the top of the track, 1 at its end.
        let position: CGFloat

        var id: Int { month }
    }

    let months: [Month]
    /// The newest month of each year, newest year first.
    let years: [Int]
    /// The height of the grid reckoned.
    let height: CGFloat

    init(sections: [DaySection], layout: Layout, locale: Locale = .current) {
        let columns = max(1, layout.columns)
        let tile = max(1, (layout.width - layout.spacing * CGFloat(columns - 1)) / CGFloat(columns))
        var y: CGFloat = 0
        var months: [Month] = []
        var years: [Int] = []
        for section in sections {
            let key = String(section.id.prefix(7))
            if months.last?.key != key {
                if months.last?.year != String(key.prefix(4)) {
                    years.append(months.count)
                }
                months.append(Month(key: key, section: section.id, top: y, label: Self.label(ofMonth: key, locale: locale)))
            }

            let rows = (section.items.count + columns - 1) / columns
            y += layout.dayHeader + layout.spacing + CGFloat(rows) * (tile + layout.spacing)
        }

        self.months = months
        self.years = years
        height = y
    }

    /// "December 2026" for `2026-12`.
    static func label(ofMonth key: String, locale: Locale = .current) -> String {
        let parts = key.split(separator: "-")
        guard parts.count == 2, let year = Int(parts[0]), let month = Int(parts[1]), (1...12).contains(month) else {
            return key.isEmpty ? String(localized: "No date") : key
        }

        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        guard let date = calendar.date(from: DateComponents(year: year, month: month, day: 15, hour: 12)) else {
            return key
        }

        return date.formatted(Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone).month(.wide).year())
    }

    /// Worth a scrubber: two months or more, and a grid of three screens or more.
    func useful(_ frame: Frame) -> Bool {
        months.count > 1 && frame.visible > 0 && height >= 3 * frame.visible
    }

    /// Where the month starts along the track: 0 at the top, 1 at the end. The content is the one measured (the grid reckoned is scaled to it); the months
    /// on its last screen are all at the end – the grid scrolls no further.
    func position(_ index: Int, _ frame: Frame) -> CGFloat {
        let content = frame.content > 0 ? frame.content : height
        let scale = height > 0 ? content / height : 1
        return min(1, max(0, months[index].top * scale / max(1, content - frame.visible)))
    }

    /// The month at that point of the track: the last one that starts at it or above (`tolerance` points further down count too).
    func month(at fraction: CGFloat, _ frame: Frame, tolerance: CGFloat = 0) -> Int {
        let content = frame.content > 0 ? frame.content : height
        let limit = fraction + tolerance / max(1, content - frame.visible)
        var low = 0
        var high = months.count - 1
        var found = 0
        while low <= high {
            let middle = (low + high) / 2
            if position(middle, frame) <= limit {
                found = middle
                low = middle + 1
            } else {
                high = middle - 1
            }
        }

        return found
    }

    /// The month just above along the track (VoiceOver: one up). Months sharing the end count as one.
    func newer(than index: Int, _ frame: Frame) -> Int? {
        guard index > 0, index < months.count else { return nil }
        let here = position(index, frame)
        var other = index - 1
        while other >= 0 && position(other, frame) >= here {
            other -= 1
        }

        return other >= 0 ? other : nil
    }

    /// The month just below along the track (VoiceOver: one down); at the end the oldest.
    func older(than index: Int, _ frame: Frame) -> Int? {
        guard index + 1 < months.count else { return nil }
        let next = month(at: position(index + 1, frame), frame)
        return next > index ? next : nil
    }

    /// The newest month of the year before (`step` -1, newer) or after (`step` 1, older) the year of the month.
    func year(from index: Int, step: Int) -> Int? {
        guard let here = years.lastIndex(where: { $0 <= index }) else { return nil }
        let other = here + step
        return years.indices.contains(other) ? years[other] : nil
    }

    /// The years to write along a track of `length` points, newest first: one too close (`spacing`) to the one above is left out.
    func yearMarks(length: CGFloat, spacing: CGFloat, _ frame: Frame) -> [YearMark] {
        var marks: [YearMark] = []
        var last = -CGFloat.infinity
        for index in years {
            let position = position(index, frame)
            guard position * length - last >= spacing else { continue }
            marks.append(YearMark(month: index, year: months[index].year, position: position))
            last = position * length
        }

        return marks
    }
}

// MARK: - Where the grid is

/// Where a scroll view is.
struct ScrollMetrics: Equatable {
    /// How far it is scrolled from the top of the content.
    var offset: CGFloat
    var content: CGFloat
    /// The height of the content on the screen (between the bars).
    var visible: CGFloat
    var width: CGFloat
}

/// What the scrubber of a grid knows of its scroll view, written while it scrolls. Only the scrubber reads what changes while scrolling, so the grid
/// itself is not drawn again.
@Observable
@MainActor
final class ScrubberState {
    /// 0 at the top of the grid, 1 at its end.
    private(set) var progress: CGFloat = 0
    private(set) var content: CGFloat = 0
    private(set) var visible: CGFloat = 0
    private(set) var width: CGFloat = 0
    /// The height of the header of a day, measured.
    private(set) var dayHeader: CGFloat = 32
    /// The grid has a scrubber (its own scroll indicator is hidden then).
    var available = false
    /// The handle is shown: while the grid scrolls and shortly after.
    private(set) var shown = false
    /// The month and the years are shown: while the handle is dragged and shortly after.
    private(set) var scrubbing = false

    @ObservationIgnored private var offset: CGFloat?
    @ObservationIgnored private var dragging = false
    @ObservationIgnored private var hideAt = Date.distantPast
    @ObservationIgnored private var hiding: Task<Void, Never>?
    @ObservationIgnored private var legacyRest: CGFloat?
    @ObservationIgnored var legacyViewport: CGSize = .zero

    var frame: ScrubberTrack.Frame { ScrubberTrack.Frame(content: content, visible: visible) }

    /// How long the handle stays after the grid stopped (after a drag half a second more). UI tests (DEBUG): `-ScrubberLinger 8` – XCUITest takes
    /// longer than a finger to find the handle.
    private static let linger: TimeInterval = {
        #if DEBUG
        let seconds = UserDefaults.standard.double(forKey: "ScrubberLinger")
        if seconds > 0 {
            return seconds
        }
        #endif
        return 1.5
    }()

    func measured(dayHeader height: CGFloat) {
        if height > 0 && abs(height - dayHeader) > 0.5 {
            dayHeader = height
        }
    }

    func scrolled(_ metrics: ScrollMetrics) {
        let progress = min(1, max(0, metrics.offset / max(1, metrics.content - metrics.visible)))
        if progress != self.progress { self.progress = progress }
        if metrics.content != content { content = metrics.content }
        if metrics.visible != visible { visible = metrics.visible }
        if metrics.width != width { width = metrics.width }
        defer { offset = metrics.offset }
        // the first measure, and a grid whose content changed (photos loaded), show nothing
        guard let last = offset, abs(metrics.offset - last) > 0.5, available else { return }
        show(for: Self.linger)
    }

    /// iOS 17: the frame of the grid in its scroll view (`frame(in: .scrollView)`); the first one is its top.
    func legacyContent(_ frame: CGRect) {
        let rest = legacyRest ?? frame.minY
        legacyRest = rest
        scrolled(ScrollMetrics(offset: rest - frame.minY, content: frame.height, visible: legacyViewport.height, width: legacyViewport.width))
    }

    func beginScrub() {
        dragging = true
        scrubbing = true
        show(for: Self.linger + 0.5)
    }

    func endScrub() {
        dragging = false
        show(for: Self.linger + 0.5)
    }

    /// A year was tapped: the month and the years stay a moment longer.
    func tapped() {
        show(for: Self.linger + 0.5)
    }

    /// Shows the handle (again) for that long at least; it fades then, unless it is held.
    func show(for seconds: TimeInterval) {
        hideAt = max(hideAt, Date().addingTimeInterval(seconds))
        if !shown { shown = true }
        guard hiding == nil else { return }
        hiding = Task { [weak self] in
            while true {
                guard let self else { return }
                let wait = self.hideAt.timeIntervalSinceNow
                if wait <= 0 && !self.dragging { break }
                try? await Task.sleep(for: .seconds(max(wait, 0.25)))
            }

            guard let self else { return }
            self.shown = false
            self.scrubbing = false
            self.hiding = nil
        }
    }
}

extension View {
    /// Tells the scrubber where the scroll view is: iOS 18 through its scroll geometry, iOS 17 through its size and `scrubberContent` on the grid.
    @ViewBuilder
    func scrubberScroll(_ state: ScrubberState) -> some View {
        if #available(iOS 18.0, *) {
            onScrollGeometryChange(for: ScrollMetrics.self) { geometry in
                let insets = geometry.contentInsets
                return ScrollMetrics(offset: geometry.contentOffset.y + insets.top,
                                     content: geometry.contentSize.height,
                                     visible: geometry.containerSize.height - insets.top - insets.bottom,
                                     width: geometry.containerSize.width - insets.leading - insets.trailing)
            } action: { _, metrics in
                state.scrolled(metrics)
            }
        } else {
            onGeometryChange(for: CGSize.self) { $0.size } action: { state.legacyViewport = $0 }
        }
    }

    /// iOS 17: the frame of the grid in its scroll view (iOS 18 reads the scroll view itself).
    @ViewBuilder
    func scrubberContent(_ state: ScrubberState) -> some View {
        if #available(iOS 18.0, *) {
            self
        } else {
            onGeometryChange(for: CGRect.self) { $0.frame(in: .scrollView) } action: { state.legacyContent($0) }
        }
    }
}

// MARK: - The scrubber

/// The handle at the right edge of a grid of days, like Google Photos and the years of MatPhoto's web (`photos.js`, "scrubber"): it shows while the
/// grid scrolls and fades out shortly after; dragged, it jumps from month to month (scrolled to the newest day of each, a light tick each time) with the
/// month in a bubble beside it and the years along the track – a year is tapped too. Only for grids of three screens or more with two months or more.
/// VoiceOver: an adjustable element, month by month, with the actions newer and older year; always shown then.
struct TimelineScrubber: View {
    let sections: [DaySection]
    let columns: Int
    let state: ScrubberState
    /// Scrolls the grid to the day of that id.
    let jump: (String) -> Void

    @State private var track: ScrubberTrack?

    var body: some View {
        let layout = ScrubberTrack.Layout(columns: columns, width: state.width, dayHeader: state.dayHeader)
        Group {
            if let track, track.months.count > 1 {
                ScrubberOverlay(track: track, state: state, jump: jump)
            }
        }
        .onChange(of: TrackKey(layout: layout, sections: Self.fingerprint(sections)), initial: true) {
            track = layout.width > 0 ? ScrubberTrack(sections: sections, layout: layout) : nil
        }
    }

    /// The days and how many photos each has: what the track is reckoned from.
    private static func fingerprint(_ sections: [DaySection]) -> Int {
        var hasher = Hasher()
        hasher.combine(sections.count)
        for section in sections {
            hasher.combine(section.id)
            hasher.combine(section.items.count)
        }

        return hasher.finalize()
    }
}

private struct TrackKey: Equatable {
    let layout: ScrubberTrack.Layout
    let sections: Int
}

private struct ScrubberOverlay: View {
    let track: ScrubberTrack
    let state: ScrubberState
    let jump: (String) -> Void

    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    /// The month shown (in the bubble, to VoiceOver).
    @State private var month = 0
    /// Where the handle is while it is dragged (0…1), and where the finger holds it.
    @State private var drag: CGFloat?
    @State private var grab: CGFloat = 0
    /// After a jump the month shown stays until the grid got there.
    @State private var pinnedUntil = Date.distantPast
    @State private var height: CGFloat = 0

    private static let handle = CGSize(width: 30, height: 48)
    private static let edge: CGFloat = 4
    /// Below the header of the day pinned at the top, above the bottom.
    private static let top: CGFloat = 40
    private static let bottom: CGFloat = 12
    private static let space = "scrubber"

    private var length: CGFloat { max(1, height - Self.top - Self.bottom - Self.handle.height) }
    private var current: Int { min(max(0, month), track.months.count - 1) }

    var body: some View {
        let frame = state.frame
        let useful = track.useful(frame)
        let visible = useful && (voiceOver || state.shown || drag != nil)
        let handleTop = Self.top + (drag ?? state.progress) * length

        ZStack(alignment: .topTrailing) {
            if state.scrubbing {
                // the year under the handle is in the bubble
                ForEach(track.yearMarks(length: length, spacing: 26, frame).filter { abs(Self.top + $0.position * length - handleTop) > 36 }) { mark in
                    yearMark(mark)
                        .frame(height: Self.handle.height)
                        .offset(y: Self.top + mark.position * length)
                }
                .transition(.opacity)

                bubble
                    .frame(height: Self.handle.height)
                    .padding(.trailing, Self.edge + Self.handle.width + 10)
                    .offset(y: handleTop)
                    .transition(.opacity)
            }

            handle(frame)
                .offset(y: handleTop)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        .coordinateSpace(.named(Self.space))
        .opacity(visible ? 1 : 0)
        .allowsHitTesting(visible)
        .accessibilityHidden(!visible)
        .animation(.easeInOut(duration: 0.25), value: visible)
        .animation(.easeInOut(duration: 0.2), value: state.scrubbing)
        .sensoryFeedback(.selection, trigger: month) { _, _ in drag != nil }
        .onChange(of: state.progress, initial: true) {
            follow(frame)
        }
        .onChange(of: useful, initial: true) {
            state.available = useful
        }
        .onDisappear {
            state.available = false
        }
    }

    private func handle(_ frame: ScrubberTrack.Frame) -> some View {
        Image(systemName: "chevron.up.chevron.down")
            .font(.footnote.weight(.bold))
            .foregroundStyle(.secondary)
            .frame(width: Self.handle.width, height: Self.handle.height)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(.separator, lineWidth: 0.5))
            .shadow(color: .black.opacity(0.2), radius: 4, y: 1)
            .padding(.trailing, Self.edge)
            // a wider place to hold it
            .padding(.leading, 14)
            .contentShape(Rectangle())
            .gesture(dragging(frame))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Timeline"))
            .accessibilityValue(track.months[current].label)
            .accessibilityHint(Text("Swipe up or down to go to a newer or older month."))
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment:
                    if let index = track.newer(than: current, frame) { go(to: index) }
                case .decrement:
                    if let index = track.older(than: current, frame) { go(to: index) }
                @unknown default:
                    break
                }
            }
            .accessibilityAction(named: Text("Newer year")) {
                if let index = track.year(from: current, step: -1) { go(to: index) }
            }
            .accessibilityAction(named: Text("Older year")) {
                if let index = track.year(from: current, step: 1) { go(to: index) }
            }
            .accessibilityIdentifier("scrubber")
    }

    private var bubble: some View {
        Text(track.months[current].label)
            .font(.subheadline.weight(.semibold))
            .monospacedDigit()
            .lineLimit(1)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(.separator, lineWidth: 0.5))
            .shadow(color: .black.opacity(0.2), radius: 6, y: 2)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .accessibilityIdentifier("scrubberMonth")
    }

    private func yearMark(_ mark: ScrubberTrack.YearMark) -> some View {
        Button {
            go(to: mark.month)
            state.tapped()
        } label: {
            Text(verbatim: mark.year)
                .font(.caption.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(track.months[current].year == mark.year ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(.thinMaterial, in: Capsule())
        }
        .buttonStyle(.plain)
        .padding(.trailing, Self.edge + 2)
        .accessibilityHidden(true)
    }

    private func dragging(_ frame: ScrubberTrack.Frame) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
            .onChanged { value in
                if drag == nil {
                    grab = value.startLocation.y - (Self.top + state.progress * length)
                    state.beginScrub()
                }

                let fraction = min(1, max(0, (value.location.y - grab - Self.top) / length))
                drag = fraction
                let index = track.month(at: fraction, frame, tolerance: 24)
                if index != current {
                    go(to: index)
                }
            }
            .onEnded { _ in
                drag = nil
                state.endScrub()
            }
    }

    /// The month shown follows the grid while it scrolls (not while the handle is dragged, nor right after a jump).
    private func follow(_ frame: ScrubberTrack.Frame) {
        guard drag == nil, Date() >= pinnedUntil else { return }
        let index = track.month(at: state.progress, frame, tolerance: 24)
        if index != month {
            month = index
        }
    }

    private func go(to index: Int) {
        guard track.months.indices.contains(index) else { return }
        month = index
        pinnedUntil = Date().addingTimeInterval(0.6)
        jump(track.months[index].section)
    }
}
