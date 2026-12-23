import Foundation

/// What the backup did on one day (local time): kept a year, so the bars per day outlive the 300 runs of `BackupHistory`.
struct BackupDay: Codable, Hashable, Sendable, Identifiable {
    /// `yyyy-MM-dd` in the time zone of the iPhone (`Calendar.folders`).
    fileprivate(set) var day: String
    /// Photos uploaded whole: what the views show. A Live Photo is one photo of two files.
    var photos = 0
    /// Files uploaded, their bytes.
    var files = 0
    var bytes: Int64 = 0
    /// Of them uploaded while the app was not open (iOS's upload, refresh, processing, continued).
    var backgroundPhotos = 0
    var backgroundFiles = 0
    var backgroundBytes: Int64 = 0
    /// Files the target had already, files that failed.
    var duplicates = 0
    var failed = 0
    /// Photos per hour of the day (0–23), to see when iOS lets the backup run.
    var hours: [Int] = Array(repeating: 0, count: 24)
    var backgroundHours: [Int] = Array(repeating: 0, count: 24)
    /// Files per target id.
    var targets: [String: Int] = [:]

    var id: String { day }
    var date: Date { BackupStats.date(of: day) ?? .distantPast }
    var foregroundPhotos: Int { photos - backgroundPhotos }
    var isEmpty: Bool { photos == 0 && files == 0 && duplicates == 0 && failed == 0 }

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
        // (older versions counted only files)
        photos = try container.decodeIfPresent(Int.self, forKey: .photos) ?? files
        backgroundPhotos = try container.decodeIfPresent(Int.self, forKey: .backgroundPhotos) ?? backgroundFiles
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
        case day, photos, files, bytes, backgroundPhotos, backgroundFiles, backgroundBytes, duplicates, failed, hours, backgroundHours, targets
    }

    /// The same day kept twice (under its names in two calendars) as one.
    fileprivate func adding(_ other: BackupDay) -> BackupDay {
        var sum = self
        sum.photos += other.photos
        sum.files += other.files
        sum.bytes += other.bytes
        sum.backgroundPhotos += other.backgroundPhotos
        sum.backgroundFiles += other.backgroundFiles
        sum.backgroundBytes += other.backgroundBytes
        sum.duplicates += other.duplicates
        sum.failed += other.failed
        sum.hours = zip(hours, other.hours).map(+)
        sum.backgroundHours = zip(backgroundHours, other.backgroundHours).map(+)
        sum.targets.merge(other.targets, uniquingKeysWith: +)
        return sum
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
    private let file: BundledFile

    init(file: URL? = AppGroup.container.appendingPathComponent("Backup").appendingPathComponent("stats.json")) {
        self.file = BundledFile(file)
        let stored = self.file.read().flatMap { try? JSONDecoder().decode([BackupDay].self, from: $0) } ?? []
        days = Dictionary(stored.map(Self.renamed).map { ($0.day, $0) }, uniquingKeysWith: { $0.adding($1) })

        #if DEBUG
        // the screenshots: a month of backups as the bars would show them
        if ProcessInfo.processInfo.environment["MATPHOTO_DEMO_STATS"] == "1" {
            days = Dictionary(uniqueKeysWithValues: Self.demo(now: Date()).map { ($0.day, $0) })
        }
        #endif
    }

    /// Counts what a run did on one target (the difference of its result before and after a change). `photos`: those complete there with it.
    func add(uploaded: Int, bytes: Int64, photos: Int = 0, duplicates: Int, failed: Int, background: Bool, target: String, at moment: Date = Date()) {
        guard uploaded != 0 || photos != 0 || duplicates != 0 || failed != 0 else { return }
        lock.withLock {
            let key = Self.key(of: moment)
            var day = days[key] ?? BackupDay(day: key)
            let hour = Calendar.folders.component(.hour, from: moment)
            day.photos += photos
            day.files += uploaded
            day.bytes += bytes
            day.duplicates += duplicates
            day.failed += failed
            day.hours[hour] += photos
            if background {
                day.backgroundPhotos += photos
                day.backgroundFiles += uploaded
                day.backgroundBytes += bytes
                day.backgroundHours[hour] += photos
            }

            if uploaded > 0 {
                day.targets[target, default: 0] += uploaded
                recent.append((moment, bytes))
            }

            days[key] = day
            prune(now: moment)
        }

        file.changed(content)
    }

    /// Writes what is not in the file yet: a run ended, iOS is about to suspend the app.
    func flush() {
        file.flush()
    }

    /// The last `count` days up to today, the empty ones too (oldest first: the bars from left to right).
    func last(_ count: Int, now: Date = Date()) -> [BackupDay] {
        lock.withLock {
            let calendar = Calendar.folders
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
        }

        file.changed(content)
        file.flush()
    }

    private func prune(now: Date) {
        recent.removeAll { now.timeIntervalSince($0.at) > Self.speedWindow }
        if days.count > Self.keepDays {
            for key in days.keys.sorted().prefix(days.count - Self.keepDays) {
                days.removeValue(forKey: key)
            }
        }
    }

    private func content() -> Data? {
        lock.withLock { try? JSONEncoder().encode(Array(days.values)) }
    }

    static func key(of date: Date) -> String {
        let parts = Calendar.folders.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    static func date(of key: String) -> Date? {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return Calendar.folders.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    /// Older versions named a day in the calendar of the iPhone: the 10th of December 2026 is `2569-12-10` in the Buddhist one, `0008-12-10` in the Japanese
    /// one. Such a day gets the name of now; one that makes sense in none of the calendars stays as it is.
    private static func renamed(_ day: BackupDay) -> BackupDay {
        let parts = day.day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, !(2020..<2200).contains(parts[0]) else { return day }
        let now = Date()
        for identifier in [Calendar.Identifier.buddhist, .japanese, .republicOfChina, .persian, .islamicUmmAlQura, .islamicCivil, .islamic, .hebrew, .indian] {
            var calendar = Calendar(identifier: identifier)
            calendar.timeZone = .current
            let era = calendar.component(.era, from: now)
            guard let date = calendar.date(from: DateComponents(era: era, year: parts[0], month: parts[1], day: parts[2])),
                  abs(date.timeIntervalSince(now)) < 2 * 366 * 24 * 3600 else { continue }
            var copy = day
            copy.day = key(of: date)
            return copy
        }

        return day
    }

    #if DEBUG
    /// A month of plausible backups: in the evening with the app open, at night in the background, a big day after a holiday.
    static func demo(now: Date) -> [BackupDay] {
        let calendar = Calendar.folders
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
            day.photos = day.files
            day.backgroundPhotos = day.backgroundFiles
            day.bytes = Int64(day.files) * Int64.random(in: 2_800_000...4_200_000, using: &generator)
            day.backgroundBytes = min(Int64(background) * 3_400_000, day.bytes)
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
    /// One target, counted: the photos left, done and given up on there, and the files and bytes uploaded there so far (the weight of a photo).
    struct Target: Sendable {
        var pending: Int
        var done: Int
        var givenUp = 0
        /// Of those left, the ones that wait for a turn of their own, not for the network or the end of a pause.
        var resting = 0
        /// The photos that ever went there, also those deleted from the iPhone since. `files`, `duplicates` and `bytes` are of all of them.
        var everDone: Int
        var files: Int
        var duplicates: Int
        var bytes: Int64
    }

    /// Photos left (the target with the most), photos done.
    var pending: Int
    var done: Int
    /// Photos given up on there: not backed up, and not on their way either.
    var givenUp = 0
    /// Files on their way over all targets. With no photo left they may be the last copies of photos deleted from the iPhone since.
    var sending = 0
    /// Of them the ones going now: not those iOS sends only later.
    var moving = 0
    /// Bytes left (an estimate) and bytes per second (nil: no speed known yet).
    var bytesLeft: Int64
    var speed: Double?
    /// The speed is the one measured now (not the typical one of earlier runs).
    var live: Bool
    /// Another target was not counted yet, or has stopped: the numbers say nothing about it.
    var unchecked = false
    var stopped = false
    /// The app sees only the photos the person selected.
    var limited = false
    /// Older photos are missing on a target, and the person went on without them (`BackupLedger.isPartial`).
    var partial = false
    /// Something is left, but nothing is on its way and no photo has its turn: the backup does not go on by itself in a moment.
    var isResting = false

    var total: Int { pending + done + givenUp }
    /// Every photo the app may see, and has to back up, is at every target.
    var isAllThere: Bool { pending == 0 && sending == 0 && givenUp == 0 && total > 0 && !unchecked && !stopped }
    /// Every photo is at every target. Nothing less may be called "everything is backed up" – and no photo at all is no backup.
    var isDone: Bool { isAllThere && !limited && !partial }
    /// There is no photo in the choice of any target.
    var isEmpty: Bool { total == 0 && sending == 0 }
    /// The share done. What is still on its way keeps it below the whole.
    var fraction: Double {
        let all = pending > 0 ? total : total + sending
        return all == 0 ? 0 : Double(done) / Double(all)
    }
    var seconds: TimeInterval? {
        guard pending > 0, let speed, speed > 0 else { return nil }
        return Double(bytesLeft) / speed
    }

    /// - Parameters:
    ///   - targets: the targets that were counted and go on
    ///   - live: the speed of the last minutes; `runs`: the history, for the typical speed when nothing is uploading now
    ///   - sending: the files on their way there; `moving`: of them the ones going now (nil: all)
    ///   - unchecked, stopped: there are other targets, not counted yet or stopped
    ///   - limited: the app sees only the photos the person selected
    ///   - partial: older photos are missing on one of the targets
    static func make(targets: [Target], live: Double?, runs: [BackupRun], sending: Int = 0, moving: Int? = nil, unchecked: Bool = false,
                     stopped: Bool = false, limited: Bool = false, partial: Bool = false) -> BackupEstimate {
        let moving = moving ?? sending
        // (as much left on two of them: the one with more photos says more)
        guard let worst = targets.max(by: { ($0.pending, $0.givenUp, $0.done) < ($1.pending, $1.givenUp, $1.done) }) else {
            return BackupEstimate(pending: 0, done: 0, sending: sending, moving: moving, bytesLeft: 0, speed: nil, live: false, unchecked: unchecked,
                                  stopped: stopped, limited: limited, partial: partial)
        }

        // a photo of this iPhone weighs what the files uploaded so far weighed per photo; 3 MB before anything was uploaded
        let files = targets.reduce(0) { $0 + $1.files }
        let bytes = targets.reduce(Int64(0)) { $0 + $1.bytes }
        let filesPerPhoto = worst.everDone > 0 ? max(1, Double(worst.files + worst.duplicates) / Double(worst.everDone)) : 1.1
        let perFile = files > 0 ? Double(bytes) / Double(files) : 3_000_000
        let bytesLeft = Int64(Double(worst.pending) * filesPerPhoto * perFile)
        let isResting = moving == 0 && (worst.pending > 0 || sending > 0) && targets.allSatisfy { $0.pending <= $0.resting }
        return BackupEstimate(pending: worst.pending, done: worst.done, givenUp: worst.givenUp, sending: sending, moving: moving, bytesLeft: bytesLeft,
                              speed: live ?? typicalSpeed(runs), live: live != nil, unchecked: unchecked, stopped: stopped, limited: limited,
                              partial: partial, isResting: isResting)
    }

    /// The count an estimate takes for a target: that of now, else the last one, until the next look at the photos is done (`unchecked`: it does not say that
    /// everything is there). Nil: it was never counted.
    static func basis(known: BackupCount?, last: BackupCount?) -> (count: BackupCount, unchecked: Bool)? {
        known.map { ($0, false) } ?? last.map { ($0, true) }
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
