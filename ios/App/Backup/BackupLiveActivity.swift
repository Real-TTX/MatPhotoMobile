import ActivityKit
import Foundation
import UIKit

/// The backup in the Dynamic Island and on the lock screen (`BackupActivityAttributes`, `Widgets/BackupActivityWidget.swift`).
///
/// iOS lets an app START a Live Activity only while it is open: it starts once the backup uploads with photos left (the app open, "Back up now", Turbo).
/// Then every state the backup publishes updates it – also when iOS wakes MatPhoto in the background for its uploads (each finished upload of the session
/// wakes it a moment) –, at most every few seconds unless the phase changes; the time left counts down by itself in the island. It ends when everything is
/// backed up (it stays on the lock screen a quarter of an hour) or a target stopped (an hour, with the reason). Switched off in the backup's settings
/// (`BackupTargets.liveActivity`, on by default).
@MainActor
final class BackupLiveActivity {
    static let shared = BackupLiveActivity()

    typealias State = BackupActivityAttributes.ContentState

    /// The fewest seconds between two updates of the same phase (ActivityKit throttles an app that updates more often).
    static let minimumInterval: TimeInterval = 5

    private var sent: (state: State, at: Date)?
    #if DEBUG
    private var demoCleaned = false
    #endif

    private var current: Activity<BackupActivityAttributes>? { Activity<BackupActivityAttributes>.activities.first }

    /// What the activity shows for the state of the backup (pure: the tests call it).
    static func state(estimate: BackupEstimate, working: Bool, blocked: String?, now: Date = Date()) -> State {
        let phase: State.Phase = blocked != nil ? .stopped : estimate.pending == 0 ? .done : working ? .uploading : .waiting
        let endsAt = phase == .uploading && estimate.live ? estimate.seconds.map { now.addingTimeInterval($0) } : nil
        return State(phase: phase, done: estimate.done, total: estimate.done + estimate.pending, bytesLeft: estimate.bytesLeft,
                     speed: phase == .uploading ? estimate.speed : nil, endsAt: endsAt, message: blocked)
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

        guard let estimate = status.estimate else { return }
        let blocked = status.targets.values.compactMap(\.blocked).first
        let state = Self.state(estimate: estimate, working: status.isWorking, blocked: blocked, now: now)

        // one activity of the backup; an earlier start of the app may have left more
        let all = Activity<BackupActivityAttributes>.activities
        for extra in all.dropFirst() {
            Task { await extra.end(nil, dismissalPolicy: .immediate) }
        }

        guard let activity = all.first else {
            start(state, name: Self.name(status), now: now)
            return
        }

        switch state.phase {
        case .done:
            end(activity, state, after: 15 * 60, now: now)
        case .stopped:
            end(activity, state, after: 60 * 60, now: now)
        case .uploading, .waiting:
            update(activity, state, now: now)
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
        // only while uploading with photos left, and only with the app open (iOS refuses it in the background)
        guard state.phase == .uploading, state.pending > 0, UIApplication.shared.applicationState == .active else { return }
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
        phase == other.phase && done == other.done && total == other.total && message == other.message
    }
}
