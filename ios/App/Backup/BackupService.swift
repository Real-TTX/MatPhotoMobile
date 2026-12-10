import BackgroundTasks
import Foundation
import MatKit
import Network
import Observation
import Photos
import UIKit
import UserNotifications

/// The state of one target as the views show it.
struct TargetStatus: Equatable, Sendable {
    /// Photos and videos of the iPhone not backed up there yet.
    var pending = 0
    /// Files being read or uploaded now (MatPhoto: also the ones waiting in the upload session of the system).
    var running = 0
    /// The file going now (NAS) and how far it is.
    var current: String?
    var progress: Double?
    /// Why the backup stopped until the person does something (signed out, no right to write, the NAS wants another password).
    var blocked: String?
    /// The last error it will try again after.
    var lastError: String?
    var uploaded = 0
    var duplicates = 0
    var bytes: Int64 = 0
    var lastSuccess: Date?
    /// Photos done there (the whole photo, a Live Photo with its video).
    var done = 0
    /// The photos given up on, with the reason.
    var skipped: [String] = []
    /// MatPhoto: this device as MatPhoto knows it (what waits in its import folder).
    var device: BackupDevice?
    /// MatPhoto: the files handed to the upload of iOS and not answered yet, and of them the ones the app sends itself now.
    var handed = 0
    var direct = 0
}

/// What the backup views show.
@MainActor
@Observable
final class BackupStatus {
    static let shared = BackupStatus()

    var authorization = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    var targets: [String: TargetStatus] = [:]
    /// The run going on now.
    var run: BackupRun?
    /// The runs kept, newest first.
    var history: [BackupRun] = BackupHistory.shared.all
    /// How long it still needs (nil: nothing switched on).
    var estimate: BackupEstimate?
    /// The numbers per day changed (the bars read `BackupStats` again).
    var statsVersion = 0
    /// The network now: none, or mobile data / a hotspot (a target "only in Wi-Fi" waits there).
    var offline = false
    var expensiveNetwork = false
    /// A continued task of iOS runs ("Back up in the background"): iOS shows its progress, the page says it goes on, the Live Activity of the app hides.
    var continuedRunning = false
    /// DEBUG: the screenshots show a backup under way.
    var demoWorking = false

    func status(_ target: String) -> TargetStatus {
        targets[target] ?? TargetStatus()
    }

    var pending: Int { targets.values.map(\.pending).max() ?? 0 }
    var isWorking: Bool { demoWorking || targets.values.contains { $0.running > 0 } }
}

/// The backup of the photos of this iPhone (all, or the albums chosen) to every target switched on: every photo and video (a Live Photo with its video, under
/// the names the camera gave them, so they stay a pair).
///
/// - **MatPhoto** = MatPhoto's backup of devices: the device is registered with what it backs up (`PUT backup/device`), MatPhoto is asked once what it has
///   of the files of this iPhone (`backup/known`: a new installation uploads nothing twice), then every file goes through a background `URLSession` into
///   the import folder of the library (`POST backup/files`), where it waits until the import of MatPhoto sorts it. While the app is open it prepares many
///   uploads ahead (`aheadFiles`, `aheadBytes`), which the system uploads on its own after the app was left; every finished upload wakes the app for a
///   moment to prepare the next ones. A file MatPhoto has already is answered `there` (nothing is written), which counts as done.
/// - **NAS** over SMB while the app runs: open, in the time iOS gives it in the background (refresh, processing) and in "Back up now", which goes on after the
///   app was left as a continued task of the system (iOS 26 and later, with its progress shown by iOS).
///
/// Every run – why it started (`BackupTrigger`), when, what it did – goes into `BackupHistory`, so the person sees whether the backup runs in the background.
final class BackupService: NSObject, URLSessionDataDelegate, PHPhotoLibraryChangeObserver, @unchecked Sendable {
    static let shared = BackupService()
    static let sessionIdentifier = "info.schmoldt.matphoto.backup"

    /// Files read from the photo library at the same time; uploads at the same time per server.
    static let parallel = 3
    /// What the app prepares for the upload session of the system while it is open – the system uploads it after the app was left, at once and one
    /// after the other. Only what is handed over while the app is OPEN goes so: an upload handed over in the background is "discretionary" for iOS
    /// whatever the session says (it waits, often for the charger and Wi-Fi), and the wakes of the session come further apart each time (iOS's rate
    /// limiter; reset when the app is opened). So the app hands over much while it is open and little in a wake.
    static let aheadFiles = 300
    static let aheadBytes: Int64 = 4_000_000_000
    /// Turbo (`BackupTargets.turbo`): everything the free space allows is handed to the upload of iOS while the app is open.
    static let turboFiles = 1000
    static let turboBytes: Int64 = 16_000_000_000
    /// Uploads at the same time per server in the session of the system.
    static let uploadsPerServer = 6
    /// Below this much free space on the iPhone nothing is prepared ahead.
    static let keepFree: Int64 = 5_000_000_000
    /// How often the photos still to back up are counted through the whole library (the count shown); in between the plan stops once it has enough.
    static let countEvery: TimeInterval = 30

