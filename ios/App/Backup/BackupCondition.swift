import Foundation

/// What a target still misses, counted over every photo it is meant to get. A target nobody has counted yet has no such numbers (nil): zeros would read as
/// "everything is backed up".
struct BackupCount: Equatable, Sendable {
    /// Photos of the iPhone that are there.
    var done = 0
    /// Photos whose turn is now.
    var open = 0
    /// Photos that would not go a moment ago: their turn comes again by itself.
    var resting = 0
    /// Why the first of those waits, when there is something to say.
    var restReason: String?
    /// Photos given up on for now, with the reason.
    var givenUp: [String: String] = [:]

    /// Not there yet and still to come.
    var left: Int { open + resting }
    /// Every photo of the choice.
    var total: Int { done + left + givenUp.count }
    /// Every photo is at the target. Nothing less may be called backed up.
    var isComplete: Bool { left == 0 && givenUp.isEmpty }
    /// Why the photos left wait. While others have their turn the backup goes on, and one photo that rests is no news about the whole target.
    var waitReason: String? { open == 0 ? restReason : nil }

    /// One of the open photos arrived (the next count through the whole library says the same).
    mutating func finishOne() {
        guard open > 0 else { return }
        open -= 1
        done += 1
    }
}

/// Why a target that goes on is not further, for the person. The one place that decides it.
struct BackupReason: Equatable, Sendable {
    let text: String
    /// Trying it again now may help. (For Wi-Fi it only waits.)
    var canRetry = true

    /// - Parameters:
    ///   - count: what the target misses, nil while nobody knows
    ///   - failure: what went wrong with everything there (`BackupNotice`)
    ///   - heldReason: why the last copies of photos gone from the iPhone did not arrive, while some wait for their next try
    static func of(_ count: BackupCount?, failure: String?, waitsForWiFi: Bool, heldReason: String? = nil) -> BackupReason? {
        // where nothing is left nothing waits but those, whatever went wrong a moment ago
        if count?.left == 0 {
            return heldReason.map { BackupReason(text: $0) }
        }

        if let failure {
            return BackupReason(text: failure)
        }

        guard let count else { return nil }
        if waitsForWiFi {
            return BackupReason(text: String(localized: "Waiting for Wi-Fi."), canRetry: false)
        }

        return count.waitReason.map { BackupReason(text: $0) }
    }
}

/// How the backup to one target stands. The one place that decides it; every view says what it finds here.
enum TargetCondition: Equatable {
    /// Switched off.
    case off
    /// It waits for the person (sign-in, rights, the NAS is full), with the reason.
    case stopped(String)
    /// The photos were not counted yet, with the reason when something went wrong before that.
    case unknown(String?)
    /// A file is on its way to the NAS: its name and how far it is.
    case working(left: Int, file: String, progress: Double)
    /// Photos are left, with the reason they wait when there is one.
    case waiting(left: Int, reason: String?)
    /// Nothing is left to read, but files are still on their way. Their photos may be gone from the iPhone, and these the last copies. With the reason when some
    /// of them wait.
    case sending(Int, reason: String? = nil)
    /// Nothing is left to do now, but photos were given up on.
    case incomplete(Int)
    /// There is not one photo in the choice (an empty album): nothing is missing, and nothing is backed up either.
    case empty
    /// What is new is there. Older photos are not, and the person went on without them (`BackupLedger.isPartial`).
    case partial
    /// Every photo the person lets the app see is there. About the others it knows nothing.
    case limited
    /// Every photo is there.
    case done(Date?)

    init(enabled: Bool, status: TargetStatus) {
        if !enabled {
            self = .off
        } else if let blocked = status.blocked {
            self = .stopped(blocked)
        } else if !status.counted {
            self = .unknown(status.lastError)
        } else if status.pending > 0 {
            if let file = status.current {
                self = .working(left: status.pending, file: file, progress: status.progress ?? 0)
            } else {
                self = .waiting(left: status.pending, reason: status.lastError)
            }
        } else if status.handed > 0 {
            self = .sending(status.handed, reason: status.lastError)
        } else if !status.skipped.isEmpty {
            self = .incomplete(status.skipped.count)
        } else if status.total == 0 {
            self = .empty
        } else if status.partial {
            self = .partial
        } else if status.limited {
            self = .limited
        } else {
            self = .done(status.lastSuccess)
        }
    }
}
