import Foundation

/// Nothing goes to a target for a while: what failed concerns every photo, not one. Whatever starts work asks it (`BackupService.mayGo`), so it holds whoever
/// calls.
struct BackupPause: Equatable {
    /// What has to get better. A file that arrived proves that sending works again; about reading it says nothing.
    enum Cause: Hashable, Sendable {
        /// Several photos in a row could not be read on this iPhone.
        case reading
        /// The network, the server or the NAS did not take what was sent.
        case sending
    }

    /// Pause after pause without one file that arrived: after so long they hold no background task open any more (the NAS is switched off for the night).
    static let patience: TimeInterval = 20 * 60
    /// What has to be left of the time iOS gave when a pause ends in it.
    static let margin: TimeInterval = 10

    private var ends: [Cause: Date] = [:]
    /// When the first pause since the last file that arrived began, and when that file did.
    private var since: Date?
    private var arrived: Date?

    /// A longer one that holds already stays.
    mutating func begin(_ cause: Cause, for seconds: TimeInterval, now: Date = Date()) {
        ends[cause] = max(ends[cause] ?? .distantPast, now.addingTimeInterval(seconds))
        since = since ?? now
    }

    /// A file arrived.
    mutating func worked(now: Date = Date()) {
        ends[.sending] = nil
        since = nil
        arrived = now
    }

    /// The person opened the app, the network is back, iOS gives new time: everything is tried at once.
    mutating func lift() {
        self = BackupPause()
    }

    /// Its time is over. (Said by who waited for it: the clock of the iPhone may have been set back meanwhile.)
    mutating func finish() {
        ends = [:]
    }

    /// When it is over; nil: none holds.
    func end(now: Date = Date()) -> Date? {
        ends.values.filter { $0 > now }.max()
    }

    func holds(now: Date = Date()) -> Bool {
        end(now: now) != nil
    }

    func holds(_ cause: Cause, now: Date = Date()) -> Bool {
        ends[cause].map { $0 > now } ?? false
    }

    /// Whether something may be read and sent for a target now.
    static func mayFill(blocked: Bool, pause: BackupPause, now: Date = Date()) -> Bool {
        !blocked && !pause.holds(now: now)
    }

    /// Whether to wait in a time that is over at `windowEnd` (nil: nobody knows when) – for its end, or after that for the first photo that rests only because
    /// nobody took it (`next`, `BackupRests.nextPassing`). `waiting`: photos are left.
    func isWork(waiting: Bool, next: Date? = nil, windowEnd: Date?, now: Date = Date()) -> Bool {
        guard waiting, let end = end(now: now) ?? next, now.timeIntervalSince(since ?? arrived ?? now) < Self.patience else { return false }
        return windowEnd.map { end.addingTimeInterval(Self.margin) <= $0 } ?? true
    }

    /// Whether a target has something to do right now that a run is kept open for. Photos that have their turn are only that while no pause holds and the network
    /// is one they may use: how long the end of a pause is waited for says `isWork`.
    func isBusy(open: Int, going: Int, waitsForWiFi: Bool, now: Date = Date()) -> Bool {
        going > 0 || (open > 0 && !waitsForWiFi && !holds(now: now))
    }
}

/// What is said of a target while something keeps every photo from going there: what went wrong last. It stays until that is known to be over, also while the
/// target tries again – a try takes half a minute, and a message that goes and comes with each of them looks like an error that is gone.
struct BackupNotice: Equatable {
    enum Event {
        /// The pause is over, the app was opened, the network is back. Whether it works now nobody knows yet.
        case triesAgain
        /// The person asks for another try, or changed something: they see what comes of it.
        case askedFor
        /// The server or the NAS answered.
        case reached
        /// It took a file.
        case arrived
        /// A photo could be read.
        case read
        /// No photo is left to go.
        case nothingLeft
    }

    /// What a file means that is there. One the server or the NAS had already wrote nothing: where it was full, that proves no room.
    static func arrival(isDuplicate: Bool, wasFull: Bool) -> Event {
        isDuplicate && wasFull ? .reached : .arrived
    }

    private var said: [BackupPause.Cause: String] = [:]
    /// The reason of a stop that is being tried once more (`BackupStop.passes`): a NAS that was full answers all the same, only a file it takes proves that there
    /// is room again.
    private(set) var stop: String?

    var text: String? { said[.reading] ?? said[.sending] ?? stop }

    mutating func failed(_ text: String, _ cause: BackupPause.Cause) {
        said[cause] = text
        if cause == .sending {
            stop = nil
        }
    }

    mutating func triesAgain(after stop: BackupStop) {
        self.stop = stop.reason
    }

    /// `pause`: the one that holds then. What began it is still so, whatever else went well meanwhile – a photo whose reading began before three others
    /// failed –, and without its reason nobody would know why nothing goes.
    mutating func after(_ event: Event, in pause: BackupPause = BackupPause(), now: Date = Date()) {
        switch event {
        case .triesAgain: break
        case .askedFor, .nothingLeft: self = BackupNotice()
        case .reached where !pause.holds(.sending, now: now): said[.sending] = nil
        case .arrived:
            stop = nil
            if !pause.holds(.sending, now: now) { said[.sending] = nil }
        case .read where !pause.holds(.reading, now: now): said[.reading] = nil
        case .reached, .read: break
        }
    }
}

/// The way to the originals that lie only in iCloud. Several that did not come one after the other close it for a while: then only what lies on the iPhone
/// goes.
struct CloudGate {
    static let closedFor: TimeInterval = 5 * 60

    private var doubts = BackupDoubts()
    private var closedUntil: Date?
    /// When it closed for the first time since an original came.
    private var since: Date?

    /// An original did not come.
    mutating func failed(_ asset: String, now: Date = Date()) {
        guard doubts.add(asset, reason: nil) else { return }
        closedUntil = now.addingTimeInterval(Self.closedFor)
        since = since ?? now
    }

    /// An original came from iCloud: those that did not come before it were single ones. (A photo read from the iPhone itself says nothing about iCloud.)
    mutating func loaded() {
        doubts.clear()
        since = nil
    }

    mutating func open() {
        self = CloudGate()
    }

    /// When it opens again; nil: it is open.
    func opens(now: Date = Date()) -> Date? {
        closedUntil.flatMap { $0 > now ? $0 : nil }
    }

    func isClosed(now: Date = Date()) -> Bool {
        opens(now: now) != nil
    }

    /// Whether to wait for it in a time that is over at `windowEnd` (nil: nobody knows when). `resting`: photos wait for it.
    func isWork(resting: Bool, windowEnd: Date?, now: Date = Date()) -> Bool {
        guard resting, let opens = opens(now: now), now.timeIntervalSince(since ?? now) < BackupPause.patience else { return false }
        return windowEnd.map { opens.addingTimeInterval(BackupPause.margin) <= $0 } ?? true
    }
}
