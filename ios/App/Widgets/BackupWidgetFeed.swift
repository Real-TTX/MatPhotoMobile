import Foundation
import WidgetKit

/// Hands the backup widget the state of the backup (`BackupService.publish`): written when it changed, the widget made again at most every 10 seconds
/// (a run publishes after every file).
final class BackupWidgetFeed: @unchecked Sendable {
    static let shared = BackupWidgetFeed()

    private let lock = NSLock()
    private var last: BackupSummary?
    private var lastReload = Date.distantPast
    private var reloadPlanned = false

    init() {
        last = WidgetStore.backup()
    }

    func update(_ summary: BackupSummary) {
        let reloadIn: TimeInterval? = lock.withLock {
            var compared = summary
            compared.updated = last?.updated ?? summary.updated
            guard compared != last else { return nil }
            last = summary
            WidgetStore.save(summary)
            guard !reloadPlanned else { return nil }
            reloadPlanned = true
            return max(0, 10 - Date().timeIntervalSince(lastReload))
        }

        guard let reloadIn else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + reloadIn) {
            self.lock.withLock {
                self.reloadPlanned = false
                self.lastReload = Date()
            }
            WidgetCenter.shared.reloadTimelines(ofKind: WidgetStore.backupKind)
        }
    }
}
