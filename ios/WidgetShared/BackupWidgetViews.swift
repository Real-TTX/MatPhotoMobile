import MatKit
import SwiftUI
import WidgetKit

// The entry and views of the backup widget – compiled into the widgets and into the app (its DEBUG gallery of the widgets).

struct BackupEntry: TimelineEntry {
    let date: Date
    let summary: BackupSummary?
}

/// The state of the backup in one word, as the widget shows it.
///
/// The widget shows what the app wrote last (`BackupSummary`), and iOS makes it again without asking the app. So each entry judges for its own time how much
/// that still says (`holds`).
enum BackupState: Equatable {
    /// So long after the photos were counted "up to date" still holds. Most nights the app looks again; longer than a day and a half is no "now" any more.
    static let holds: TimeInterval = 36 * 3600

    /// No target: the backup is not set up.
    case off
    case noAccess
    case blocked(String)
    case working(Int?)
    case waiting(Int)
    /// Not every target was looked at yet: nobody knows whether something is left.
    case notCounted
    /// No photo is left, but files did not arrive yet. Their photos may be gone from the iPhone.
    case sending(Int)
    /// Nothing is on its way any more, but photos were given up on.
    case incomplete(Int)
    /// There is no photo in the choice: nothing is backed up.
    case empty
    /// Nobody looked at the photos for long: nothing was left then.
    case stale(Date)
    /// What is new is there; older photos are missing on a NAS, and the person went on without them.
    case partial
    /// Every photo the person lets the app see is at every target.
    case limited
    /// Every photo is at every target.
    case done

    /// The state at a time, which may be long after the app wrote it.
    init(_ summary: BackupSummary?, at date: Date) {
        guard let summary, !summary.targets.isEmpty else {
            self = .off
            return
        }

        let isOld = date.timeIntervalSince(summary.updated) > Self.holds
        if !summary.allowed {
            self = .noAccess
        } else if let blocked = summary.blocked {
            self = .blocked(blocked)
        } else if summary.running {
            // (iOS wakes the app for its uploads: nothing went since)
            self = isOld ? .stale(summary.updated) : .working(summary.pending.flatMap { $0 > 0 ? $0 : nil })
        } else if let pending = summary.pending, pending > 0 {
            self = .waiting(pending)
        } else if summary.targets.contains(where: { $0.pending == nil }) {
            self = .notCounted
        } else if summary.sending > 0 {
            self = isOld ? .stale(summary.updated) : .sending(summary.sending)
        } else if summary.skipped > 0 {
            self = .incomplete(summary.skipped)
        } else if summary.isEmpty {
            self = .empty
        } else if isOld {
            self = .stale(summary.updated)
        } else if summary.isPartial {
            self = .partial
        } else {
            self = summary.limited == true ? .limited : .done
        }
    }

    var icon: String {
        switch self {
        case .off, .empty: "circle.slash"
        case .noAccess: "lock"
        case .blocked, .incomplete, .partial, .limited: "exclamationmark.circle"
        case .working, .waiting, .sending: "arrow.up.circle"
        case .notCounted, .stale: "arrow.triangle.2.circlepath"
        case .done: "checkmark.circle"
        }
    }

    var color: Color {
        switch self {
        case .blocked, .noAccess, .incomplete, .partial, .limited: .orange
        case .done: .green
        default: MatTheme.orchidText
        }
    }

    /// `short`: for a narrow line (the lock screen, a target among others).
    func title(at date: Date, short: Bool = false) -> String {
        switch self {
        case .off: String(localized: "Backup is off")
        case .noAccess: String(localized: "No access to your photos")
        case .blocked: String(localized: "Backup stopped")
        case let .working(pending?): String(localized: "Backing up \(pending) photos")
        case .working(nil): String(localized: "Backing up …")
        case let .waiting(count): String(localized: "\(count) photos waiting")
        case .notCounted: String(localized: "Not counted yet")
        case let .sending(count): String(localized: "\(count) files on their way")
        case let .incomplete(count): String(localized: "\(count) photos not backed up")
        case .empty: String(localized: "No photos in the choice")
        case let .stale(checked):
            short ? String(localized: "Checked \(Self.relative(checked, to: date, short: true))")
                : String(localized: "Last checked \(Self.relative(checked, to: date))")
        case .partial: short ? String(localized: "Only new photos") : String(localized: "Only new photos backed up")
        case .limited: short ? String(localized: "Only selected photos") : String(localized: "Only selected photos backed up")
        case .done: String(localized: "Up to date")
        }
    }

    /// The line under it: what to do, what the numbers do not say, else how old they are or when something went last.
    func line(_ summary: BackupSummary?, at date: Date, short: Bool = false) -> String {
        switch self {
        case .off: return String(localized: "Choose in MatPhoto where your photos go.")
        case .noAccess: return String(localized: "Allow MatPhoto to read your photos.")
        case let .blocked(reason): return reason
        case .stale: return short ? String(localized: "Open MatPhoto") : String(localized: "Open MatPhoto to look again.")
        case .partial where !short: return String(localized: "Older photos are missing on the NAS.")
        default: break
        }

        // (the narrow line has no room for the sentence, and need not repeat the title)
        if summary?.limited == true, !short || self != .limited {
            return short ? String(localized: "Only selected photos") : String(localized: "MatPhoto sees only the selected photos.")
        }

        // (a photo taken since is not in "up to date": it says when that was)
        let isFinished = self == .done || self == .limited || self == .partial
        if let checked = summary?.updated, isFinished || (self != .notCounted && date.timeIntervalSince(checked) > Self.holds) {
            return String(localized: "Checked \(Self.relative(checked, to: date, short: short))")
        }

        return summary?.lastSuccess.map { String(localized: "Last backup \(Self.relative($0, to: date, short: short))") }
            ?? String(localized: "No backup yet")
    }

