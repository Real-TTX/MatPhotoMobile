import ActivityKit
import Foundation
import UIKit

/// The backup in the Dynamic Island and on the lock screen (`BackupActivityAttributes`, `Widgets/BackupActivityWidget.swift`).
///
/// iOS lets an app START a Live Activity only while it is open: it starts once a file is on its way with photos left (the app open, "Back up now", Turbo) –
/// reading a photo, or asking for a NAS, is no backup under way yet. Then every state the backup publishes updates it – also when iOS wakes MatPhoto in the
/// background for its uploads (each finished upload of the session wakes it a moment) –, at most every few seconds unless the phase changes; the time left
/// counts down by itself in the island. It ends when everything is backed up or only photos are left that would not go (it stays on the lock screen a quarter
/// of an hour), when photos were given up on or a target stopped (an hour, with the number or the reason), and at once when no target is switched on any
/// more. `action` decides that. Without an update for a quarter of an hour it shows that it waits (`ContentState.shown`). Switched off in the backup's
/// settings (`BackupTargets.liveActivity`, on by default).
@MainActor
final class BackupLiveActivity {
    static let shared = BackupLiveActivity()

    typealias State = BackupActivityAttributes.ContentState

    /// The fewest seconds between two updates of the same phase (ActivityKit throttles an app that updates more often).
    static let minimumInterval: TimeInterval = 5
    /// How long its last word stays on the lock screen: when nothing more is to be done, and when the person has to know something.
    static let staysDone: TimeInterval = 15 * 60
    static let staysStopped: TimeInterval = 60 * 60

    private var sent: (state: State, at: Date)?
    #if DEBUG
    private var demoCleaned = false
    #endif

    /// What the activity shows for the state of the backup (pure: the tests call it).
    static func state(estimate: BackupEstimate, working: Bool, blocked: String?, now: Date = Date()) -> State {
        // photos that would not go wait for hours: nothing "goes on in the background" for them
        let resting = estimate.isResting ? estimate.pending : 0
        let missing = estimate.givenUp + resting
        let phase: State.Phase = blocked != nil ? .stopped
            : estimate.pending > resting || estimate.sending > 0 ? (working ? .uploading : .waiting)
            : missing > 0 ? .incomplete : estimate.partial ? .partial : estimate.limited ? .limited : .done
        let endsAt = phase == .uploading && estimate.live ? estimate.seconds.map { now.addingTimeInterval($0) } : nil
        return State(phase: phase, done: estimate.done, total: estimate.total, givenUp: missing > 0 ? missing : nil,
                     sending: estimate.pending == 0 && estimate.sending > 0 ? estimate.sending : nil,
                     bytesLeft: estimate.bytesLeft, speed: phase == .uploading ? estimate.speed : nil, endsAt: endsAt, message: blocked)
    }

    enum Action: Equatable {
        /// There is nothing new to say.
        case keep
        case start(State)
        case update(State)
        /// Its last word, which stays on the lock screen for so long.
        case end(State, after: TimeInterval)
        /// Nothing is backed up any more: it goes at once.
        case endAll
    }

    /// What becomes of the activity with a state of the backup (pure: the tests call it).
    /// - Parameters:
    ///   - estimate: over the targets that go on, nil when there is none
    ///   - targets: how many are switched on
    ///   - arrived: the files that arrived in the run going on now
    ///   - isRunning: there is an activity; `last`: what it shows now
    static func action(estimate: BackupEstimate?, working: Bool, blocked: String?, targets: Int, arrived: Int = 0, isRunning: Bool, last: State?,
                       now: Date = Date()) -> Action {
        guard targets > 0 else { return .endAll }
        guard let estimate else {
            // every target stopped: without numbers of now, those shown last say how far it came
            guard isRunning, let blocked, var last else { return .keep }
            last.phase = .stopped
            last.message = blocked
            last.speed = nil
            last.endsAt = nil
            return .end(last, after: staysStopped)
        }

        // (nothing is left on the targets looked at, but another was not looked at yet: nothing to say)
        guard estimate.pending > 0 || !estimate.unchecked else { return .keep }
        // (not one photo in the choice: nothing is backed up, and nothing was)
        guard !estimate.isEmpty || blocked != nil else { return .endAll }
        let state = state(estimate: estimate, working: working, blocked: blocked, now: now)
        guard isRunning else {
            let isUnderWay = state.phase == .uploading && state.pending > 0 && (estimate.moving > 0 || arrived > 0)
            return isUnderWay ? .start(state) : .keep
        }

        switch state.phase {
        case .done, .partial, .limited: return .end(state, after: staysDone)
        case .stopped: return .end(state, after: staysStopped)
        case .incomplete: return .end(state, after: estimate.isResting ? staysDone : staysStopped)
        // (what iOS sends only later goes on without it)
        case .uploading, .waiting: return estimate.isResting ? .end(state, after: staysDone) : .update(state)
        }
    }

