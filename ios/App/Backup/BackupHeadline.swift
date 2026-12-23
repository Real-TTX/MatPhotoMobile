import Foundation

/// What the page of the backup says first, of all targets together: everything is there, how many photos are left, or the one thing the person has to do.
enum BackupHeadline: Equatable {
    /// A target that waits for the person, with the reason.
    case stopped(target: String, reason: String)
    /// Photos are left (the most of any target), with the reason when they wait for something.
    case open(Int, reason: String?)
    /// Nothing is left to read, files are on their way.
    case sending(Int)
    /// Photos that were given up on, and the target with most of them.
    case missing(Int, target: String)
    /// Older photos are missing at this target.
    case partial(target: String)
    /// The app sees only the photos selected, and those are there.
    case limited
    case empty
    /// Not known yet, with the reason when something went wrong.
    case checking(String?)
    /// Every photo is at every target; since when.
    case done(Date?)

    /// Nil: no target is switched on. The targets in the order of the settings: the first one that stopped is the one said.
    static func of(_ targets: [(id: String, condition: TargetCondition)]) -> BackupHeadline? {
        let on = targets.filter { $0.condition != .off }
        guard !on.isEmpty else { return nil }

        for target in on {
            if case .stopped(let reason) = target.condition { return .stopped(target: target.id, reason: reason) }
        }

        // (a target that works says more about the photos left than one that waits)
        var open: (left: Int, reason: String?, works: Bool)?
        for target in on {
            switch target.condition {
            case .working(let left, _, _): open = (max(open?.left ?? 0, left), nil, true)
            case .waiting(let left, let reason): open = (max(open?.left ?? 0, left), open?.works == true ? nil : open?.reason ?? reason, open?.works ?? false)
            default: break
            }
        }
        if let open { return .open(open.left, reason: open.reason) }

        for target in on {
            if case .unknown(let reason) = target.condition { return .checking(reason) }
        }

        var sending = 0
        var missing: (count: Int, target: String)?
        var partial: String?
        var done: [Date?] = []
        var limited = false
        for target in on {
            switch target.condition {
            case .sending(let files, _): sending = max(sending, files)
            case .incomplete(let count): if count > missing?.count ?? 0 { missing = (count, target.id) }
            case .partial: partial = partial ?? target.id
            case .limited: limited = true
            case .done(let date): done.append(date)
            default: break
            }
        }

        if sending > 0 { return .sending(sending) }
        if let missing { return .missing(missing.count, target: missing.target) }
        if let partial { return .partial(target: partial) }
        if limited { return .limited }
        // (the time of the one that is further behind)
        return done.isEmpty ? .empty : .done(done.contains(nil) ? nil : done.compactMap { $0 }.min())
    }
}
