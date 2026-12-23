import Foundation

/// What woke the backup – the answer to "does it really run in the background?".
enum BackupTrigger: String, Codable, Sendable, CaseIterable {
    /// The app was open.
    case app
    /// "Back up now".
    case manual
    /// iOS gave the app a short time in the background (background app refresh).
    case refresh
    /// iOS gave the app minutes in the background (background processing, mostly at night on power).
    case processing
    /// "Back up now" going on after the app was left (iOS 26 and later, shown by the system).
    case continued
    /// The upload session of the system finished uploads and woke the app to start the next ones.
    case session

    var isBackground: Bool { self != .app && self != .manual }
}

/// One run of the backup: when, why, and what it did per target.
struct BackupRun: Codable, Identifiable, Hashable, Sendable {
    struct Result: Codable, Hashable, Sendable {
        /// Files uploaded, files the target had already, files that would not go (a Live Photo is two files).
        var uploaded = 0
        var duplicates = 0
        var failed = 0
        var bytes: Int64 = 0
        var errors: [String] = []
        /// Photos uploaded whole: what the person counts.
        var photos = 0

        /// The errors kept: with a NAS out of order every photo has one.
        static let maxErrors = 50

        var isEmpty: Bool { uploaded == 0 && photos == 0 && duplicates == 0 && failed == 0 && errors.isEmpty }

        mutating func add(error: String) {
            if errors.count < Self.maxErrors {
                errors.append(error)
            }
        }
    }

    let id: String
    let trigger: BackupTrigger
    let started: Date
    var ended: Date?
    /// Per target id.
    var results: [String: Result] = [:]
    /// Still to do when it ended (all targets together).
    var pending: Int?
    /// Why it ended early (the time iOS gave ran out, no network …).
    var note: String?

    /// What it did on all targets together.
    var total: Result {
        results.values.reduce(into: Result()) { sum, result in
            sum.photos += result.photos
            sum.uploaded += result.uploaded
            sum.duplicates += result.duplicates
            sum.failed += result.failed
            sum.bytes += result.bytes
        }
    }

    var photos: Int { total.photos }
    var uploaded: Int { total.uploaded }
    var duplicates: Int { total.duplicates }
    var failed: Int { total.failed }
    var bytes: Int64 { total.bytes }
    var didSomething: Bool { results.values.contains { !$0.isEmpty } }
}

extension BackupRun.Result {
    /// Older versions counted only files, and kept every error.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let uploaded = try container.decodeIfPresent(Int.self, forKey: .uploaded) ?? 0
        self.init(uploaded: uploaded, duplicates: try container.decodeIfPresent(Int.self, forKey: .duplicates) ?? 0,
                  failed: try container.decodeIfPresent(Int.self, forKey: .failed) ?? 0, bytes: try container.decodeIfPresent(Int64.self, forKey: .bytes) ?? 0,
                  errors: Array((try container.decodeIfPresent([String].self, forKey: .errors) ?? []).prefix(Self.maxErrors)),
                  photos: try container.decodeIfPresent(Int.self, forKey: .photos) ?? uploaded)
    }
}

/// The last runs of the backup, newest first, in the app group: those of the last `keepDays` days (7 unless the person chose otherwise), at most 300.
final class BackupHistory: @unchecked Sendable {
    static let shared = BackupHistory()
    static let limit = 300

    /// How long a run may be kept (days); 7 by default.
    static let keepDaysChoices = [1, 7, 30, 90]
    static let defaultKeepDays = 7
    private static let keepDaysKey = "backup.historyDays"

    /// How many days a run is kept: older ones go when the history is read, when a run is kept and when the person chooses fewer days.
    static var keepDays: Int {
        get {
            let days = AppGroup.defaults.integer(forKey: keepDaysKey)
            return days > 0 ? days : defaultKeepDays
        }
        set { AppGroup.defaults.set(max(1, newValue), forKey: keepDaysKey) }
    }

    private let lock = NSLock()
    private var runs: [BackupRun]
    private let file: BundledFile
    private let days: () -> Int

    init(file: URL = AppGroup.container.appendingPathComponent("Backup").appendingPathComponent("history.json"),
         keepDays: @escaping () -> Int = { BackupHistory.keepDays }) {
        self.file = BundledFile(file)
        days = keepDays
        runs = self.file.read().flatMap { try? JSONDecoder().decode([BackupRun].self, from: $0) } ?? []

        // no run of this start of the app is in it yet: one still open was going when the app ended, and says so instead of "Running …" for ever
        let open = runs.contains { $0.ended == nil }
        for index in runs.indices where runs[index].ended == nil {
            runs[index].ended = runs[index].started
            runs[index].note = runs[index].note
                ?? (runs[index].trigger.isBackground ? String(localized: "Ended by iOS") : String(localized: "MatPhoto was closed"))
        }

        if prune(now: Date()) || open {
            save()
        }
    }

    var all: [BackupRun] { lock.withLock { runs } }

    /// The newest run iOS started in the background.
    var lastBackground: BackupRun? { lock.withLock { runs.first { $0.trigger.isBackground } } }

    /// Keeps a run, or the newer state of one kept already: at once when it begins and when it ended, in between (it changes with every file) now and then.
    func keep(_ run: BackupRun) {
        let known = lock.withLock {
            let index = runs.firstIndex { $0.id == run.id }
            if let index {
                runs[index] = run
            } else {
                runs.insert(run, at: 0)
            }

            prune(now: Date())
            return index != nil
        }

        if known && run.ended == nil {
            file.changed(content)
        } else {
            save()
        }
    }

    /// Writes what is not in the file yet: iOS is about to suspend the app.
    func flush() {
        file.flush()
    }

    /// Lets the runs older than the days kept go now (after the person chose fewer days); true when some went.
    @discardableResult
    func pruneNow(now: Date = Date()) -> Bool {
        let pruned = lock.withLock { prune(now: now) }
        if pruned {
            save()
        }

        return pruned
    }

    /// The finished runs that started before the days kept go (a run still going stays), then all beyond `limit`. Called with the lock held (or in `init`).
    @discardableResult
    private func prune(now: Date) -> Bool {
        let before = runs.count
        let oldest = now.addingTimeInterval(-Double(max(1, days())) * 86_400)
        runs.removeAll { $0.ended != nil && $0.started < oldest }
        if runs.count > Self.limit {
            runs.removeLast(runs.count - Self.limit)
        }

        return runs.count != before
    }

    func clear() {
        lock.withLock { runs = [] }
        save()
    }

    /// (Never with the lock held: `content` takes it.)
    private func save() {
        file.changed(content)
        file.flush()
    }

    private func content() -> Data? {
        lock.withLock { try? JSONEncoder().encode(runs) }
    }
}
