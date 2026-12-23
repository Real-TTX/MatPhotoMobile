import Foundation

/// When the backup may run while the app is not open (the person's choice, Backup › In the background › Schedule). iOS decides the moment: the app asks
/// for a background task "not before" a time – a long one at the charger (`BGProcessingTask`, `requiresExternalPower` when `onlyCharging`) and a short
/// refresh as the fallback – and iOS runs it when it likes (mostly while the iPhone charges, idle, in Wi-Fi). Uploads handed to iOS while the app was
/// open go on regardless; `off` stops only the background tasks.
struct BackupSchedule: Codable, Equatable {
    enum Mode: String, Codable, CaseIterable {
        /// As often as iOS lets it (a long task from half an hour on, a short one every quarter hour or so).
        case automatic
        /// From a time of the night on (`start`), going on until the morning while photos are left.
        case nightly
        /// No background tasks (the app backs up while open, "Back up in the background" and the uploads already with iOS still go).
        case off
    }

    var mode: Mode = .automatic
    /// The start of the night, minutes after midnight (`nightly`).
    var start = 60
    /// A background task backs up only while the iPhone charges (the long task asks iOS for the charger; a short one finding none does nothing).
    var onlyCharging = true
    /// In a background task only in Wi-Fi (also for a target that may use mobile data while the app is open).
    var wifiOnly = false

    /// How long the night is: from `start` on, a run that left photos asks again in a quarter of an hour; later, the next night.
    static let nightHours = 6

    private static let key = "backup.schedule"

    static var current: BackupSchedule {
        get {
            AppGroup.defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(BackupSchedule.self, from: $0) } ?? BackupSchedule()
        }
        set {
            AppGroup.defaults.set(try? JSONEncoder().encode(newValue), forKey: key)
        }
    }

    /// "Only in Wi-Fi" is asked once, at the target. A schedule that says so from before hands it to the targets: more often in Wi-Fi than asked, never on mobile
    /// data against the wish.
    static func moveWiFi() {
        var schedule = current
        guard schedule.wifiOnly else { return }
        for var target in BackupTargets.all() where !target.wifiOnly {
            target.wifiOnly = true
            BackupTargets.put(target)
        }
        schedule.wifiOnly = false
        current = schedule
    }

    init() {}

    init(from decoder: Decoder) throws {
        // every field may be missing (a setting of an older version)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        mode = (try? container.decodeIfPresent(Mode.self, forKey: .mode)) ?? .automatic
        start = (try? container.decodeIfPresent(Int.self, forKey: .start)) ?? 60
        onlyCharging = (try? container.decodeIfPresent(Bool.self, forKey: .onlyCharging)) ?? true
        wifiOnly = (try? container.decodeIfPresent(Bool.self, forKey: .wifiOnly)) ?? false
    }

    /// The time asked of iOS for the next background task ("not before"), nil when switched off. `pending`: photos are left after a run (in the night
    /// it asks again soon).
    func nextStart(after now: Date, pending: Bool, calendar: Calendar = .current) -> Date? {
        switch mode {
        case .off:
            return nil
        case .automatic:
            return now.addingTimeInterval(pending ? 15 * 60 : 30 * 60)
        case .nightly:
            let today = calendar.startOfDay(for: now)
            let startToday = calendar.date(byAdding: .minute, value: start, to: today) ?? now
            // inside the night that began today or yesterday: soon again while photos are left
            for begin in [startToday, calendar.date(byAdding: .day, value: -1, to: startToday) ?? startToday] {
                let end = begin.addingTimeInterval(TimeInterval(Self.nightHours * 3600))
                if now >= begin && now < end {
                    return pending ? now.addingTimeInterval(15 * 60) : calendar.date(byAdding: .day, value: 1, to: begin)
                }
            }

            return startToday > now ? startToday : calendar.date(byAdding: .day, value: 1, to: startToday)
        }
    }

    /// Whether a short task now (the refresh) may back up: with `onlyCharging` only at the charger; at night only in the night.
    func allowsShortRun(at now: Date, charging: Bool, calendar: Calendar = .current) -> Bool {
        if mode == .off || (onlyCharging && !charging) {
            return false
        }

        guard mode == .nightly else { return true }
        let startToday = calendar.date(byAdding: .minute, value: start, to: calendar.startOfDay(for: now)) ?? now
        return [startToday, calendar.date(byAdding: .day, value: -1, to: startToday) ?? startToday].contains { begin in
            now >= begin && now < begin.addingTimeInterval(TimeInterval(Self.nightHours * 3600))
        }
    }

    /// The start as a date of today (for the time picker).
    func startDate(calendar: Calendar = .current) -> Date {
        calendar.date(byAdding: .minute, value: start, to: calendar.startOfDay(for: Date())) ?? Date()
    }

    static func minutes(of date: Date, calendar: Calendar = .current) -> Int {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
    }
}