    /// Called with every state the backup publishes.
    func refresh(_ status: BackupStatus, now: Date = Date()) {
        // a continued task runs: iOS shows its progress itself – one display of the backup, not two
        guard BackupTargets.liveActivity, !status.continuedRunning, ActivityAuthorizationInfo().areActivitiesEnabled else {
            endAll()
            return
        }

        #if DEBUG
        // the screenshots (MATPHOTO_DEMO_STATS=1): an activity of an earlier run goes first – its name cannot change
        if ProcessInfo.processInfo.environment["MATPHOTO_DEMO_STATS"] == "1" && !demoCleaned {
            demoCleaned = true
            endAll()
            return
        }
        #endif

        // (one that ended stays on the lock screen for a while, with its last word)
        let running = Activity<BackupActivityAttributes>.activities.filter { $0.activityState != .ended && $0.activityState != .dismissed }
        // one activity of the backup; an earlier start of the app may have left more
        for extra in running.dropFirst() {
            Task { await extra.end(nil, dismissalPolicy: .immediate) }
        }

        let activity = running.first
        switch Self.action(estimate: status.estimate, working: status.isWorking, blocked: status.targets.values.compactMap(\.blocked).first,
                           targets: BackupTargets.all().filter(\.enabled).count, arrived: status.run.map { $0.uploaded + $0.duplicates } ?? 0,
                           isRunning: activity != nil, last: sent?.state ?? activity?.content.state, now: now) {
        case .keep:
            break
        case .start(let state):
            start(state, name: Self.name(status), now: now)
        case .update(let state):
            if let activity {
                update(activity, state, now: now)
            }
        case .end(let state, let seconds):
            if let activity {
                end(activity, state, after: seconds, now: now)
            }
        case .endAll:
            endAll()
        }
    }

    /// Ends every activity of the backup at once (switched off, nothing to back up any more).
    func endAll() {
        sent = nil
        for activity in Activity<BackupActivityAttributes>.activities {
            Task { await activity.end(nil, dismissalPolicy: .immediate) }
        }
    }

    private func start(_ state: State, name: String, now: Date) {
        // (iOS refuses it in the background)
        guard UIApplication.shared.applicationState == .active else { return }
        // the last word of the one before goes: two of them side by side would contradict each other
        for old in Activity<BackupActivityAttributes>.activities {
            Task { await old.end(nil, dismissalPolicy: .immediate) }
        }

        do {
            _ = try Activity.request(attributes: BackupActivityAttributes(name: name),
                                     content: ActivityContent(state: state, staleDate: now.addingTimeInterval(15 * 60)), pushType: nil)
            sent = (state, now)
        } catch {
            // switched off for MatPhoto in the settings of iOS, too many activities …: the backup goes on without it
        }
    }

    private func update(_ activity: Activity<BackupActivityAttributes>, _ state: State, now: Date) {
        if let sent {
            let samePhase = sent.state.phase == state.phase
            let age = now.timeIntervalSince(sent.at)
            // nothing new, or the same phase again within a few seconds: not sent (a minute later it is, to move the stale date on)
            if samePhase && (age < Self.minimumInterval || (sent.state.sameNumbers(as: state) && age < 60)) {
                return
            }
        }

        sent = (state, now)
        let content = ActivityContent(state: state, staleDate: now.addingTimeInterval(15 * 60))
        Task { await activity.update(content) }
    }

    private func end(_ activity: Activity<BackupActivityAttributes>, _ state: State, after seconds: TimeInterval, now: Date) {
        sent = nil
        Task { await activity.end(ActivityContent(state: state, staleDate: nil), dismissalPolicy: .after(now.addingTimeInterval(seconds))) }
    }

    /// What is backed up: "MatPhoto", "NAS" or "2 Ziele" – never the name of a connection, which is often the address of a server (the island and the
    /// lock screen are seen by anyone near the iPhone).
    private static func name(_ status: BackupStatus) -> String {
        let targets = BackupTargets.all().filter(\.enabled)
        if targets.count > 1 {
            return String(localized: "\(targets.count) targets")
        }

        let connection = targets.first.flatMap { target in Connections.all().first { $0.id == target.connectionID } }
        return connection?.kind == .nas ? "NAS" : "MatPhoto"
    }
}

private extension BackupActivityAttributes.ContentState {
    /// The same numbers (the time left aside: it moves with every estimate).
    func sameNumbers(as other: Self) -> Bool {
        phase == other.phase && done == other.done && total == other.total && givenUp == other.givenUp && sending == other.sending && message == other.message
    }
}