    var isBlocked: Bool {
        if case .blocked = self { return true }
        return false
    }

    /// "vor 5 Minuten"; on the lock screen "vor 5 Min." (the line is narrow there).
    static func relative(_ date: Date, to now: Date, short: Bool = false) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.dateTimeStyle = .named
        formatter.unitsStyle = short ? .short : .full
        return formatter.localizedString(for: min(date, now), relativeTo: now)
    }
}

struct BackupEntryView: View {
    let entry: BackupEntry
    /// The gallery of the app draws every family itself (`\.widgetFamily` is the system's).
    var forcedFamily: WidgetFamily?
    @Environment(\.widgetFamily) private var environmentFamily
    @Environment(\.isLuminanceReduced) private var dimmed

    private var family: WidgetFamily { forcedFamily ?? environmentFamily }

    private var state: BackupState { BackupState(entry.summary, at: entry.date) }
    private var title: Text { Text(verbatim: state.title(at: entry.date, short: family.isAccessory)) }
    private var line: Text { Text(verbatim: state.line(entry.summary, at: entry.date, short: family.isAccessory)) }

    var body: some View {
        content
            .widgetURL(WidgetLink.backup.url)
            .containerBackground(for: .widget) {
                if family.isAccessory {
                    Color.clear
                } else {
                    Color(uiColor: .systemBackground)
                }
            }
    }

    @ViewBuilder
    private var content: some View {
        switch family {
        case .accessoryInline:
            Label { inline } icon: { Image(systemName: state.icon) }
        case .accessoryCircular:
            circular
        case .accessoryRectangular:
            rectangular
        case .systemMedium:
            HStack(alignment: .top, spacing: 16) {
                main
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let summary = entry.summary, !summary.targets.isEmpty {
                    targets(summary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        default:
            main
        }
    }

    /// The state and the last backup (small, and the left of medium).
    private var main: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Image(systemName: "arrow.up.circle")
                    .foregroundStyle(MatTheme.orchidText)
                    .widgetAccentable()
                Text("Photo backup")
            }
            .font(.caption.weight(.semibold))

            Spacer(minLength: 0)

            Image(systemName: state.icon)
                .font(.system(size: 30, weight: .medium))
                .foregroundStyle(state.color)
                .widgetAccentable()
            title
                .font(.headline)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
            line
                .font(.caption2)
                .secondaryUnlessDimmed(dimmed)
                .lineLimit(3)
                // why it stopped may name a server: hidden while locked
                .privacySensitive(state.isBlocked)
        }
        // (its full width: else each state would begin somewhere else, in the middle of the small widget)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func targets(_ summary: BackupSummary) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(summary.targets.prefix(3), id: \.id) { target in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: target.nas ? "externaldrive" : "photo.stack")
                        .font(.caption)
                        .foregroundStyle(MatTheme.orchidText)
                        .widgetAccentable()
                    VStack(alignment: .leading, spacing: 1) {
                        // the name of a server or a NAS: hidden while the iPhone is locked (StandBy)
                        Text(verbatim: target.name)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                            .privacySensitive()
                        Text(verbatim: targetLine(target, of: summary))
                            .font(.caption2)
                            .secondaryUnlessDimmed(dimmed)
                            .lineLimit(1)
                        if let waiting = target.waiting, waiting > 0 {
                            Text("\(waiting) to sort in MatPhoto")
                                .font(.caption2)
                                .secondaryUnlessDimmed(dimmed)
                                .lineLimit(1)
                        }
                    }
                }
            }
            Spacer(minLength: 0)
        }
    }

    /// One target, judged as if it were the only one.
    private func targetLine(_ target: BackupSummary.Target, of summary: BackupSummary) -> String {
        var alone = summary
        alone.targets = [target]
        switch BackupState(alone, at: entry.date) {
        case .blocked: return String(localized: "Stopped")
        case .working: return String(localized: "Backing up …")
        case let state: return state.title(at: entry.date, short: true)
        }
    }

    /// (Without the heading of the other sizes it says what is up to date.)
    private var inline: Text {
        state == .done ? Text("Backup up to date") : title
    }

    /// The number still to back up (or given up on), else the symbol of the state alone (larger).
    private var circularCount: Int? {
        switch state {
        case let .waiting(count), let .working(count?), let .incomplete(count): count
        default: nil
        }
    }

    private var circular: some View {
        ZStack {
            AccessoryWidgetBackground()
            VStack(spacing: 0) {
                Image(systemName: state.icon)
                    .font(.system(size: circularCount == nil ? 22 : 15, weight: .semibold))
                if let count = circularCount {
                    Text(count, format: .number.notation(.compactName))
                        .font(.system(.title3, design: .rounded).weight(.bold))
                        .minimumScaleFactor(0.5)
                        .lineLimit(1)
                }
            }
            .widgetAccentable()
            .padding(4)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(inline)
    }

    private var rectangular: some View {
        VStack(alignment: .leading, spacing: 0) {
            Label { Text("Photo backup") } icon: { Image(systemName: state.icon) }
                .font(.headline)
                .lineLimit(1)
                .widgetAccentable()
            title
                .font(.body.weight(.semibold))
                .lineLimit(1)
            line
                .font(.subheadline)
                .secondaryUnlessDimmed(dimmed)
                .lineLimit(1)
                // why it stopped may name a server: hidden while locked
                .privacySensitive(state.isBlocked)
        }
        .minimumScaleFactor(0.75)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

