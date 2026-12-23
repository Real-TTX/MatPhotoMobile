import Foundation

/// One of the crash reports (Settings › Crash reports): what iOS reported through MetricKit – a crash, a hang, too much CPU time or disk writes, a slow
/// launch (each with its call stacks), the ends of the app by the system counted over a day – or what the app noticed itself at a start (`ExitTracker`:
/// the run before ended without a clean mark).
struct CrashReport: Codable, Identifiable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable {
        case crash, hang, cpu, diskWrites, launch, exits
        /// The app noticed it itself. Not called a crash: the person may as well have swiped it away in the half minute after leaving, or the battery was empty.
        case ended
    }

    let id: String
    let kind: Kind
    /// When it happened: MetricKit the start of its period, the tracker the last moment the run before was seen.
    let date: Date
    /// MetricKit: the end of the period (the exits cover a day).
    var until: Date?
    /// When the app got it (the reports are kept `CrashReports.keepDays` from it).
    var received: Date
    /// MetricKit: the diagnostic as iOS gave it (`jsonRepresentation()`, with the call stacks), or the exits of the day.
    var json: String?
    var exits: ExitCounts?
    /// The tracker: the last state of the run that ended.
    var state: ExitTracker.State?
}

/// The ends of the app MetricKit counted over a day, per reason (`MXAppExitMetric`): in the foreground and in the background.
struct ExitCounts: Codable, Hashable, Sendable {
    /// Per reason as MetricKit names it (the part of `cumulative…ExitCount`: "Normal", "MemoryResourceLimit", "AppWatchdog" …).
    var foreground: [String: Int] = [:]
    var background: [String: Int] = [:]

    enum Group: String, CaseIterable, Sendable {
        case memory, watchdog, backgroundTime, cpu, badAccess, illegalInstruction, abnormal, lockedFile, memoryPressure, normal, other
    }

    static func group(_ reason: String) -> Group {
        switch reason {
        case "Normal", "NormalApp": .normal
        case "MemoryResourceLimit": .memory
        case "MemoryPressure": .memoryPressure
        case "AppWatchdog": .watchdog
        case "BackgroundTaskAssertionTimeout", "BackgroundURLSessionCompletionTimeout", "BackgroundFetchCompletionTimeout": .backgroundTime
        case "CPUResourceLimit": .cpu
        case "BadAccess": .badAccess
        case "IllegalInstruction": .illegalInstruction
        case "SuspendedWithLockedFile": .lockedFile
        case "Abnormal": .abnormal
        default: .other
        }
    }

    /// An end that tells something: not a normal one, and not the memory pressure in the background (iOS reclaims a suspended app – that is how iOS works).
    static func noteworthy(_ reason: String, foreground: Bool) -> Bool {
        let group = group(reason)
        return group != .normal && !(group == .memoryPressure && !foreground)
    }

    struct Row: Hashable, Sendable {
        let foreground: Bool
        let reason: String
        let count: Int
        var group: Group { ExitCounts.group(reason) }
        var noteworthy: Bool { ExitCounts.noteworthy(reason, foreground: foreground) }
    }

    /// Every reason counted, the foreground first, the noteworthy and the most frequent first.
    var rows: [Row] {
        let all = foreground.map { Row(foreground: true, reason: $0.key, count: $0.value) } + background.map { Row(foreground: false, reason: $0.key, count: $0.value) }
        return all.filter { $0.count > 0 }.sorted {
            ($0.foreground ? 0 : 1, $0.noteworthy ? 0 : 1, -$0.count, $0.reason) < ($1.foreground ? 0 : 1, $1.noteworthy ? 0 : 1, -$1.count, $1.reason)
        }
    }

    /// The reason that ended the app most often (nil: none worth a report).
    var main: Group? {
        var counts: [Group: Int] = [:]
        for row in rows where row.noteworthy {
            counts[row.group, default: 0] += row.count
        }

        return counts.max { ($0.value, Group.allCases.firstIndex(of: $1.key) ?? 0) < ($1.value, Group.allCases.firstIndex(of: $0.key) ?? 0) }?.key
    }
}
