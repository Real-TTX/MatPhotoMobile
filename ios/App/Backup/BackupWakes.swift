import Foundation

/// The two moments the person wants to know of the backup in the background, each on its own: when iOS last woke MatPhoto, and when photos were last backed up
/// that way. (A run of the history says neither: iOS wakes the app for nothing as well, and older runs go.)
enum BackupWakes {
    private static let wokenKey = "backup.lastWoken"
    private static let backedUpKey = "backup.lastBackgroundBackup"

    /// iOS woke the app, whatever came of it.
    static var woken: Date? {
        latest(wokenKey, BackupHistory.shared.lastBackground?.started)
    }

    /// Photos went, with the app not open.
    static var backedUp: Date? {
        latest(backedUpKey, BackupHistory.shared.all.first { $0.trigger.isBackground && $0.photos > 0 }.map { $0.ended ?? $0.started })
    }

    static func noteWoken(at date: Date = Date()) {
        AppGroup.defaults.set(date, forKey: wokenKey)
    }

    /// A run ended.
    static func note(_ run: BackupRun) {
        guard run.trigger.isBackground else { return }
        noteWoken(at: max(run.started, AppGroup.defaults.object(forKey: wokenKey) as? Date ?? .distantPast))
        if run.photos > 0 { AppGroup.defaults.set(run.ended ?? Date(), forKey: backedUpKey) }
    }

    /// The history cleared by the person forgets neither; one from before these dates were kept still knows them.
    private static func latest(_ key: String, _ inHistory: Date?) -> Date? {
        [AppGroup.defaults.object(forKey: key) as? Date, inHistory].compactMap { $0 }.max()
    }
}
