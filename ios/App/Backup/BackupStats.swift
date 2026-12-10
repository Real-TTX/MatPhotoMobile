import Foundation

/// What the backup did on one day (local time): kept a year, so the bars per day outlive the 300 runs of `BackupHistory`.
struct BackupDay: Codable, Hashable, Sendable, Identifiable {
    /// `yyyy-MM-dd` of the iPhone's calendar.
    let day: String
    /// Files uploaded (a Live Photo is a photo and a video), their bytes.
    var files = 0
    var bytes: Int64 = 0
    /// Of them uploaded while the app was not open (iOS's upload, refresh, processing, continued).
    var backgroundFiles = 0
    var backgroundBytes: Int64 = 0
    /// Files the target had already, files that failed.
    var duplicates = 0
    var failed = 0
    /// Files per hour of the day (0–23), to see when iOS lets the backup run.
    var hours: [Int] = Array(repeating: 0, count: 24)
    var backgroundHours: [Int] = Array(repeating: 0, count: 24)
    /// Files per target id.
    var targets: [String: Int] = [:]

    var id: String { day }
    var date: Date { BackupStats.date(of: day) ?? .distantPast }
    var foregroundFiles: Int { files - backgroundFiles }
    var isEmpty: Bool { files == 0 && duplicates == 0 && failed == 0 }

    init(day: String) {
        self.day = day
    }

    init(from decoder: Decoder) throws {
        // every field may be missing in a file of an older version
        let container = try decoder.container(keyedBy: CodingKeys.self)
        day = try container.decode(String.self, forKey: .day)
        files = try container.decodeIfPresent(Int.self, forKey: .files) ?? 0
        bytes = try container.decodeIfPresent(Int64.self, forKey: .bytes) ?? 0
        backgroundFiles = try container.decodeIfPresent(Int.self, forKey: .backgroundFiles) ?? 0
        backgroundBytes = try container.decodeIfPresent(Int64.self, forKey: .backgroundBytes) ?? 0
        duplicates = try container.decodeIfPresent(Int.self, forKey: .duplicates) ?? 0
        failed = try container.decodeIfPresent(Int.self, forKey: .failed) ?? 0
        hours = Self.day(try container.decodeIfPresent([Int].self, forKey: .hours))
        backgroundHours = Self.day(try container.decodeIfPresent([Int].self, forKey: .backgroundHours))
        targets = try container.decodeIfPresent([String: Int].self, forKey: .targets) ?? [:]
    }

    private static func day(_ hours: [Int]?) -> [Int] {
        guard let hours, hours.count == 24 else { return Array(repeating: 0, count: 24) }
        return hours
    }

    private enum CodingKeys: String, CodingKey {
        case day, files, bytes, backgroundFiles, backgroundBytes, duplicates, failed, hours, backgroundHours, targets
    }
}

/// The numbers of the backup per day (`stats.json` in the app group, a year), and the speed of the last minutes (in memory).
final class BackupStats: @unchecked Sendable {
    static let shared = BackupStats()
    /// Days kept.
    static let keepDays = 400
    /// The window of the speed shown ("4.2 MB/s"): uploads finished in the last minutes.
    static let speedWindow: TimeInterval = 5 * 60

    private let lock = NSLock()
    private var days: [String: BackupDay]
    private var recent: [(at: Date, bytes: Int64)] = []
    private let file: URL?

    init(file: URL? = AppGroup.container.appendingPathComponent("Backup").appendingPathComponent("stats.json")) {
        self.file = file
        if let file {
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        }

        if let file, let data = try? Data(contentsOf: file), let stored = try? JSONDecoder().decode([BackupDay].self, from: data) {
            days = Dictionary(stored.map { ($0.day, $0) }, uniquingKeysWith: { first, _ in first })
        } else {
            days = [:]
        }

        #if DEBUG
        // the screenshots: a month of backups as the bars would show them
        if ProcessInfo.processInfo.environment["MATPHOTO_DEMO_STATS"] == "1" {
            days = Dictionary(uniqueKeysWithValues: Self.demo(now: Date()).map { ($0.day, $0) })
        }
        #endif
    }

    /// Counts what a run did on one target (the difference of its result before and after a change).
    func add(uploaded: Int, bytes: Int64, duplicates: Int, failed: Int, background: Bool, target: String, at moment: Date = Date()) {
        guard uploaded != 0 || duplicates != 0 || failed != 0 else { return }
        lock.withLock {
            let key = Self.key(of: moment)
            var day = days[key] ?? BackupDay(day: key)
            let hour = Calendar.current.component(.hour, from: moment)
            day.files += uploaded
            day.bytes += bytes
            day.duplicates += duplicates
            day.failed += failed
            day.hours[hour] += uploaded
            if background {
                day.backgroundFiles += uploaded
                day.backgroundBytes += bytes
                day.backgroundHours[hour] += uploaded
            }

            if uploaded > 0 {
                day.targets[target, default: 0] += uploaded
                recent.append((moment, bytes))
            }

            days[key] = day
            prune(now: moment)
            save()
        }
    }

    /// The last `count` days up to today, the empty ones too (oldest first: the bars from left to right).
    func last(_ count: Int, now: Date = Date()) -> [BackupDay] {
        lock.withLock {
            let calendar = Calendar.current
            let today = calendar.startOfDay(for: now)
            return (0..<count).reversed().map { back in
                let key = Self.key(of: calendar.date(byAdding: .day, value: -back, to: today) ?? today)
                return days[key] ?? BackupDay(day: key)
            }
        }
    }

    /// Every day kept with something in it.
    var all: [BackupDay] { lock.withLock { days.values.filter { !$0.isEmpty }.sorted { $0.day < $1.day } } }

