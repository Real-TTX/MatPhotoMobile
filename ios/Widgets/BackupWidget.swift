import MatKit
import SwiftUI
import WidgetKit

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

    /// The same state every quarter of an hour for four hours: how old it is stays true, and whether it still holds (`BackupState`).
    func getTimeline(in context: Context, completion: @escaping (Timeline<BackupEntry>) -> Void) {
        let summary = WidgetStore.backup()
        let now = Date()
        let entries = (0..<16).map { BackupEntry(date: now.addingTimeInterval(Double($0) * 15 * 60), summary: summary) }
        completion(Timeline(entries: entries, policy: .atEnd))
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
        BackupActivityWidget()
    }
}