    // everything below is touched on `queue` only (the session delivers its events there too)
    private let queue = DispatchQueue(label: "info.schmoldt.matphoto.backup", qos: .utility)
    private lazy var delegateQueue: OperationQueue = {
        let delegateQueue = OperationQueue()
        delegateQueue.maxConcurrentOperationCount = 1
        delegateQueue.underlyingQueue = queue
        return delegateQueue
    }()
    private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
        configuration.sessionSendsLaunchEvents = true
        configuration.isDiscretionary = false
        configuration.httpMaximumConnectionsPerHost = Self.uploadsPerServer
        configuration.timeoutIntervalForResource = 7 * 24 * 60 * 60
        return URLSession(configuration: configuration, delegate: self, delegateQueue: delegateQueue)
    }()
    /// The uploads while iOS gives the app time in the background (a background task, a continued task, the half minute after leaving): sent at once by
    /// the app itself – not "discretionary" as an upload handed to the session of the system in the background. What has not finished when the time
    /// ends goes into the session of the system (`handOver`).
    private lazy var direct: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.httpMaximumConnectionsPerHost = Self.uploadsPerServer
        configuration.timeoutIntervalForRequest = 120
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration, delegate: self, delegateQueue: delegateQueue)
    }()

    private final class TargetState {
        var target: BackupTarget
        var connection: Connection
        let ledger: BackupLedger
        var blocked: String?
        var lastError: String?
        var retryAt: Date?
        var failures: [String: Int] = [:]
        var pending = 0
        /// When `pending` was counted through the whole library last (`countEvery`).
        var counted = Date.distantPast
        /// MatPhoto: the units being read now, and how many uploads wait in the session.
        var preparing: Set<String> = []
        /// The units handed to the upload session and not answered yet. Kept here (not read from the session each time: its list comes late, and a unit
        /// between being read and being handed over would be planned twice); the tasks of an earlier start of the app are taken over once.
        var inFlight: Set<String> = []
        /// Of them the ones sent by the app itself (`direct`) now.
        var direct: Set<String> = []
        var adoptedSession = false
        var queued: Int { inFlight.count }
        /// MatPhoto: the device as registered, with what was sent (a change of the settings or the name registers it again).
        var device: BackupDevice?
        var registered: BackupDeviceBody?
        var registering = false
        var checkingKnown = false
        /// A refusal of an upload registers the device again once (it was removed in MatPhoto); a second one stops.
        var registeredAgain = false
        /// NAS: the loop running now.
        var nasTask: Task<Void, Never>?
        var current: String?
        var progress: Double?

        init(target: BackupTarget, connection: Connection) {
            self.target = target
            self.connection = connection
            ledger = BackupLedger(target: target.id)
        }
    }

    private var states: [String: TargetState] = [:]
    /// The answers of the uploads, by session and task (two sessions count their tasks each from 1).
    private var responses: [String: Data] = [:]
    /// Direct uploads cancelled because they went into the session of the system (`handOver`): their end leaves the body and the unit alone.
    private var moved: Set<String> = []
    private var observing = false
    private var refillPending = false
    private var backgroundCompletion: (() -> Void)?

    /// The time the backup has – the app open, background tasks until their end, a continued task of the system – and the rules that keep it ONE
    /// backup whatever starts it (`BackupWindows`).
    private var windows = BackupWindows()
    private var foreground: Bool { windows.foreground }
    private var deadline: Date? { windows.deadline() }
    /// What ends each open window of a background task (`windows.tasks`): its task is finished, the request of the leaving app ended.
    private var windowDone: [String: () -> Void] = [:]
    /// Counts every change of the numbers per day (the views read them again).
    private var statsVersion = 0
    /// The continued task running (its identifier is `windows.continued`).
    private var continued: AnyObject?
    private var stopping = false
    private var run: BackupRun?
    private var unitsDone = 0

    #if DEBUG
    /// Tests: the background task to play once the app is left (`-SimulateBackground`); nothing runs while the app is open.
    var simulating: BackupTrigger?
    #endif

    private let pathMonitor = NWPathMonitor()
    private var path: NWPath?

    override init() {
        super.init()
        pathMonitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let wasUp = self.path?.status == .satisfied
            self.path = path
            if !wasUp && path.status == .satisfied {
                // back in a network: the NAS and the retries go on
                for state in self.states.values { state.retryAt = nil }
                self.go()
            }
        }
        pathMonitor.start(queue: queue)
    }

    /// The files waiting to be uploaded (in the app group: the extension of a later version may share it).
    /// The bodies of the uploads: in the app's OWN container, never the app group's. iOS ends an app at once (0xdead10cc) that is suspended with a
    /// file of a shared container open – the copy of a video into its body ran on when the iPhone was locked, and the app was gone (9.12.2026).
    /// Application Support, not tmp or Caches: the upload session reads a body after the app was left; not in the iCloud backup of the iPhone.
    static var outbox: URL {
        var url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Outbox", isDirectory: true)
        if !FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? url.setResourceValues(values)
        }

        return url
    }

    /// Where the bodies lay before 9.12.2026: in the app group. Removed once the upload session has no task left that may read one.
    private static var sharedOutbox: URL { AppGroup.container.appendingPathComponent("Outbox", isDirectory: true) }

    // MARK: - what the app calls

    /// The app came to the front: a run of the app starts, every target goes on.
    func appBecameActive() {
        #if DEBUG
        if simulating != nil { return }
        #endif
        queue.async {
            // the windows of background tasks close (their tasks are finished, the work goes on here); a continued task goes on and its run stays
            let closed = self.windows.becameActive()
            self.stopping = false
            _ = self.session
            self.observe()
            self.begin(.app)
            for id in closed {
                self.windowDone.removeValue(forKey: id)?()
            }

            self.go()
        }
    }

    /// The app was left: in the half minute iOS gives on request (`beginBackgroundTask`) the photos being read go into the upload session and the file going
    /// to the NAS is finished; then the NAS stops (unless a continued task goes on), MatPhoto's uploads go on in the session of the system. `done` ends the
    /// request.
    func appEnteredBackground(_ done: @escaping () -> Void) {
        #if DEBUG
        if let trigger = simulating {
            // held by the request of the leaving app: the handler as iOS would call it, a few seconds later
            queue.asyncAfter(deadline: .now() + 3) { self.runInBackground(trigger, seconds: 22) { done() } }
            return
        }
        #endif
        queue.async {
            // a continued task or a background task gives the time already: no window of its own
            guard self.windows.enteredBackground() else {
                self.go()
                done()
                return
            }

            self.windowDone[BackupWindows.leaving] = done
            self.go()
            self.settle(BackupWindows.leaving)
        }
    }

    /// A setting changed, a target was added or switched on, the person wants it again after an error: forgets the stops and starts what can go.
    func resume() {
        queue.async {
            for state in self.states.values {
                state.blocked = nil
                state.retryAt = nil
                state.failures = [:]
            }

            _ = self.session
            self.observe()
            self.go()
            self.session.getAllTasks { tasks in
                if tasks.isEmpty {
                    try? FileManager.default.removeItem(at: Self.sharedOutbox)
                }
            }
        }
    }

    /// "Back up now": a continued task of the system where there is one (iOS 26: it goes on after the app was left, with its progress shown by iOS),
    /// else a run while the app is open.
    /// ONE continued task: a tap while one is asked for or runs starts none (the stops are forgotten, the backup goes on in it).
    func backUpNow() {
        queue.async {
            for state in self.states.values {
                state.blocked = nil
                state.retryAt = nil
            }

            guard self.windows.backUpNow() == .submit else {
                self.go()
                return
            }

            self.publish()
            DispatchQueue.main.async {
                if BackupScheduler.submitContinued() {
                    return
                }

                self.queue.async {
                    self.windows.continuedRefused()
                    self.begin(.manual)
                    self.go()
                }
            }
        }
    }

    /// Stops the uploads of a target (switched off, removed) or of all targets (signing out of everything).
    func stop(target id: String? = nil) {
        queue.async {
            for session in [self.session, self.direct] {
                session.getAllTasks { tasks in
                    for task in tasks where id == nil || Ticket.decode(task.taskDescription)?.target == id {
                        task.cancel()
                    }
                }
            }

            for (key, state) in self.states where id == nil || key == id {
                state.nasTask?.cancel()
            }

            if let id {
                self.states.removeValue(forKey: id)
            } else {
                self.states = [:]
            }

            self.publish()
        }
    }

    /// The system woke the app for events of the upload session: they come to the delegate, then the handler is called.
    func handleBackgroundEvents(_ completion: @escaping () -> Void) {
        queue.async {
            self.backgroundCompletion = completion
            if self.run == nil && !self.foreground {
                self.begin(.session)
            }

            _ = self.session
        }
    }

    /// A background task of the system (refresh, processing): works until `seconds` are over or nothing is left, then calls `done`. With the app open or
    /// a continued task running the backup runs already: `done` at once. Several background tasks share one window.
    func runInBackground(_ trigger: BackupTrigger, seconds: TimeInterval, _ done: @escaping () -> Void) {
        queue.async {
            let id = trigger.rawValue
            guard self.windows.taskStarted(id, until: Date().addingTimeInterval(seconds)) else {
                done()
                return
            }

            self.windowDone.removeValue(forKey: id)?()
            self.windowDone[id] = done
            self.stopping = false
            _ = self.session
            self.begin(trigger)
            for state in self.states.values {
                state.retryAt = nil
            }

            self.go()
            self.settle(id)
        }
    }

    /// The time iOS gave a background task is over: its window closes; was it the last, the NAS stops after the file going now, the uploads of the app go
    /// into the session of the system and the run is kept with the reason. Then `done`.
    func expire(_ trigger: BackupTrigger, _ done: @escaping () -> Void = {}) {
        queue.async {
            let id = trigger.rawValue
            guard self.windowDone[id] != nil else {
                done()
                return
            }

            self.windowDone[id] = done
            self.close(id, expired: true)
        }
    }

    /// Waits until the window `id` has nothing left to do (two quiet seconds) or its time is over, then closes it. Stops once it was closed otherwise (the
    /// app came to the front).
    private func settle(_ id: String, quietSince: Date? = nil) {
        guard windowDone[id] != nil else { return }
        guard let end = windows.tasks[id], end > Date(), !stopping else {
            close(id, expired: false)
            return
        }

        let working = states.values.contains { !$0.preparing.isEmpty || !$0.direct.isEmpty || $0.nasTask != nil || $0.registering || $0.checkingKnown }
        if working {
            queue.asyncAfter(deadline: .now() + 1) { self.settle(id) }
        } else if let quietSince, Date().timeIntervalSince(quietSince) >= 2 {
            close(id, expired: false)
        } else {
            queue.asyncAfter(deadline: .now() + 1) { self.settle(id, quietSince: quietSince ?? Date()) }
        }
    }

    /// Closes the window of a background task. The last one ends the run (with the reason when iOS ended the time) and hands the uploads of the app to
    /// iOS before its task is finished; another one only finishes its task.
    private func close(_ id: String, expired: Bool) {
        let done = windowDone.removeValue(forKey: id) ?? {}
        guard windows.taskEnded(id) else {
            done()
            return
        }

        if expired {
            stopping = true
            for state in states.values {
                state.nasTask?.cancel()
            }
        }

        if run?.trigger != .continued {
            end(note: expired ? String(localized: "iOS ended the time it gave the backup.") : nil)
        }

        handOver(done)
    }

    /// The uploads the app sends itself go into the session of the system before iOS suspends the app (they start there anew; the body stays). Calls
    /// `done` on the queue of the backup.
    private func handOver(_ done: @escaping () -> Void) {
        direct.getAllTasks { tasks in
            self.queue.async {
                for task in tasks where task.state == .running || task.state == .suspended {
                    guard let ticket = Ticket.decode(task.taskDescription), let request = task.originalRequest else {
                        task.cancel()
                        continue
                    }

                    let body = Self.outbox.appendingPathComponent(ticket.body)
                    let state = ticket.target.flatMap { self.states[$0] }
                    state?.direct.remove(ticket.unit)
                    guard FileManager.default.fileExists(atPath: body.path) else {
                        task.cancel()
                        continue
                    }

                    self.moved.insert(Self.key(self.direct, task))
                    task.cancel()
                    let handed = self.session.uploadTask(with: request, fromFile: body)
                    handed.taskDescription = task.taskDescription
                    handed.resume()
                }

                self.publish()
                done()
            }
        }
    }

    private static func key(_ session: URLSession, _ task: URLSessionTask) -> String {
        "\(session.configuration.identifier == nil ? "direct" : "system")-\(task.taskIdentifier)"
    }

    /// Asks MatPhoto again what waits in the import folder of the device of every MatPhoto target (after sorting, or when the backup page opens).
    func refreshDevices() {
        queue.async {
            for state in self.refreshStates() where state.connection.kind == .matphoto {
                guard let account = Connections.account(state.connection) else { continue }
                let id = state.target.id
                Task.detached(priority: .utility) {
                    guard let device = try? await account.api.backupDevice() else { return }
                    self.queue.async {
                        self.states[id]?.device = device
                        self.publish()
                    }
                }
            }
        }
    }

    /// Tries the photos of a target given up on again.
    func retrySkipped(_ target: String) {
        queue.async {
            self.states[target]?.ledger.retrySkipped()
            self.states[target]?.failures = [:]
            self.go()
        }
    }

    // MARK: - continued task (iOS 26)

    @available(iOS 26.0, *)
    func runContinued(_ task: BGContinuedProcessingTask) {
        queue.async {
            // ONE continued task: a second one iOS starts anyway is finished at once (its progress would stand beside the first one's)
            let id = task.identifier
            guard self.windows.continuedStarted(id) else {
                task.setTaskCompleted(success: true)
                return
            }

            self.continued = task
            self.stopping = false
            self.unitsDone = 0
            for state in self.states.values {
                state.blocked = nil
                state.retryAt = nil
            }

            _ = self.session
            self.begin(.continued)
            // the service lives as long as the app (`shared`)
            task.expirationHandler = {
                self.queue.async {
                    guard self.continued === task else { return }
                    self.stopping = true
                    for state in self.states.values {
                        state.nasTask?.cancel()
                    }

                    self.end(note: String(localized: "iOS ended the time it gave the backup."))
                    self.finishContinued(task, success: false)
                }
            }

            self.go()
            self.updateContinued()
            self.whenSettled(waitForUploads: true) {
                guard self.continued === task else { return }
                self.end(note: nil)
                self.finishContinued(task, success: true)
            }
        }
    }

    /// The continued task ends: in the background with no other time left the uploads of the app go to iOS first; open, the run of the app goes on.
    @available(iOS 26.0, *)
    private func finishContinued(_ task: BGContinuedProcessingTask, success: Bool) {
        continued = nil
        let last = windows.continuedEnded(task.identifier)
        if foreground {
            stopping = false
            begin(.app)
        }

        publish()
        if last {
            handOver { task.setTaskCompleted(success: success) }
        } else {
            task.setTaskCompleted(success: success)
        }
    }

    private func updateContinued() {
        guard #available(iOS 26.0, *), let task = continued as? BGContinuedProcessingTask else { return }
        let pending = states.values.map(\.pending).reduce(0, +)
        let total = Int64(max(1, unitsDone + pending)) * 100
        let running = states.values.compactMap(\.progress).first ?? 0
        task.progress.totalUnitCount = total
        task.progress.completedUnitCount = min(total, Int64(unitsDone) * 100 + Int64(running * 99))
        task.updateTitle(String(localized: "Backing up photos"), subtitle: String(localized: "\(unitsDone) of \(unitsDone + pending)"))
    }

    // MARK: - the targets

    /// The targets switched on, as their states (made for a new target, forgotten for one removed).
    private func refreshStates() -> [TargetState] {
        let connections = Dictionary(uniqueKeysWithValues: Connections.all().map { ($0.id, $0) })
        let targets = BackupTargets.all().filter { $0.enabled && connections[$0.connectionID] != nil }
        let ids = Set(targets.map(\.id))
        for (id, state) in states where !ids.contains(id) {
            state.nasTask?.cancel()
            states.removeValue(forKey: id)
        }

        for target in targets {
            let connection = connections[target.connectionID]!
            if let state = states[target.id] {
                state.target = target
                state.connection = connection
            } else {
                states[target.id] = TargetState(target: target, connection: connection)
            }
        }

        return targets.compactMap { states[$0.id] }
    }

    private static var allowed: Bool {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        return status == .authorized || status == .limited
    }

    /// Whether there is time to work: the app open, a background task, a continued task.
    private var mayWork: Bool {
        guard !stopping else { return false }
        return windows.mayWork()
    }

    /// Starts what can go on every target.
    private func go() {
        guard Self.allowed else {
            publish()
            return
        }

        for state in refreshStates() {
            if state.blocked != nil {
                continue
            }

            if let retryAt = state.retryAt, retryAt > Date() {
                continue
            }

            switch state.connection.kind {
            case .matphoto:
                fillMatPhoto(state)
            case .nas:
                startNAS(state)
            }
        }

        publish()
    }

    // MARK: - planning

    struct Unit {
        let key: String
        let asset: String
        let all: [String]
        let resource: PHAssetResource
        /// The folder on a NAS (`Imports/Backup iPhone/2026/2026.12`); MatPhoto chooses its folder itself.
        let folder: String
        let date: Date?
        let name: String
    }

    /// The next files of a target (newest photos first) and how many photos are still to do there.
    private func plan(_ state: TargetState, busy: Set<String>, limit: Int) -> ([Unit], Int) {
        let target = state.target
        let ledger = state.ledger
        let nas = state.connection.kind == .nas
        var units: [Unit] = []
        var pending = 0
        // every finished upload plans again: the whole library (tens of thousands of photos) only now and then, else up to what is needed
        let count = Date().timeIntervalSince(state.counted) >= Self.countEvery
        var complete = true
        Self.forEachAsset(of: target) { asset in
            let id = asset.localIdentifier
            if ledger.isDone(asset: id) || ledger.isSkipped(id) {
                return true
            }

            pending += 1
            guard units.count < limit else {
                complete = false
                return count
            }

            let resources = Self.resources(of: asset)
            guard !resources.isEmpty else {
                ledger.skip(id, reason: String(localized: "A photo without a file"))
                return true
            }

            let keys = resources.map { Self.unitKey(id, $0) }
            var finished = true
            for (resource, key) in zip(resources, keys) where !ledger.isDone(unit: key) {
                finished = false
                guard !busy.contains(key), units.count < limit else {
                    continue
                }

                units.append(Unit(key: key, asset: id, all: keys, resource: resource, folder: nas ? target.nasPath(for: asset.creationDate) : "",
                                  date: asset.creationDate, name: resource.originalFilename))
            }

            if finished {
                ledger.markAsset(id)
                pending -= 1
            }

            return true
        }

        if count || complete {
            state.pending = pending
            state.counted = Date()
        }

        return (units, state.pending)
    }

    // MARK: - MatPhoto: the upload session of the system

    /// What an upload task carries (its taskDescription survives a new start of the app).
    private struct Ticket: Codable {
        let target: String?
        let unit: String
        let asset: String
        let all: [String]
        let body: String
        let name: String
        let bytes: Int64?

        var encoded: String {
            (try? JSONEncoder().encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        }

        static func decode(_ text: String?) -> Ticket? {
            text.flatMap { try? JSONDecoder().decode(Ticket.self, from: Data($0.utf8)) }
        }
    }

    /// Whether an upload goes out through the app itself now: iOS gives it time in the background (a background task, a continued task, the half minute
    /// after leaving). Open, it goes to the session of the system (not discretionary then, and it goes on after the app was left).
    private var sendsDirectly: Bool {
        !foreground && mayWork
    }

    /// Only in Wi-Fi: the target says so, or – in the background – the schedule (`BackupSchedule.wifiOnly`).
    private func wifiOnly(_ state: TargetState) -> Bool {
        state.target.wifiOnly || (!foreground && BackupSchedule.current.wifiOnly)
    }

    /// How many more uploads may be prepared for a target now, never more than `parallel` read at once:
    /// - open: many (`aheadFiles`/`aheadBytes`, Turbo `turboFiles`/`turboBytes`, the free space allowing) – the session of the system uploads them at
    ///   once and after the app was left;
    /// - time in the background: as many as the app sends at once, and a few ready behind them;
    /// - a wake of the session: a few (handed over now they are discretionary for iOS).
    private func room(_ state: TargetState) -> Int {
        let reading = Self.parallel - state.preparing.count
        if sendsDirectly {
            return max(0, min(Self.uploadsPerServer + Self.parallel - state.direct.count - state.preparing.count, reading))
        }

        let inFlight = state.queued + state.preparing.count
        let ahead: Int
        if foreground {
            let free = (try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
                .volumeAvailableCapacityForImportantUsage ?? 0
            let room = min(BackupTargets.turbo ? Self.turboBytes : Self.aheadBytes, free - Self.keepFree)
            ahead = Self.outboxBytes() < room ? (BackupTargets.turbo ? Self.turboFiles : Self.aheadFiles) : Self.parallel
        } else {
            // woken by the session: enough to keep it going until the next wake
            ahead = Self.parallel
        }

        return max(0, min(ahead - inFlight, reading))
    }

    private static func outboxBytes() -> Int64 {
        let files = (try? FileManager.default.contentsOfDirectory(at: outbox, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    private func fillMatPhoto(_ state: TargetState) {
        guard let account = Connections.account(state.connection), state.target.library != nil else {
            state.blocked = String(localized: "MatPhoto no longer accepts this device. Please connect it again.")
            return
        }

        // first the device (registered again when what it backs up or its name changed), then once what MatPhoto has already
        let body = state.target.deviceBody(albumNames: state.target.albumNames())
        guard state.device != nil, state.registered == body else {
            register(state, body, account: account)
            return
        }

        guard state.ledger.knownChecked else {
            checkKnown(state, account: account)
            return
        }

        session.getAllTasks { tasks in
            self.queue.async {
                let mine = tasks.filter { ($0.state == .running || $0.state == .suspended) && Ticket.decode($0.taskDescription)?.target == state.target.id }
                if !state.adoptedSession {
                    state.inFlight.formUnion(mine.compactMap { Ticket.decode($0.taskDescription)?.unit })
                    state.adoptedSession = true
                }

                let busy = state.inFlight.union(state.preparing)
                let room = self.mayWork || self.backgroundCompletion != nil ? self.room(state) : 0
                let (units, _) = self.plan(state, busy: busy, limit: room)
                for unit in units {
                    self.prepare(unit, state, account: account)
                }

                self.publish()
                self.checkSettled()
            }
        }
    }

    /// `PUT backup/device`: this device into the library of the target, with what it backs up. Until MatPhoto answered nothing is uploaded.
    private func register(_ state: TargetState, _ body: BackupDeviceBody, account: Account) {
        guard !state.registering else { return }
        state.registering = true
        let id = state.target.id
        Task.detached(priority: .utility) {
            do {
                let device: BackupDevice
                do {
                    device = try await account.api.registerDevice(body)
                } catch let error as MatAPIError where error.status == 400 && (error.field ?? "").hasPrefix("selection") && body.selection.notBackedUp?.photos != nil {
                    // an older MatPhoto takes at most 16,000 characters of a selection: without the list of single photos (the count stays)
                    device = try await account.api.registerDevice(body.withoutPhotoList)
                }
                self.queue.async {
                    guard let state = self.states[id] else { return }
                    state.registering = false
                    state.device = device
                    state.registered = body
                    self.publish()
                    self.fillMatPhoto(state)
                }
            } catch {
                self.queue.async {
                    guard let state = self.states[id] else { return }
                    state.registering = false
                    self.deviceError(state, error)
                }
            }
        }
    }

    /// `POST backup/known` once per target: the files of the photos still to do that MatPhoto has already (uploaded by an earlier installation of the app,
    /// or there already) are done here without an upload.
    private func checkKnown(_ state: TargetState, account: Account) {
        guard !state.checkingKnown else { return }
        state.checkingKnown = true
        let ledger = state.ledger
        var items: [BackupKnown] = []
        Self.forEachAsset(of: state.target) { asset in
            let id = asset.localIdentifier
            guard !ledger.isDone(asset: id), !ledger.isSkipped(id) else { return true }
            items += Self.resourceKinds(of: asset).map { BackupKnown(asset: id, resource: $0) }
            return true
        }

        let id = state.target.id
        Task.detached(priority: .utility) {
            do {
                var known: [String: Set<String>] = [:]
                var start = 0
                while start < items.count {
                    let chunk = Array(items[start..<min(start + 1000, items.count)])
                    for answer in try await account.api.backupKnown(chunk) where answer.isKnown {
                        known[answer.asset, default: []].insert(answer.resource)
                    }

                    start += 1000
                }

                let found = known
                self.queue.async {
                    guard let state = self.states[id] else { return }
                    Self.markKnown(found, in: state.ledger)
                    state.ledger.knownChecked = true
                    state.checkingKnown = false
                    self.fillMatPhoto(state)
                }
            } catch {
                self.queue.async {
                    guard let state = self.states[id] else { return }
                    state.checkingKnown = false
                    self.deviceError(state, error)
                }
            }
        }
    }

    /// What MatPhoto has already counts as done: a photo whose every file it has at once, else the files it has.
    private static func markKnown(_ known: [String: Set<String>], in ledger: BackupLedger) {
        guard !known.isEmpty else { return }
        PHAsset.fetchAssets(withLocalIdentifiers: Array(known.keys), options: nil).enumerateObjects { asset, _, _ in
            let id = asset.localIdentifier
            let kinds = known[id] ?? []
            if Set(resourceKinds(of: asset)).isSubset(of: kinds) {
                ledger.markAsset(id)
                return
            }

            for resource in resources(of: asset) where kinds.contains(resourceKind(of: resource)) {
                ledger.markUnit(unitKey(id, resource), duplicate: true)
            }
        }
    }

    /// An answer of MatPhoto to the device: signed out, no right, no backup of devices, no import folder – the target stops until the person acts; else
    /// again in a minute.
    private func deviceError(_ state: TargetState, _ error: Error) {
        guard let error = error as? MatAPIError else {
            note(state, error.localizedDescription)
            later(state)
            publish()
            return
        }

        switch error.status {
        case 401:
            block(connection: state.connection.id, String(localized: "MatPhoto no longer accepts this device. Please connect it again."))
            return
        case 403:
            state.blocked = String(localized: "Your account may not add photos to this library.")
        case 404:
            state.blocked = String(localized: "This MatPhoto cannot take the backup of devices yet. Update it.")
        case 400, 409, 422:
            // the library has no import folder, or it is gone (MatPhoto says which)
            state.blocked = error.message
        default:
            note(state, error.message)
            later(state)
            publish()
            return
        }

        record(state) { $0.errors.append(state.blocked ?? "") }
        publish()
    }

    /// Writes the file of the photo into the body of an upload and hands it to the session. PhotoKit writes the original into a file of its own
    /// (`writeData`), which goes into the body a piece at a time: `requestData` handed over pieces PhotoKit released only at the end – a large
    /// video stood whole in memory, three at once were gigabytes, and iOS ended the app without a word (9.12.2026).
    private func prepare(_ unit: Unit, _ state: TargetState, account: Account) {
        state.preparing.insert(unit.key)
        let body = Self.outbox.appendingPathComponent(UUID().uuidString + ".upload")
        let multipart = MultipartBody()
        let writer: MultipartBody.Writer
        do {
            let date = unit.date.map { ISO8601DateFormatter.withZone.string(from: $0) }
            let fields: [(name: String, value: String)] = [("asset", unit.asset), ("resource", Self.resourceKind(of: unit.resource))]
                + (date.map { [("takenDate", $0), ("modified", $0)] } ?? [])
            writer = try MultipartBody.Writer(multipart, output: body, fields: fields, fileField: "file", fileName: unit.name,
                                              mimeType: UploadBody.mimeType(of: unit.name))
        } catch {
            state.preparing.remove(unit.key)
            note(state, error.localizedDescription)
            later(state)
            return
        }

        let raw = Self.outbox.appendingPathComponent(UUID().uuidString + ".original")
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        PHAssetResourceManager.default().writeData(for: unit.resource, toFile: raw, options: options) { error in
            // the copy into the body off the queue of the backup (a large video takes seconds), then back to it
            DispatchQueue.global(qos: .utility).async {
                var size: Int64 = 0
                var failure: Error? = error
                if failure == nil {
                    do {
                        size = try writer.append(contentsOf: raw)
                        try writer.finish()
                    } catch {
                        failure = error
                    }
                }

                try? FileManager.default.removeItem(at: raw)
                self.queue.async {
                    state.preparing.remove(unit.key)
                    if let failure {
                        writer.cancel()
                        if error != nil {
                            self.failed(unit, state, failure.localizedDescription)
                            self.go()
                        } else {
                            self.note(state, failure.localizedDescription)
                            self.later(state)
                        }
                        return
                    }

                    var request = account.api.backupFile(contentType: multipart.contentType)
                    request.allowsCellularAccess = !self.wifiOnly(state)
                    request.allowsExpensiveNetworkAccess = !self.wifiOnly(state)
                    request.allowsConstrainedNetworkAccess = !self.wifiOnly(state)
                    // with time in the background the app sends it itself; open (or in a wake) the session of the system takes it
                    let direct = self.sendsDirectly
                    let task = (direct ? self.direct : self.session).uploadTask(with: request, fromFile: body)
                    task.taskDescription = Ticket(target: state.target.id, unit: unit.key, asset: unit.asset, all: unit.all, body: body.lastPathComponent,
                                                  name: unit.name, bytes: size).encoded
                    task.resume()
                    state.inFlight.insert(unit.key)
                    if direct {
                        state.direct.insert(unit.key)
                    }
                    self.fillMatPhoto(state)
                }
            }
        }
    }

    // MARK: URLSessionDataDelegate

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        // the answer is a small JSON; the size is bounded for safety
        let key = Self.key(session, dataTask)
        var buffer = responses[key] ?? Data()
        if buffer.count < 64 * 1024 {
            buffer.append(data)
        }
        responses[key] = buffer
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let key = Self.key(session, task)
        let data = responses.removeValue(forKey: key) ?? Data()
        if moved.remove(key) != nil {
            // it went into the session of the system (`handOver`): that task has the body and the unit now
            return
        }

        guard let ticket = Ticket.decode(task.taskDescription) else {
            return
        }

        ticket.target.flatMap { states[$0] }?.direct.remove(ticket.unit)

        try? FileManager.default.removeItem(at: Self.outbox.appendingPathComponent(ticket.body))
        try? FileManager.default.removeItem(at: Self.sharedOutbox.appendingPathComponent(ticket.body))
        _ = refreshStates()
        guard let state = ticket.target.flatMap({ states[$0] }) ?? states.values.first(where: { $0.connection.kind == .matphoto }) else {
            return
        }

        state.inFlight.remove(ticket.unit)
        if let error {
            if (error as? URLError)?.code == .cancelled {
                return
            }

            note(state, "\(ticket.name): \(error.localizedDescription)")
            later(state)
            return
        }

        guard let http = task.response as? HTTPURLResponse else {
            later(state)
            return
        }

        switch http.statusCode {
        case 200..<300:
            // `there`: MatPhoto has the file already and wrote nothing; `waiting`: it is in the import folder of the device
            let answer = try? MatClient.decoder.decode(BackupFileAnswer.self, from: data)
            let duplicate = answer?.isThereAlready ?? UploadBody.isDuplicate(http)
            if !duplicate {
                state.device?.counts.waiting += 1
                state.device?.counts.backedUp += 1
            }

            state.ledger.markUnit(ticket.unit, duplicate: duplicate, bytes: ticket.bytes ?? 0)
            if ticket.all.allSatisfy(state.ledger.isDone(unit:)) {
                state.ledger.markAsset(ticket.asset)
            }

            state.failures[ticket.asset] = nil
            state.lastError = nil
            state.registeredAgain = false
            unitsDone += 1
            record(state) {
                if duplicate { $0.duplicates += 1 } else { $0.uploaded += 1; $0.bytes += ticket.bytes ?? 0 }
            }
            fillMatPhoto(state)
        case 401:
            block(connection: state.connection.id, String(localized: "MatPhoto no longer accepts this device. Please connect it again."))
        case 403, 404, 409:
            // the device was removed in MatPhoto (Konto › Geräte) or its library changed: registered again once, then it stops with what MatPhoto says
            if state.registered != nil && !state.registeredAgain {
                state.registeredAgain = true
                state.device = nil
                state.registered = nil
                fillMatPhoto(state)
            } else {
                deviceError(state, MatAPIError.from(status: http.statusCode, data: data))
            }
        case 400 where BackupLedger.brokeOff(MatAPIError.from(status: http.statusCode, data: data).message):
            // an older MatPhoto says this when the body broke off halfway (iOS paused a large video in the background): sent again later
            note(state, "\(ticket.name): \(MatAPIError.from(status: http.statusCode, data: data).message)")
            later(state)
        case 400, 413, 415:
            // this file cannot go (a kind MatPhoto does not take, too large): the photo is left out, the others go on
            let message = MatAPIError.from(status: http.statusCode, data: data).message
            state.ledger.skip(ticket.asset, reason: "\(ticket.name): \(message)")
            record(state) { $0.failed += 1; $0.errors.append("\(ticket.name): \(message)") }
            fillMatPhoto(state)
        default:
            note(state, "\(ticket.name): \(MatAPIError.from(status: http.statusCode, data: data).message)")
            later(state)
        }

        updateContinued()
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        whenSettled {
            if self.run?.trigger == .session {
                self.end(note: nil)
            }

            guard let completion = self.backgroundCompletion else {
                return
            }

            self.backgroundCompletion = nil
            DispatchQueue.main.async(execute: completion)
        }
    }

    // MARK: - NAS over SMB

    private func startNAS(_ state: TargetState) {
        guard state.nasTask == nil, mayWork, let account = Connections.nas(state.connection) else {
            if Connections.nas(state.connection) == nil {
                state.blocked = String(localized: "The NAS is not set up completely.")
            }
            return
        }

        if wifiOnly(state), let path, path.isExpensive || path.usesInterfaceType(.cellular) {
            state.lastError = String(localized: "Waiting for Wi-Fi.")
            _ = plan(state, busy: [], limit: 0)
            return
        }

        let id = state.target.id
        state.nasTask = Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            await self.nasLoop(id, account: account)
            self.queue.async {
                self.states[id]?.nasTask = nil
                self.states[id]?.current = nil
                self.states[id]?.progress = nil
                self.publish()
                self.checkSettled()
            }
        }
    }

    /// Runs on the queue and hands the answer to an async caller.
    private func onQueue<T>(_ work: @escaping () -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: work()) }
        }
    }

    private struct ExportError: Error {
        let underlying: Error
    }

    /// Backs up onto the NAS one file after the other while there is time.
    private func nasLoop(_ id: String, account: NASAccount) async {
        let nas = NASSession(account: account)
        do {
            try await nas.open()
        } catch {
            await onQueue {
                guard let state = self.states[id] else { return }
                self.nasError(state, NASError.from(error), file: nil)
            }
            return
        }

        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("NAS", isDirectory: true)
        try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)

        loop: while !Task.isCancelled {
            let batch: [Unit] = await onQueue {
                guard let state = self.states[id], self.mayWork, state.blocked == nil else { return [] }
                return self.plan(state, busy: [], limit: 8).0
            }

            if batch.isEmpty {
                break
            }

            for unit in batch {
                let proceed = await onQueue { self.mayWork && self.states[id]?.blocked == nil }
                guard proceed, !Task.isCancelled else { break loop }
                let file = scratch.appendingPathComponent(UUID().uuidString + "-" + unit.name)
                defer { try? FileManager.default.removeItem(at: file) }
                await onQueue {
                    self.states[id]?.current = unit.name
                    self.states[id]?.progress = 0
                    self.publish()
                }

                do {
                    let bytes: Int64
                    do {
                        bytes = try await PhotoExport.write(unit.resource, to: file, date: unit.date)
                    } catch {
                        throw ExportError(underlying: error)
                    }

                    let result = try await nas.put(file, folder: nas.path(unit.folder), name: unit.name) { fraction in
                        self.queue.async {
                            self.states[id]?.progress = fraction
                            self.updateContinued()
                        }
                    }

                    await onQueue {
                        guard let state = self.states[id] else { return }
                        state.ledger.markUnit(unit.key, duplicate: result.duplicate, bytes: bytes)
                        if unit.all.allSatisfy(state.ledger.isDone(unit:)) {
                            state.ledger.markAsset(unit.asset)
                        }

                        state.failures[unit.asset] = nil
                        state.lastError = nil
                        self.unitsDone += 1
                        self.record(state) {
                            if result.duplicate { $0.duplicates += 1 } else { $0.uploaded += 1; $0.bytes += bytes }
                        }
                        self.updateContinued()
                        self.publish()
                    }
                } catch let error as ExportError {
                    await onQueue {
                        guard let state = self.states[id] else { return }
                        self.failed(unit, state, error.underlying.localizedDescription)
                    }
                } catch {
                    let nasError = NASError.from(error)
                    let stop = await onQueue { () -> Bool in
                        guard let state = self.states[id] else { return true }
                        if nasError.stops || nasError.kind == .unreachable {
                            self.nasError(state, nasError, file: unit.name)
                            return true
                        }

                        self.failed(unit, state, nasError.localizedDescription)
                        return false
                    }

                    if stop {
                        break loop
                    }
                }
            }
        }

        await nas.close()
    }

    private func nasError(_ state: TargetState, _ error: NASError, file: String?) {
        let message = file.map { "\($0): \(error.localizedDescription)" } ?? (error.localizedDescription)
        record(state) { $0.errors.append(message) }
        if error.stops {
            state.blocked = error.localizedDescription
        } else {
            note(state, error.localizedDescription)
            later(state)
        }

        publish()
    }

    // MARK: - runs

    private func begin(_ trigger: BackupTrigger) {
        if let run, run.ended == nil {
            // one run at a time: a continued run is replaced by nothing, a wake of the session joins whatever runs (`BackupWindows.begins`)
            if !BackupWindows.begins(trigger, open: run.trigger) {
                return
            }

            end(note: nil)
        }

        let run = BackupRun(id: UUID().uuidString, trigger: trigger, started: Date())
        self.run = run
        if trigger.isBackground {
            // kept at once: a run iOS ends without a word still shows that it started
            BackupHistory.shared.keep(run)
        }

        publish()
    }

    private func record(_ state: TargetState, _ change: (inout BackupRun.Result) -> Void) {
        if run == nil {
            begin(foreground ? .app : .session)
        }

        guard var run else { return }
        var result = run.results[state.target.id] ?? BackupRun.Result()
        let before = result
        change(&result)
        // the numbers per day (the bars of the history): what this change added
        BackupStats.shared.add(uploaded: result.uploaded - before.uploaded, bytes: result.bytes - before.bytes,
                               duplicates: result.duplicates - before.duplicates, failed: result.failed - before.failed,
                               background: !foreground, target: state.target.id)
        statsVersion += 1
        run.results[state.target.id] = result
        self.run = run
        BackupHistory.shared.keep(run)
    }

    private func end(note: String?) {
        guard var run, run.ended == nil else { return }
        run.ended = Date()
        run.note = note
        run.pending = states.values.map(\.pending).max()
        self.run = nil
        if run.trigger.isBackground || run.didSomething || note != nil {
            BackupHistory.shared.keep(run)
        }

        if run.trigger.isBackground, run.uploaded > 0, BackupTargets.notify {
            Self.notify(run)
        }

        publish()
    }

    private static func notify(_ run: BackupRun) {
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Backup in the background")
        content.body = run.uploaded == 1
            ? String(localized: "1 photo backed up.")
            : String(localized: "\(run.uploaded) photos backed up.")
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "backup-\(run.id)", content: content, trigger: nil))
    }

    /// A run of the app ends once there is nothing left to do while it is open.
    private func checkSettled() {
        guard let run, run.trigger == .app || run.trigger == .manual else { return }
        let busy = states.values.contains { !$0.preparing.isEmpty || !$0.inFlight.isEmpty || $0.nasTask != nil || $0.registering || $0.checkingKnown || ($0.pending > 0 && $0.blocked == nil && $0.retryAt == nil) }
        if !busy {
            end(note: nil)
        }
    }

    /// Calls `done` once nothing is read, sent by the app itself or to the NAS any more (or the deadline is reached); with `waitForUploads` also once
    /// nothing is pending. Quiet for two seconds first: between a finished upload and the next one read nothing is busy for a moment.
    private func whenSettled(waitForUploads: Bool = false, quietSince: Date? = nil, _ done: @escaping () -> Void) {
        let working = states.values.contains { !$0.preparing.isEmpty || !$0.direct.isEmpty || $0.nasTask != nil || $0.registering || $0.checkingKnown }
        let waiting = waitForUploads && states.values.contains { ($0.pending > 0 || $0.queued > 0) && $0.blocked == nil }
        let timeLeft = deadline.map { $0 > Date() } ?? true
        guard timeLeft && !stopping else {
            done()
            return
        }

        if working || waiting {
            queue.asyncAfter(deadline: .now() + 1) { self.whenSettled(waitForUploads: waitForUploads, done) }
        } else if let quietSince, Date().timeIntervalSince(quietSince) >= 2 {
            done()
        } else {
            queue.asyncAfter(deadline: .now() + 1) { self.whenSettled(waitForUploads: waitForUploads, quietSince: quietSince ?? Date(), done) }
        }
    }

    // MARK: - PHPhotoLibraryChangeObserver

    func photoLibraryDidChange(_ changeInstance: PHChange) {
        queue.async {
            // a burst of new photos: one look after a few seconds
            guard !self.refillPending else { return }
            self.refillPending = true
            self.queue.asyncAfter(deadline: .now() + 3) {
                self.refillPending = false
                self.go()
            }
        }
    }

    // MARK: - pieces

    private func observe() {
        guard !observing, Self.allowed else {
            return
        }

        observing = true
        PHPhotoLibrary.shared().register(self)
    }

    /// A file that could not be read or sent: again later, the photo given up on after three tries.
    private func failed(_ unit: Unit, _ state: TargetState, _ message: String) {
        state.failures[unit.asset, default: 0] += 1
        record(state) { $0.failed += 1; $0.errors.append("\(unit.name): \(message)") }
        if state.failures[unit.asset, default: 0] >= 3 {
            state.ledger.skip(unit.asset, reason: "\(unit.name): \(message)")
        } else {
            note(state, "\(unit.name): \(message)")
        }
    }

    private func block(connection: String, _ message: String) {
        for state in states.values where state.connection.id == connection {
            state.blocked = message
            record(state) { $0.errors.append(message) }
        }

        publish()
    }

    /// Tries a target again in a minute (no network, the server busy).
    private func later(_ state: TargetState, _ seconds: Double = 60) {
        guard state.retryAt == nil else {
            return
        }

        state.retryAt = Date().addingTimeInterval(seconds)
        queue.asyncAfter(deadline: .now() + seconds) {
            state.retryAt = nil
            self.go()
        }
    }

    private func note(_ state: TargetState, _ message: String) {
        state.lastError = message
        publish()
    }

    private func publish() {
        var targets: [String: TargetStatus] = [:]
        for (id, state) in states {
            let numbers = state.ledger.numbers
            targets[id] = TargetStatus(pending: state.pending, running: state.preparing.count + state.queued + (state.nasTask == nil ? 0 : 1),
                                       current: state.current, progress: state.progress, blocked: state.blocked, lastError: state.lastError,
                                       uploaded: numbers.uploaded, duplicates: numbers.duplicates, bytes: numbers.bytes, lastSuccess: numbers.lastSuccess,
                                       done: state.ledger.doneAssets, skipped: Array(state.ledger.skipped.values).sorted(), device: state.device,
                                       handed: state.queued, direct: state.direct.count)
        }

        let run = run
        let history = BackupHistory.shared.all
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        let counted = states.values.filter { $0.counted != .distantPast && $0.blocked == nil }
        let estimate = counted.isEmpty ? nil : BackupEstimate.make(
            targets: counted.map { state in
                let numbers = state.ledger.numbers
                return (state.pending, state.ledger.doneAssets, numbers.uploaded, numbers.duplicates, numbers.bytes)
            },
            live: BackupStats.shared.speed(), runs: history)
        #if DEBUG
        // the screenshots: a backup under way (MATPHOTO_DEMO_STATS=1)
        let shownEstimate = ProcessInfo.processInfo.environment["MATPHOTO_DEMO_STATS"] == "1"
            ? BackupEstimate(pending: 1_284, done: 13_736, bytesLeft: 4_310_000_000, speed: 6_300_000, live: true) : estimate
        let working = ProcessInfo.processInfo.environment["MATPHOTO_DEMO_STATS"] == "1"
        #else
        let shownEstimate = estimate
        let working = false
        #endif
        let statsVersion = statsVersion
        let offline = path.map { $0.status != .satisfied } ?? false
        let continuedRunning = !windows.showsLiveActivity
        let expensive = path.map { $0.isExpensive || $0.usesInterfaceType(.cellular) } ?? false
        // the widget: every target in the order of the settings
        let order = BackupTargets.all().map(\.id)
        let widgetTargets = states.values.sorted { (order.firstIndex(of: $0.target.id) ?? .max) < (order.firstIndex(of: $1.target.id) ?? .max) }.map { state in
            let shown = targets[state.target.id] ?? TargetStatus()
            return BackupSummary.Target(id: state.target.id, name: state.connection.name, nas: state.connection.kind == .nas,
                                        pending: state.counted == .distantPast ? nil : state.pending, done: shown.done, running: shown.running,
                                        lastSuccess: shown.lastSuccess, blocked: state.blocked, error: state.lastError, waiting: state.device?.counts.waiting)
        }
        BackupWidgetFeed.shared.update(BackupSummary(updated: Date(), allowed: status == .authorized || status == .limited, targets: widgetTargets))
        Task { @MainActor in
            let shown = BackupStatus.shared
            shown.authorization = status
            shown.targets = targets
            shown.run = run
            shown.history = history
            shown.estimate = shownEstimate
            shown.demoWorking = working
            shown.statsVersion = statsVersion
            shown.offline = offline
            shown.continuedRunning = continuedRunning
            shown.expensiveNetwork = expensive
            BackupLiveActivity.shared.refresh(shown)
        }
    }

    static func fetchOptions(_ target: BackupTarget) -> PHFetchOptions {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        let image = NSNumber(value: PHAssetMediaType.image.rawValue)
        let video = NSNumber(value: PHAssetMediaType.video.rawValue)
        var predicates = [target.includeVideos
            ? NSPredicate(format: "mediaType == %@ OR mediaType == %@", image, video)
            : NSPredicate(format: "mediaType == %@", image)]
        if !target.includeScreenshots {
            predicates.append(NSPredicate(format: "(mediaSubtypes & %d) == 0", Int(PHAssetMediaSubtype.photoScreenshot.rawValue)))
        }

        if let since = target.since {
            predicates.append(NSPredicate(format: "creationDate >= %@", since as NSDate))
        }

        options.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
        return options
    }

    /// Every photo of a target, newest first: all of the iPhone, or those of the albums chosen (a photo in two of them once).
    /// Every photo of the target, newest first, until `body` answers false; each in a pool of its own (a library of tens of thousands of photos would
    /// keep every PHAsset until the end).
    /// What this iPhone never backs up (`NotBackedUp`: albums and single photos) is left out for every target.
    static func forEachAsset(of target: BackupTarget, _ body: (PHAsset) -> Bool) {
        let options = fetchOptions(target)
        let never = NotBackedUp.load().assetIDs()
        guard !target.albums.isEmpty else {
            let result = PHAsset.fetchAssets(with: options)
            for index in 0..<result.count {
                let more = autoreleasepool {
                    let asset = result.object(at: index)
                    return never.contains(asset.localIdentifier) ? true : body(asset)
                }
                if !more {
                    return
                }
            }

            return
        }

        var seen: Set<String> = []
        var assets: [PHAsset] = []
        PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: target.albums, options: nil).enumerateObjects { collection, _, _ in
            PHAsset.fetchAssets(in: collection, options: options).enumerateObjects { asset, _, _ in
                if !never.contains(asset.localIdentifier), seen.insert(asset.localIdentifier).inserted {
                    assets.append(asset)
                }
            }
        }

        assets.sort { ($0.creationDate ?? .distantPast) > ($1.creationDate ?? .distantPast) }
        for asset in assets {
            let more = autoreleasepool { body(asset) }
            if !more {
                return
            }
        }
    }

    /// The files of a photo as MatPhoto's backup names them (`photo`, `pairedVideo`, `video`), without reading its resources (as `resources(of:)` picks them).
    static func resourceKinds(of asset: PHAsset) -> [String] {
        switch asset.mediaType {
        case .image:
            return asset.mediaSubtypes.contains(.photoLive) ? ["photo", "pairedVideo"] : ["photo"]
        case .video:
            return ["video"]
        default:
            return []
        }
    }

    static func resourceKind(of resource: PHAssetResource) -> String {
        switch resource.type {
        case .video, .fullSizeVideo:
            return "video"
        case .pairedVideo, .fullSizePairedVideo:
            return "pairedVideo"
        default:
            return "photo"
        }
    }

    /// The originals of a photo: the picture (and the video of a Live Photo) or the video – never the edits of the Photos app.
    static func resources(of asset: PHAsset) -> [PHAssetResource] {
        let all = PHAssetResource.assetResources(for: asset)
        var picked: [PHAssetResource] = []
        switch asset.mediaType {
        case .image:
            if let photo = all.first(where: { $0.type == .photo }) ?? all.first(where: { $0.type == .fullSizePhoto }) {
                picked.append(photo)
            }

            if asset.mediaSubtypes.contains(.photoLive),
               let video = all.first(where: { $0.type == .pairedVideo }) ?? all.first(where: { $0.type == .fullSizePairedVideo }) {
                picked.append(video)
            }
        case .video:
            if let video = all.first(where: { $0.type == .video }) ?? all.first(where: { $0.type == .fullSizeVideo }) {
                picked.append(video)
            }
        default:
            break
        }

        return picked
    }

    static func unitKey(_ asset: String, _ resource: PHAssetResource) -> String {
        "\(asset)|\(resource.type.rawValue)"
    }
}

