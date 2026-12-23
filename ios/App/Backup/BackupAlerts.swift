import Foundation
import MatKit
import UIKit
import UserNotifications

/// What the backup tells the person who does not look: at once when a target has stopped and only they can help, and after a week without a look at the photos.
/// On from the first target on; iOS is asked for its permission then, never at the start. (The message after every backup is another one, `BackupTargets.notify`.)
@MainActor
final class BackupAlerts: NSObject, UNUserNotificationCenterDelegate {
    static let shared = BackupAlerts()

    /// A target that waits for the person.
    struct Stop: Equatable {
        let target: String
        let name: String
        let reason: String
    }

    /// What was said of a target: the same reason is said once, until something went there again.
    struct Told: Codable, Equatable {
        var reason: String
        var at: Date
    }

    /// How a target stands, as far as this is concerned.
    struct State: Equatable {
        let id: String
        let name: String
        let blocked: String?
        /// The last file it took.
        let lastSuccess: Date?
    }

    /// How long nobody has looked before the person is asked to open the app.
    static let quiet = 7
    private static let onKey = "backup.alerts"
    private static let toldKey = "backup.alertsTold"
    private static let reminder = "backup-reminder"

    /// Switched on unless the person switched it off.
    static var isOn: Bool {
        get { AppGroup.defaults.object(forKey: onKey) as? Bool ?? true }
        set { AppGroup.defaults.set(newValue, forKey: onKey) }
    }

    private var told: [String: Told] = AppGroup.defaults.data(forKey: BackupAlerts.toldKey).flatMap { try? JSONDecoder().decode([String: Told].self, from: $0) } ?? [:]
    private var planned: Date?
    private var hasReminder: Bool?

    // MARK: - what there is to say

    /// What stays said: not of a target that is gone, nor of one that took a file since.
    nonisolated static func stillTold(_ told: [String: Told], of states: [State]) -> [String: Told] {
        told.filter { target, said in
            guard let state = states.first(where: { $0.id == target }) else { return false }
            return state.blocked != nil || (state.lastSuccess ?? .distantPast) <= said.at
        }
    }

    /// The stops nobody was told about.
    nonisolated static func news(_ states: [State], told: [String: Told]) -> [Stop] {
        states.compactMap { state in
            guard let reason = state.blocked, told[state.id]?.reason != reason else { return nil }
            return Stop(target: state.id, name: state.name, reason: reason)
        }
    }

    // MARK: - the life of the app

    /// The app starts: a tap on a message opens the page of the backup, and what happened while the person looked is said once they left.
    func start() {
        UNUserNotificationCenter.current().delegate = self
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { BackupAlerts.shared.check(BackupStatus.shared) }
        }
    }

    /// The backup has something new to show. While the app is open its pages say it.
    func check(_ status: BackupStatus) {
        let targets = BackupTargets.all().filter(\.enabled)
        let connections = Connections.all()
        let states = targets.map { target in
            let shown = status.status(target.id)
            return State(id: target.id, name: connections.first { $0.id == target.connectionID }?.name ?? "MatPhoto", blocked: shown.blocked, lastSuccess: shown.lastSuccess)
        }

        let still = Self.stillTold(told, of: states)
        if still != told { keep(still) }
        if targets.isEmpty || !Self.isOn {
            forgetReminder()
            return
        }

        // (not while it is only covered for a moment, either: iOS shows no message of the app in front, and it would count as said)
        guard UIApplication.shared.applicationState == .background else { return }
        for stop in Self.news(states, told: told) {
            let content = UNMutableNotificationContent()
            content.title = String(localized: "The backup has stopped")
            content.body = "\(stop.name): \(stop.reason)"
            content.sound = .default
            // (one per target: a newer reason takes the place of the older one)
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "backup-stop-\(stop.target)", content: content, trigger: nil))
            var now = told
            now[stop.target] = Told(reason: stop.reason, at: Date())
            keep(now)
        }
    }

    /// The photos were looked through and nothing is left, or some went: the week begins anew.
    func looked(now: Date = Date()) {
        guard Self.isOn, BackupTargets.all().contains(where: \.enabled) else { return }
        // (a night brings many looks)
        if hasReminder == true, let planned, now.timeIntervalSince(planned) < 3600 { return }
        planned = now
        hasReminder = true
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Backup")
        content.body = String(localized: "Not checked for \(Self.quiet) days. Open MatPhoto.")
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: TimeInterval(Self.quiet) * 86_400, repeats: false)
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: Self.reminder, content: content, trigger: trigger))
    }

    private func forgetReminder() {
        guard hasReminder != false else { return }
        hasReminder = false
        planned = nil
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [Self.reminder])
    }

    private func keep(_ told: [String: Told]) {
        self.told = told
        AppGroup.defaults.set(try? JSONEncoder().encode(told), forKey: Self.toldKey)
    }

    // MARK: - the permission

    /// A target was made: iOS asks the person whether MatPhoto may send messages.
    func targetMade() async {
        guard Self.isOn else { return }
        await ask()
    }

    /// (Asked once by iOS: after an answer nothing shows any more.)
    func ask() async {
        guard !Self.isTest else { return }
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound])
        looked()
    }

    /// (The question of iOS would lie over the pages of a test, which cannot answer it.)
    private static var isTest: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.environment["MATPHOTO_NO_QUESTIONS"] == "1"
        #else
        return false
        #endif
    }

    // MARK: - a tap

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        await MainActor.run { UIApplication.shared.open(WidgetLink.backup.url) }
    }
}
