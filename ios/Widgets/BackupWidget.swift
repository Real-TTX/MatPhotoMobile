import MatKit
import SwiftUI
import WidgetKit

struct BackupEntry: TimelineEntry {
    let date: Date
    let summary: BackupSummary?
}

/// The state of the backup in one word, as the widget shows it.
enum BackupState: Equatable {
    /// No target: the backup is not set up.
    case off
    case noAccess
    case blocked(String)
    case working(Int?)
    case waiting(Int)
    case notCounted
    case done

    init(_ summary: BackupSummary?) {
        guard let summary, !summary.targets.isEmpty else {
            self = .off
            return
        }

        if !summary.allowed {
            self = .noAccess
        } else if let blocked = summary.blocked {
            self = .blocked(blocked)
        } else if summary.running {
            self = .working(summary.pending)
        } else if let pending = summary.pending {
            self = pending > 0 ? .waiting(pending) : .done
        } else {
            self = .notCounted
        }
    }

    var icon: String {
        switch self {
        case .off: "icloud.slash"
        case .noAccess: "lock"
        case .blocked: "exclamationmark.icloud"
        case .working: "arrow.triangle.2.circlepath.icloud"
        case .waiting, .notCounted: "icloud.and.arrow.up"
        case .done: "checkmark.icloud"
        }
    }

    var color: Color {
        switch self {
        case .blocked, .noAccess: .orange
        case .done: .green
        default: MatTheme.orchidText
        }
    }

    var title: Text {
        switch self {
        case .off: Text("Backup is off")
        case .noAccess: Text("No access to your photos")
        case .blocked: Text("Backup stopped")
        case let .working(pending): pending.map { Text("Backing up \($0) photos") } ?? Text("Backing up …")
        case let .waiting(count): Text("\(count) photos waiting")
        case .notCounted: Text("Not counted yet")
        case .done: Text("Up to date")
        }
    }

    var detail: Text? {
        switch self {
        case .off: Text("Choose in MatPhoto where your photos go.")
        case .noAccess: Text("Allow MatPhoto to read your photos.")
        case let .blocked(reason): Text(verbatim: reason)
        default: nil
        }
    }
}

struct BackupProvider: TimelineProvider {
    func placeholder(in context: Context) -> BackupEntry {
        BackupEntry(date: Date(), summary: BackupSummary(updated: Date(), allowed: true, targets: [
            BackupSummary.Target(id: "sample", name: "MatPhoto", nas: false, pending: 0, done: 1200, running: 0, lastSuccess: Date().addingTimeInterval(-600),
                                 blocked: nil, error: nil, waiting: nil),
        ]))
    }

    func getSnapshot(in context: Context, completion: @escaping (BackupEntry) -> Void) {
        let summary = WidgetStore.backup()
        completion(summary == nil && context.isPreview ? placeholder(in: context) : BackupEntry(date: Date(), summary: summary))
    }

    /// The same state every quarter of an hour for four hours: "last backup 2 hours ago" stays true.
    func getTimeline(in context: Context, completion: @escaping (Timeline<BackupEntry>) -> Void) {
        let summary = WidgetStore.backup()
        let now = Date()
        let entries = (0..<16).map { BackupEntry(date: now.addingTimeInterval(Double($0) * 15 * 60), summary: summary) }
        completion(Timeline(entries: entries, policy: .atEnd))
    }
}

struct BackupEntryView: View {
    let entry: BackupEntry
    @Environment(\.widgetFamily) private var family

    private var state: BackupState { BackupState(entry.summary) }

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
                Image(systemName: "icloud.and.arrow.up")
                    .foregroundStyle(MatTheme.orchidText)
                    .widgetAccentable()
                Text("Backup")
            }
            .font(.caption.weight(.semibold))

            Spacer(minLength: 0)

            Image(systemName: state.icon)
                .font(.system(size: 30, weight: .medium))
                .foregroundStyle(state.color)
                .widgetAccentable()
            state.title
                .font(.headline)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
            if let detail = state.detail {
                detail
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            } else {
                lastBackup
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .frame(maxHeight: .infinity, alignment: .topLeading)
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
                        Text(verbatim: target.name)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                        targetLine(target)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        if let waiting = target.waiting, waiting > 0 {
                            Text("\(waiting) to sort in MatPhoto")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func targetLine(_ target: BackupSummary.Target) -> Text {
        if target.blocked != nil {
            return Text("Stopped")
        }

        if target.running > 0 {
            return Text("Backing up …")
        }

        guard let pending = target.pending else {
            return Text("Not counted yet")
        }

        return pending > 0 ? Text("\(pending) photos waiting") : Text("Up to date")
    }

    private var lastBackup: Text {
        guard let last = entry.summary?.lastSuccess else {
            // everything there without an upload of this device (MatPhoto had the photos): when that was found
            if state == .done, let checked = entry.summary?.updated {
                return Text("Checked \(Self.relative(checked, to: entry.date))")
            }

            return Text("No backup yet")
        }

        return Text("Last backup \(Self.relative(last, to: entry.date))")
    }

    static func relative(_ date: Date, to now: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.dateTimeStyle = .named
        formatter.unitsStyle = .full
        return formatter.localizedString(for: min(date, now), relativeTo: now)
    }

    private var inline: Text {
        switch state {
        case .done: Text("Backup up to date")
        case let .waiting(count): Text("\(count) photos waiting")
        default: state.title
        }
    }

    private var circular: some View {
        ZStack {
            AccessoryWidgetBackground()
            VStack(spacing: 0) {
                Image(systemName: state.icon)
                    .font(.system(size: 16, weight: .semibold))
                switch state {
                case let .waiting(count), let .working(count?):
                    Text(count, format: .number.notation(.compactName))
                        .font(.system(.caption, design: .rounded).weight(.semibold))
                        .minimumScaleFactor(0.6)
                default:
                    EmptyView()
                }
            }
            .widgetAccentable()
        }
    }

    private var rectangular: some View {
        VStack(alignment: .leading, spacing: 1) {
            Label { Text("Backup") } icon: { Image(systemName: state.icon) }
                .font(.headline)
                .widgetAccentable()
            state.title
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
            (state.detail ?? lastBackup)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct BackupWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetStore.backupKind, provider: BackupProvider()) { entry in
            BackupEntryView(entry: entry)
        }
        .configurationDisplayName("Backup")
        .description("Whether the photos of this iPhone are backed up, and when they were last.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

@main
struct MatPhotoWidgets: WidgetBundle {
    var body: some Widget {
        MemoriesWidget()
        PhotoWidget()
        BackupWidget()
    }
}
