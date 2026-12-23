import Foundation
import WidgetKit

/// Hands the backup widget the state of the backup (`BackupService.publish`): written when it says something new, the widget made again at most every
/// 10 seconds (a run publishes after every file) – and at once when iOS is about to suspend the app (`flush`).
final class BackupWidgetFeed: @unchecked Sendable {
    static let shared = BackupWidgetFeed()
    /// The fewest seconds between two reloads.
    static let interval: TimeInterval = 10

    private let lock = NSLock()
    private let save: (BackupSummary) -> Void
    private let reload: () -> Void
    private var last: BackupSummary?
    private var lastReload = Date.distantPast
    private var reloadPlanned = false

    init(last: BackupSummary? = WidgetStore.backup(), save: @escaping (BackupSummary) -> Void = { WidgetStore.save($0) },
         reload: @escaping () -> Void = { WidgetCenter.shared.reloadTimelines(ofKind: WidgetStore.backupKind) }) {
        self.last = last
        self.save = save
        self.reload = reload
    }

    /// `voided`: the targets whose last numbers say nothing any more (`BackupSummary.keeping`).
    func update(_ now: BackupSummary, voided: Set<String> = []) {
        let reloadIn: TimeInterval? = lock.withLock {
            let summary = now.keeping(last, except: voided)
            guard summary.isNews(after: last) else { return nil }
            last = summary
            save(summary)
            guard !reloadPlanned else { return nil }
            reloadPlanned = true
            return max(0, Self.interval - Date().timeIntervalSince(lastReload))
        }

        guard let reloadIn else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + reloadIn) { self.flush() }
    }

    /// A reload that waits for its time comes now. (Suspended before it, the app would leave the widget with the state before for hours.)
    func flush() {
        let isPlanned = lock.withLock {
            guard reloadPlanned else { return false }
            reloadPlanned = false
            lastReload = Date()
            return true
        }

        if isPlanned {
            reload()
        }
    }
}

extension BackupSummary {
    /// So much later the same state is written again: `updated` says how old it is.
    static let again: TimeInterval = 3600

    /// The last numbers of a target stay until it is counted anew: an iPhone that just looks at its photos would show "not counted yet" where everything is
    /// backed up. `voided`: targets that back up something else now, or to another place.
    func keeping(_ last: BackupSummary?, except voided: Set<String> = []) -> BackupSummary {
        guard let last, last.allowed == allowed, (last.limited ?? false) == (limited ?? false) else { return self }
        var kept = self
        for (index, target) in targets.enumerated() where !voided.contains(target.id) {
            guard let before = last.targets.first(where: { $0.id == target.id }) else { continue }
            if target.waiting == nil {
                kept.targets[index].waiting = before.waiting
            }

            guard target.pending == nil, before.pending != nil else { continue }
            kept.targets[index].pending = before.pending
            kept.targets[index].skipped = before.skipped
            kept.targets[index].total = before.total
            // (the uploads an earlier start of the app left with iOS are not counted yet either)
            kept.targets[index].sending = [target.sending, before.sending].compactMap { $0 }.max()
            kept.updated = min(kept.updated, last.updated)
        }

        return kept
    }

    /// Whether the widget has something to show that it did not show before: another state, or the same found again later.
    func isNews(after last: BackupSummary?) -> Bool {
        guard let last else { return true }
        var same = self
        same.updated = last.updated
        return same != last || abs(updated.timeIntervalSince(last.updated)) >= Self.again
    }
}
