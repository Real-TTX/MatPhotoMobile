import BackgroundTasks
import Foundation
import MatKit
import Network
import Observation
import Photos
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

    func status(_ target: String) -> TargetStatus {
        targets[target] ?? TargetStatus()
    }

    var pending: Int { targets.values.map(\.pending).max() ?? 0 }
    var isWorking: Bool { targets.values.contains { $0.running > 0 } }
}

/// The backup of the camera roll to every target switched on: every photo and video (a Live Photo with its video, under the names the camera gave them, so
/// MatPhoto pairs them) goes into the album or folder the person chose.
///
/// - **MatPhoto** through a background `URLSession`: while the app is open it prepares many uploads ahead (`aheadFiles`, `aheadBytes`), which the system
///   uploads on its own after the app was left; every finished upload wakes the app for a moment to prepare the next ones. MatPhoto answers a photo it has
///   already with that photo (nothing is written), which counts as done.
/// - **NAS** over SMB while the app runs: open, in the time iOS gives it in the background (refresh, processing) and in "Back up now", which goes on after the
///   app was left as a continued task of the system (iOS 26 and later, with its progress shown by iOS).
///
/// Every run – why it started (`BackupTrigger`), when, what it did – goes into `BackupHistory`, so the person sees whether the backup runs in the background.
final class BackupService: NSObject, URLSessionDataDelegate, PHPhotoLibraryChangeObserver, @unchecked Sendable {
    static let shared = BackupService()
    static let sessionIdentifier = "info.schmoldt.matphoto.backup"

    /// Files read from the photo library at the same time; uploads at the same time per server.
    static let parallel = 3
    /// What the app prepares for the upload session of the system while it is open (the system uploads it after the app was left).
    static let aheadFiles = 60
    static let aheadBytes: Int64 = 1_500_000_000
    /// Below this much free space on the iPhone nothing is prepared ahead.
    static let keepFree: Int64 = 2_000_000_000

    // everything below is touched on `queue` only (the session delivers its events there too)
    private let queue = DispatchQueue(label: "info.schmoldt.matphoto.backup", qos: .utility)
    private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
        configuration.sessionSendsLaunchEvents = true
        configuration.isDiscretionary = false
        configuration.httpMaximumConnectionsPerHost = Self.parallel
        configuration.timeoutIntervalForResource = 7 * 24 * 60 * 60
        let delegateQueue = OperationQueue()
        delegateQueue.maxConcurrentOperationCount = 1
        delegateQueue.underlyingQueue = queue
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
        /// MatPhoto: the units being read now, and how many uploads wait in the session.
        var preparing: Set<String> = []
        /// The units handed to the upload session and not answered yet. Kept here (not read from the session each time: its list comes late, and a unit
        /// between being read and being handed over would be planned twice); the tasks of an earlier start of the app are taken over once.
        var inFlight: Set<String> = []
        var adoptedSession = false
        var queued: Int { inFlight.count }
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
    private var responses: [Int: Data] = [:]
    private var observing = false
    private var refillPending = false
    private var backgroundCompletion: (() -> Void)?

