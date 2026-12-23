import Foundation

/// Who gives the backup time now, and the rules that keep it ONE backup whatever starts it (10.12.2026, user: "habe ich irgendwie 2 tasks … und wenn ich
/// wieder öffne und wieder auf background klicke ist es doppelt im hintergrund usw"):
/// - at most one continued task of iOS ("Back up in the background"): a tap while one is asked for or runs starts none; a second one iOS starts anyway
///   is finished at once;
/// - a background task (refresh, processing) or the half minute after leaving while the app is open or a continued task runs is finished at once – the
///   backup runs already; several background tasks share one time window, which closes (the uploads of the app handed to iOS) with the last of them;
/// - the run shown is the strongest: a continued run stays when the app comes to the front (it is adopted, not ended) and is never replaced by the run of
///   the app, a wake of the upload session or a background task;
/// - the Live Activity of the app shows only while no continued task runs (iOS shows the progress of that one itself);
/// - iOS ended the last of the time it gave: nothing new begins (`stopping`) until it gives time again – also with a wake of the upload session.
struct BackupWindows: Equatable {
    /// The app is in front.
    var foreground = false
    /// The continued task running (its identifier).
    private(set) var continued: String?
    /// When a continued task was asked for that has not started yet (a refused or dropped request is forgotten after `requestTimeout`).
    private(set) var continuedRequested: Date?
    /// The background tasks running and until when each may work (`leaving` = the half minute after the app was left).
    private(set) var tasks: [String: Date] = [:]
    /// iOS ended the time before the backup was done, and has given none since.
    private(set) var stopping = false

    static let leaving = "leaving"
    static let requestTimeout: TimeInterval = 60

    enum BackUpNow: Equatable {
        /// Ask iOS for a continued task now.
        case submit
        /// One is asked for already and not started yet: nothing new.
        case waiting
        /// One runs: the backup goes on in it (stops are forgotten, nothing new is started).
        case running
    }

    /// "Back up in the background" was tapped.
    mutating func backUpNow(now: Date = Date()) -> BackUpNow {
        if continued != nil {
            return .running
        }

        if let asked = continuedRequested, now.timeIntervalSince(asked) < Self.requestTimeout {
            return .waiting
        }

        continuedRequested = now
        return .submit
    }

    /// iOS did not take the request: a later tap may ask again.
    mutating func continuedRefused() {
        continuedRequested = nil
    }

    /// iOS started a continued task: false = another one runs, finish this one at once.
    mutating func continuedStarted(_ id: String) -> Bool {
        continuedRequested = nil
        guard continued == nil || continued == id else {
            return false
        }

        continued = id
        stopping = false
        return true
    }

    /// The continued task ended (done, or `expired`: iOS ended it). True when no other time is left: the uploads of the app go to iOS.
    mutating func continuedEnded(_ id: String, expired: Bool = false, now: Date = Date()) -> Bool {
        guard continued == id else { return false }
        continued = nil
        let last = !foreground && deadline(now: now) == nil
        stopping = last && expired
        return last
    }

    /// A background task started (or the app was left: `leaving`). False = the backup runs already (the app is open, a continued task runs): finish the
    /// task at once. Several background tasks share one window, until the latest end.
    mutating func taskStarted(_ id: String, until end: Date) -> Bool {
        guard !foreground, continued == nil else {
            return false
        }

        tasks[id] = max(end, tasks[id] ?? end)
        stopping = false
        return true
    }

    /// A background task ended (settled, or `expired`: iOS ended it). True when it was the last time the app had: the uploads of the app go to iOS, the NAS
    /// stops.
    mutating func taskEnded(_ id: String, expired: Bool = false, now: Date = Date()) -> Bool {
        guard tasks.removeValue(forKey: id) != nil else { return false }
        let last = tasks.isEmpty && continued == nil && !foreground
        stopping = last && expired
        return last
    }

    /// iOS woke the app for its uploads: that gives time too. (With a window open the backup works anyway, and nothing changes.)
    mutating func sessionWoke() {
        stopping = false
    }

    /// The app came to the front: the windows of background tasks close (their work goes on in the run of the app; their tasks are finished).
    mutating func becameActive() -> [String] {
        foreground = true
        stopping = false
        let open = Array(tasks.keys).sorted()
        tasks = [:]
        return open
    }

    /// The app was left: a window of half a minute, unless a continued task (or a background task) gives time already. True = it opened.
    mutating func enteredBackground(now: Date = Date(), seconds: TimeInterval = 25) -> Bool {
        foreground = false
        guard continued == nil, tasks.isEmpty else {
            return false
        }

        tasks[Self.leaving] = now.addingTimeInterval(seconds)
        return true
    }

    /// Until when the background tasks give time (nil: none, or a continued task / the app in front, which have no end).
    func deadline(now: Date = Date()) -> Date? {
        guard !foreground, continued == nil else { return nil }
        return tasks.values.max()
    }

    /// Whether there is time to work now.
    func mayWork(now: Date = Date()) -> Bool {
        !stopping && (foreground || continued != nil || (deadline(now: now).map { $0.timeIntervalSince(now) > 5 } ?? false))
    }

    /// The app sends the uploads itself: time in the background (not in front: there the session of the system takes them, not discretionary).
    func sendsDirectly(now: Date = Date()) -> Bool {
        !foreground && mayWork(now: now)
    }

    /// Whether the backup onto a NAS starts once more when it ended: something changed after its last look, or iOS had ended its time (`cancelled`: it still
    /// finished the file under way) and has given new time meanwhile, in which nothing else would start it.
    static func restarts(cancelled: Bool, recount: Bool, mayWork: Bool) -> Bool {
        recount || (cancelled && mayWork)
    }

    /// The Live Activity of the app: not while iOS shows the progress of a continued task.
    var showsLiveActivity: Bool {
        continued == nil
    }

    /// Whether a new run of `trigger` begins (true) or the open run goes on with it (false). One run at a time: a continued run is replaced by nothing
    /// (the app in front, a wake of the session, a background task join it); a wake of the session joins whatever runs; the same trigger joins.
    static func begins(_ trigger: BackupTrigger, open: BackupTrigger?) -> Bool {
        guard let open else { return true }
        if open == trigger || open == .continued || trigger == .session {
            return false
        }

        return true
    }
}