    /// Bytes per second of the uploads finished in the last minutes, or nil with fewer than three.
    func speed(now: Date = Date()) -> Double? {
        lock.withLock {
            let window = recent.filter { now.timeIntervalSince($0.at) <= Self.speedWindow }
            guard window.count >= 3, let first = window.first?.at else { return nil }
            // from the first finished upload of the window to now: a pause after it lowers the speed, as it should
            let span = max(now.timeIntervalSince(first), 20)
            return Double(window.reduce(0) { $0 + $1.bytes }) / span
        }
    }

    func clear() {
        lock.withLock {
            days = [:]
            recent = []
            save()
        }
    }

    private func prune(now: Date) {
        recent.removeAll { now.timeIntervalSince($0.at) > Self.speedWindow }
        if days.count > Self.keepDays {
            for key in days.keys.sorted().prefix(days.count - Self.keepDays) {
                days.removeValue(forKey: key)
            }
        }
    }

    private func save() {
        guard let file, let data = try? JSONEncoder().encode(Array(days.values)) else { return }
        try? data.write(to: file, options: .atomic)
    }

    static func key(of date: Date) -> String {
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    static func date(of key: String) -> Date? {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return Calendar.current.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    #if DEBUG
    /// A month of plausible backups: in the evening with the app open, at night in the background, a big day after a holiday.
    static func demo(now: Date) -> [BackupDay] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        var generator = SeededGenerator(seed: 7)
        return (0..<30).compactMap { back -> BackupDay? in
            guard let date = calendar.date(byAdding: .day, value: -back, to: today) else { return nil }
            var day = BackupDay(day: key(of: date))
            let holiday = back == 9
            let foreground = holiday ? 310 : Int.random(in: 0...28, using: &generator)
            let background = holiday ? 420 : Int.random(in: 0...45, using: &generator)
            for _ in 0..<foreground {
                day.hours[[8, 12, 13, 18, 19, 20, 21].randomElement(using: &generator)!] += 1
            }
            for _ in 0..<background {
                day.backgroundHours[[0, 1, 2, 3, 4, 5, 23].randomElement(using: &generator)!] += 1
            }
            for hour in 0..<24 {
                day.hours[hour] += day.backgroundHours[hour]
            }
            day.files = foreground + background
            day.backgroundFiles = background
            day.bytes = Int64(day.files) * Int64.random(in: 2_800_000...4_200_000, using: &generator)
            day.backgroundBytes = Int64(background) * 3_400_000
            day.duplicates = back % 6 == 0 ? 3 : 0
            day.targets = ["test-matphoto-target": day.files]
            return day
        }
    }

    private struct SeededGenerator: RandomNumberGenerator {
        var state: UInt64
        init(seed: UInt64) { state = seed &* 0x9E37_79B9_7F4A_7C15 }
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }
    #endif
}

/// How long the backup still needs: the photos left × what a photo weighed so far ÷ the speed (the last minutes', else the typical one of earlier runs).
struct BackupEstimate: Equatable, Sendable {
    /// Photos left (the target with the most), photos done.
    var pending: Int
    var done: Int
    /// Bytes left (an estimate) and bytes per second (nil: no speed known yet).
    var bytesLeft: Int64
    var speed: Double?
    /// The speed is the one measured now (not the typical one of earlier runs).
    var live: Bool

    var fraction: Double { pending + done == 0 ? 1 : Double(done) / Double(pending + done) }
    var seconds: TimeInterval? {
        guard pending > 0, let speed, speed > 0 else { return nil }
        return Double(bytesLeft) / speed
    }

    /// - Parameters:
    ///   - targets: per target the photos left, done, and the files/bytes uploaded there so far (the weight of a photo)
    ///   - live: the speed of the last minutes; `runs`: the history, for the typical speed when nothing is uploading now
    static func make(targets: [(pending: Int, done: Int, files: Int, duplicates: Int, bytes: Int64)], live: Double?, runs: [BackupRun]) -> BackupEstimate {
        guard let worst = targets.max(by: { $0.pending < $1.pending }) else {
            return BackupEstimate(pending: 0, done: 0, bytesLeft: 0, speed: nil, live: false)
        }

        // a photo of this iPhone weighs what the files uploaded so far weighed per photo; 3 MB before anything was uploaded
        let files = targets.reduce(0) { $0 + $1.files }
        let bytes = targets.reduce(Int64(0)) { $0 + $1.bytes }
        let filesPerPhoto = worst.done > 0 ? max(1, Double(worst.files + worst.duplicates) / Double(worst.done)) : 1.1
        let perFile = files > 0 ? Double(bytes) / Double(files) : 3_000_000
        let bytesLeft = Int64(Double(worst.pending) * filesPerPhoto * perFile)
        return BackupEstimate(pending: worst.pending, done: worst.done, bytesLeft: bytesLeft, speed: live ?? typicalSpeed(runs), live: live != nil)
    }

    /// The speed of the runs of the last two weeks that uploaded at least 20 MB (the median: one slow night does not decide it).
    static func typicalSpeed(_ runs: [BackupRun], now: Date = Date()) -> Double? {
        let speeds = runs.compactMap { run -> Double? in
            guard let ended = run.ended, now.timeIntervalSince(ended) < 14 * 24 * 3600, run.bytes >= 20_000_000 else { return nil }
            let seconds = ended.timeIntervalSince(run.started)
            return seconds >= 10 ? Double(run.bytes) / seconds : nil
        }.sorted()
        return speeds.isEmpty ? nil : speeds[speeds.count / 2]
    }
}
