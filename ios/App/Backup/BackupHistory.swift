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
        var uploaded = 0
        var duplicates = 0
        var failed = 0
        var bytes: Int64 = 0
        var errors: [String] = []

        var isEmpty: Bool { uploaded == 0 && duplicates == 0 && failed == 0 && errors.isEmpty }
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

    var uploaded: Int { results.values.reduce(0) { $0 + $1.uploaded } }
    var duplicates: Int { results.values.reduce(0) { $0 + $1.duplicates } }
    var failed: Int { results.values.reduce(0) { $0 + $1.failed } }
    var bytes: Int64 { results.values.reduce(0) { $0 + $1.bytes } }
    var didSomething: Bool { results.values.contains { !$0.isEmpty } }
}

/// The last runs of the backup, newest first (at most 300), in the app group.
final class BackupHistory: @unchecked Sendable {
    static let shared = BackupHistory()
    static let limit = 300

    private let lock = NSLock()
    private var runs: [BackupRun]
    private let file: URL

    init(file: URL = AppGroup.container.appendingPathComponent("Backup").appendingPathComponent("history.json")) {
        self.file = file
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: file), let runs = try? JSONDecoder().decode([BackupRun].self, from: data) {
            self.runs = runs
        } else {
            runs = []
        }
    }

    var all: [BackupRun] { lock.withLock { runs } }

    /// The newest run iOS started in the background.
    var lastBackground: BackupRun? { lock.withLock { runs.first { $0.trigger.isBackground } } }

    /// Keeps a finished run (or the newer state of one kept already).
    func keep(_ run: BackupRun) {
        lock.withLock {
            if let index = runs.firstIndex(where: { $0.id == run.id }) {
                runs[index] = run
            } else {
                runs.insert(run, at: 0)
                if runs.count > Self.limit {
                    runs.removeLast(runs.count - Self.limit)
                }
            }

            save()
        }
    }

    func clear() {
        lock.withLock {
            runs = []
            save()
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(runs) {
            try? data.write(to: file, options: .atomic)
        }
    }
}