/// Writes the original of a photo into a file (PhotoKit streams it there: a large video is never in memory), with the time it was taken.
enum PhotoExport {
    static func write(_ resource: PHAssetResource, to file: URL, date: Date?) async throws -> Int64 {
        try? FileManager.default.removeItem(at: file)
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            PHAssetResourceManager.default().writeData(for: resource, toFile: file, options: options) { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            }
        }

        if let date {
            // the NAS takes the times of the file (MatPhoto and ThixPhoto read the date of a photo without EXIF from it)
            try? FileManager.default.setAttributes([.modificationDate: date, .creationDate: date], ofItemAtPath: file.path)
        }

        let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value ?? 0
        return size
    }
}

extension ISO8601DateFormatter {
    /// `2026-12-07T22:45:10+01:00`: the time in the zone of the iPhone with its offset (MatPhoto keeps the wall clock of the camera).
    static let withZone: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = .current
        return formatter
    }()
}

/// A value changed from the callbacks of PhotoKit (they come one after the other).
final class Box<Value>: @unchecked Sendable {
    var value: Value

    init(_ value: Value) {
        self.value = value
    }
}

/// The background tasks of the backup: a short time now and then (refresh), minutes when the iPhone is idle (processing), and "Back up now" going on after
/// the app was left (continued, iOS 26 and later).
enum BackupScheduler {
    static let refresh = "info.schmoldt.matphoto.backup.refresh"
    static let processing = "info.schmoldt.matphoto.backup.processing"
    static let continuedPrefix = "info.schmoldt.matphoto.backup.continued."

    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: refresh, using: nil) { task in
            handle(task, trigger: .refresh, seconds: 25)
        }

        BGTaskScheduler.shared.register(forTaskWithIdentifier: processing, using: nil) { task in
            // the time of a processing task is not said: the system ends it through the expiration handler
            handle(task, trigger: .processing, seconds: 60 * 60)
        }
    }

    /// Asks iOS for the next background tasks as the schedule says (`BackupSchedule`): the long one ("not before" the next start; at the charger when
    /// `onlyCharging` – iOS runs such a task far more surely, at night, the iPhone idle) and the short refresh as the fallback; none when it is off or
    /// nothing is switched on. iOS decides the moment.
    static func schedule(pending: Bool = true) {
        let plan = BackupSchedule.current
        let now = Date()
        guard BackupTargets.all().contains(where: \.enabled), let start = plan.nextStart(after: now, pending: pending) else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: refresh)
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: processing)
            return
        }

        let soon = BGAppRefreshTaskRequest(identifier: refresh)
        soon.earliestBeginDate = max(start, now.addingTimeInterval(15 * 60))
        try? BGTaskScheduler.shared.submit(soon)

        let long = BGProcessingTaskRequest(identifier: processing)
        long.requiresNetworkConnectivity = true
        long.requiresExternalPower = plan.onlyCharging
        long.earliestBeginDate = start
        try? BGTaskScheduler.shared.submit(long)
    }

    /// What iOS has planned now (the schedule page): the earliest moment of the long task and of the short one.
    static func planned() async -> (long: Date?, short: Date?) {
        let requests = await BGTaskScheduler.shared.pendingTaskRequests()
        return (requests.first { $0.identifier == processing }?.earliestBeginDate, requests.first { $0.identifier == refresh }?.earliestBeginDate)
    }

    /// "Back up now" as a continued task of the system (iOS 26): false where there is none or the system refuses it now (then the app backs up while open).
    static func submitContinued() -> Bool {
        guard #available(iOS 26.0, *) else {
            return false
        }

        let identifier = continuedPrefix + UUID().uuidString.prefix(8).lowercased()
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: nil) { task in
            guard let task = task as? BGContinuedProcessingTask else {
                task.setTaskCompleted(success: false)
                return
            }

            BackupService.shared.runContinued(task)
        }

        guard registered else {
            return false
        }

        let request = BGContinuedProcessingTaskRequest(identifier: identifier, title: String(localized: "Backing up photos"),
                                                       subtitle: String(localized: "MatPhoto keeps going in the background."))
        request.strategy = .fail
        do {
            try BGTaskScheduler.shared.submit(request)
            return true
        } catch {
            return false
        }
    }

    private static func handle(_ task: BGTask, trigger: BackupTrigger, seconds: TimeInterval) {
        schedule()
        // the short task follows the schedule itself (the long one asked iOS for the charger): not at the charger, or outside the night = nothing
        if trigger == .refresh {
            let charging = DispatchQueue.main.sync {
                UIDevice.current.isBatteryMonitoringEnabled = true
                return UIDevice.current.batteryState == .charging || UIDevice.current.batteryState == .full
            }

            guard BackupSchedule.current.allowsShortRun(at: Date(), charging: charging) else {
                task.setTaskCompleted(success: true)
                return
            }
        }

        let finished = Box(false)
        let lock = NSLock()
        let complete: (Bool) -> Void = { success in
            lock.lock()
            defer { lock.unlock() }
            guard !finished.value else { return }
            finished.value = true
            task.setTaskCompleted(success: success)
        }

        task.expirationHandler = {
            // the uploads the app sends itself go into the session of the system first
            BackupService.shared.expire(trigger) { complete(false) }
        }

        BackupService.shared.runInBackground(trigger, seconds: seconds) { complete(true) }
    }
}