    /// The time the backup has: the app open, a background task until `deadline`, a continued task of the system.
    private var foreground = false
    private var deadline: Date?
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
    static var outbox: URL {
        let url = AppGroup.container.appendingPathComponent("Outbox", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: - what the app calls

    /// The app came to the front: a run of the app starts, every target goes on.
    func appBecameActive() {
        #if DEBUG
        if simulating != nil { return }
        #endif
        queue.async {
            self.foreground = true
            self.stopping = false
            _ = self.session
            self.observe()
            self.begin(.app)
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
            self.foreground = false
            guard self.continued == nil else {
                done()
                return
            }

            let leaving = self.deadline == nil
            if leaving {
                self.deadline = Date().addingTimeInterval(25)
            }

            self.go()
            self.whenSettled {
                if leaving {
                    self.deadline = nil
                    if self.run?.trigger == .app || self.run?.trigger == .manual {
                        self.end(note: nil)
                    }
                }

                done()
            }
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
        }
    }

    /// "Back up now": a continued task of the system where there is one (iOS 26: it goes on after the app was left, with its progress shown by iOS),
    /// else a run while the app is open.
    func backUpNow() {
        if BackupScheduler.submitContinued() {
            return
        }

        queue.async {
            self.begin(.manual)
            for state in self.states.values {
                state.blocked = nil
                state.retryAt = nil
            }

            self.go()
        }
    }

    /// Stops the uploads of a target (switched off, removed) or of all targets (signing out of everything).
    func stop(target id: String? = nil) {
        queue.async {
            self.session.getAllTasks { tasks in
                for task in tasks where id == nil || Ticket.decode(task.taskDescription)?.target == id {
                    task.cancel()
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

    /// A background task of the system (refresh, processing): works until `seconds` are over or nothing is left, then calls `done`.
    func runInBackground(_ trigger: BackupTrigger, seconds: TimeInterval, _ done: @escaping () -> Void) {
        queue.async {
            self.deadline = Date().addingTimeInterval(seconds)
            self.stopping = false
            _ = self.session
            self.begin(trigger)
            for state in self.states.values {
                state.retryAt = nil
            }

            self.go()
            self.whenSettled {
                self.end(note: nil)
                self.deadline = nil
                done()
            }
        }
    }

    /// The time iOS gave is over: the NAS stops after the file going now, the run is kept with the reason.
    func expire() {
        queue.async {
            self.stopping = true
            self.deadline = Date()
            for state in self.states.values {
                state.nasTask?.cancel()
            }

            self.end(note: String(localized: "iOS ended the time it gave the backup."))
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
                    self.stopping = true
                    for state in self.states.values {
                        state.nasTask?.cancel()
                    }

                    self.end(note: String(localized: "iOS ended the time it gave the backup."))
                    self.continued = nil
                    task.setTaskCompleted(success: false)
                }
            }

            self.go()
            self.updateContinued()
            self.whenSettled(waitForUploads: true) {
                guard self.continued === task else { return }
                self.end(note: nil)
                self.continued = nil
                task.setTaskCompleted(success: true)
            }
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
        return foreground || continued != nil || (deadline.map { $0.timeIntervalSinceNow > 5 } ?? false)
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
        let album: String
        let date: Date?
        let name: String
    }

    /// The next files of a target (newest photos first) and how many photos are still to do there.
    private func plan(_ state: TargetState, busy: Set<String>, limit: Int) -> ([Unit], Int) {
        let target = state.target
        let ledger = state.ledger
        let result = PHAsset.fetchAssets(with: Self.fetchOptions(target))
        var units: [Unit] = []
        var pending = 0
        result.enumerateObjects { asset, _, _ in
            let id = asset.localIdentifier
            if ledger.isDone(asset: id) || ledger.isSkipped(id) {
                return
            }

            pending += 1
            guard units.count < limit else {
                return
            }

            let resources = Self.resources(of: asset)
            guard !resources.isEmpty else {
                ledger.skip(id, reason: String(localized: "A photo without a file"))
                return
            }

            let keys = resources.map { Self.unitKey(id, $0) }
            var finished = true
            for (resource, key) in zip(resources, keys) where !ledger.isDone(unit: key) {
                finished = false
                guard !busy.contains(key), units.count < limit else {
                    continue
                }

                units.append(Unit(key: key, asset: id, all: keys, resource: resource, album: target.albumPath(for: asset.creationDate), date: asset.creationDate,
                                  name: resource.originalFilename))
            }

            if finished {
                ledger.markAsset(id)
                pending -= 1
            }
        }

        state.pending = pending
        return (units, pending)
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

    /// How many more uploads may be prepared for a target now: many while the app is open (the session uploads them after it was left), a few in the
    /// background, never more than `parallel` read at once.
    private func room(_ state: TargetState) -> Int {
        let inFlight = state.queued + state.preparing.count
        let ahead: Int
        if foreground || continued != nil {
            let free = (try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
                .volumeAvailableCapacityForImportantUsage ?? 0
            ahead = free > Self.keepFree && Self.outboxBytes() < Self.aheadBytes ? Self.aheadFiles : Self.parallel
        } else if deadline != nil {
            ahead = Self.parallel + 3
        } else {
            // woken by the session: enough to keep it going until the next wake
            ahead = Self.parallel
        }

        return max(0, min(ahead - inFlight, Self.parallel - state.preparing.count))
    }

    private static func outboxBytes() -> Int64 {
        let files = (try? FileManager.default.contentsOfDirectory(at: outbox, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    private func fillMatPhoto(_ state: TargetState) {
        guard let account = Connections.account(state.connection), let library = state.target.library else {
            state.blocked = String(localized: "MatPhoto no longer accepts this device. Please connect it again.")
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
                    self.prepare(unit, state, account: account, library: library)
                }

                self.publish()
                self.checkSettled()
            }
        }
    }

    /// Reads the file of the photo into the body of an upload (in pieces: a large video is never twice in memory) and hands it to the session.
    private func prepare(_ unit: Unit, _ state: TargetState, account: Account, library: String) {
        state.preparing.insert(unit.key)
        let body = Self.outbox.appendingPathComponent(UUID().uuidString + ".upload")
        let multipart = MultipartBody()
        let writer: MultipartBody.Writer
        do {
            let fields: [(name: String, value: String)] = [("albumPath", unit.album)]
                + (unit.date.map { [("modified", ISO8601DateFormatter().string(from: $0))] } ?? [])
            writer = try MultipartBody.Writer(multipart, output: body, fields: fields, fileField: "file", fileName: unit.name,
                                              mimeType: UploadBody.mimeType(of: unit.name))
        } catch {
            state.preparing.remove(unit.key)
            note(state, error.localizedDescription)
            later(state)
            return
        }

        let failed = Box<Error?>(nil)
        let size = Box<Int64>(0)
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        PHAssetResourceManager.default().requestData(for: unit.resource, options: options, dataReceivedHandler: { data in
            guard failed.value == nil else { return }
            do {
                try writer.append(data)
                size.value += Int64(data.count)
            } catch {
                failed.value = error
            }
        }, completionHandler: { error in
            self.queue.async {
                state.preparing.remove(unit.key)
                if let error = error ?? failed.value {
                    writer.cancel()
                    self.failed(unit, state, error.localizedDescription)
                    self.go()
                    return
                }

                do {
                    try writer.finish()
                } catch {
                    writer.cancel()
                    self.note(state, error.localizedDescription)
                    self.later(state)
                    return
                }

                var request = account.api.upload(library, contentType: multipart.contentType)
                request.allowsCellularAccess = !state.target.wifiOnly
                request.allowsExpensiveNetworkAccess = !state.target.wifiOnly
                request.allowsConstrainedNetworkAccess = !state.target.wifiOnly
                let task = self.session.uploadTask(with: request, fromFile: body)
                task.taskDescription = Ticket(target: state.target.id, unit: unit.key, asset: unit.asset, all: unit.all, body: body.lastPathComponent,
                                              name: unit.name, bytes: size.value).encoded
                task.resume()
                state.inFlight.insert(unit.key)
                self.fillMatPhoto(state)
            }
        })
    }

    // MARK: URLSessionDataDelegate

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        // the answer is a small JSON; the size is bounded for safety
        var buffer = responses[dataTask.taskIdentifier] ?? Data()
        if buffer.count < 64 * 1024 {
            buffer.append(data)
        }
        responses[dataTask.taskIdentifier] = buffer
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let data = responses.removeValue(forKey: task.taskIdentifier) ?? Data()
        guard let ticket = Ticket.decode(task.taskDescription) else {
            return
        }

        try? FileManager.default.removeItem(at: Self.outbox.appendingPathComponent(ticket.body))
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
            let duplicate = UploadBody.isDuplicate(http)
            state.ledger.markUnit(ticket.unit, duplicate: duplicate, bytes: ticket.bytes ?? 0)
            if ticket.all.allSatisfy(state.ledger.isDone(unit:)) {
                state.ledger.markAsset(ticket.asset)
            }

            state.failures[ticket.asset] = nil
            state.lastError = nil
            unitsDone += 1
            record(state) {
                if duplicate { $0.duplicates += 1 } else { $0.uploaded += 1; $0.bytes += ticket.bytes ?? 0 }
            }
            fillMatPhoto(state)
        case 401:
            block(connection: state.connection.id, String(localized: "MatPhoto no longer accepts this device. Please connect it again."))
        case 403, 404:
            state.blocked = http.statusCode == 403
                ? String(localized: "Your account may not add photos to this library.")
                : String(localized: "The library is gone or you may no longer see it.")
            record(state) { $0.errors.append(state.blocked ?? "") }
            publish()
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

        if state.target.wifiOnly, let path, path.isExpensive || path.usesInterfaceType(.cellular) {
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

                    let result = try await nas.put(file, folder: nas.path(unit.album), name: unit.name) { fraction in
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
            if run.trigger == trigger || (run.trigger == .app && trigger == .app) {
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
        change(&result)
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
        let busy = states.values.contains { !$0.preparing.isEmpty || !$0.inFlight.isEmpty || $0.nasTask != nil || ($0.pending > 0 && $0.blocked == nil && $0.retryAt == nil) }
        if !busy {
            end(note: nil)
        }
    }

    /// Calls `done` once nothing is read or sent to the NAS any more (or the deadline is reached); with `waitForUploads` also once nothing is pending.
    private func whenSettled(waitForUploads: Bool = false, _ done: @escaping () -> Void) {
        let working = states.values.contains { !$0.preparing.isEmpty || $0.nasTask != nil }
        let waiting = waitForUploads && states.values.contains { ($0.pending > 0 || $0.queued > 0) && $0.blocked == nil }
        let timeLeft = deadline.map { $0 > Date() } ?? true
        if (working || waiting) && timeLeft && !stopping {
            queue.asyncAfter(deadline: .now() + 1) { self.whenSettled(waitForUploads: waitForUploads, done) }
            return
        }

        done()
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
                                       done: state.ledger.doneAssets, skipped: Array(state.ledger.skipped.values).sorted())
        }

        let run = run
        let history = BackupHistory.shared.all
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        Task { @MainActor in
            let shown = BackupStatus.shared
            shown.authorization = status
            shown.targets = targets
            shown.run = run
            shown.history = history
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
        if let since = target.since {
            predicates.append(NSPredicate(format: "creationDate >= %@", since as NSDate))
        }

        options.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
        return options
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
            handle(task, trigger: .processing, seconds: 30 * 60)
        }
    }

    static func schedule() {
        guard BackupTargets.all().contains(where: \.enabled) else {
            return
        }

        let soon = BGAppRefreshTaskRequest(identifier: refresh)
        soon.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(soon)

        let night = BGProcessingTaskRequest(identifier: processing)
        night.requiresNetworkConnectivity = true
        night.requiresExternalPower = false
        night.earliestBeginDate = Date(timeIntervalSinceNow: 30 * 60)
        try? BGTaskScheduler.shared.submit(night)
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
            BackupService.shared.expire()
            complete(false)
        }

        BackupService.shared.runInBackground(trigger, seconds: seconds) { complete(true) }
    }
}
