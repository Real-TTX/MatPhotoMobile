import BackgroundTasks
import Foundation
import MatKit
import Observation
import Photos

/// What the backup view shows.
@MainActor
@Observable
final class BackupStatus {
    static let shared = BackupStatus()

    var authorization = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    /// Photos and videos of the iPhone not backed up yet.
    var pending = 0
    /// Files being read or uploaded now.
    var running = 0
    var uploaded = 0
    var duplicates = 0
    var lastSuccess: Date?
    var current: String?
    /// Why the backup stopped until the person does something (signed out, no right to write).
    var blocked: String?
    /// The last error it will try again after.
    var lastError: String?
    /// The photos given up on, with the reason.
    var skipped: [String] = []
}

/// The backup of the camera roll: every photo and video (a Live Photo with its video, under the names the camera gave them, so MatPhoto pairs them) is
/// uploaded into the album the person chose, a few at a time, through a background URLSession – the uploads go on while the app is suspended, and the
/// system wakes it to start the next ones. What is done is kept per server and library (`BackupLedger`); MatPhoto answers a photo it has already with that
/// photo (nothing is written), which counts as done.
final class BackupService: NSObject, URLSessionDataDelegate, PHPhotoLibraryChangeObserver, @unchecked Sendable {
    static let shared = BackupService()
    static let sessionIdentifier = "info.schmoldt.matphoto.backup"

    /// Files read or uploaded at the same time.
    static let parallel = 3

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

    private var responses: [Int: Data] = [:]
    private var preparing: Set<String> = []
    private var failures: [String: Int] = [:]
    private var ledger: BackupLedger?
    private var ledgerKey = ""
    private var observing = false
    private var blocked: String?
    private var lastError: String?
    private var retryAt: Date?
    private var refillPending = false
    private var backgroundCompletion: (() -> Void)?

    /// The files waiting to be uploaded (in the app group: the extension of a later version may share it).
    static var outbox: URL {
        let url = AppGroup.container.appendingPathComponent("Outbox", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: - what the app calls

    /// Starts or continues the backup (start of the app, back in front, a setting changed, "Back up now"); forgets a stop of an earlier error.
    func resume() {
        queue.async {
            self.blocked = nil
            self.retryAt = nil
            self.failures = [:]
            _ = self.session
            self.observe()
            self.fill()
        }
    }

    /// Stops every upload (signing out, the backup switched off).
    func stop() {
        queue.async {
            self.session.getAllTasks { tasks in
                tasks.forEach { $0.cancel() }
            }
            self.publish(nil, pending: 0, running: 0)
        }
    }

    /// The system woke the app for events of the upload session: they come to the delegate, then the handler is called.
    func handleBackgroundEvents(_ completion: @escaping () -> Void) {
        queue.async {
            self.backgroundCompletion = completion
            _ = self.session
        }
    }

    /// A background task of the system: start what is waiting, call `done` once the next uploads are handed to the session (they go on without the app).
    func runInBackground(_ done: @escaping () -> Void) {
        queue.async {
            self.blocked = nil
            self.retryAt = nil
            _ = self.session
            self.fill()
            self.whenPrepared(deadline: Date().addingTimeInterval(25), done)
        }
    }

    // MARK: - the work

    private struct Context {
        let account: Account
        let settings: BackupSettings
        let library: String
        let ledger: BackupLedger
    }

    private struct Unit {
        let key: String
        let asset: String
        let all: [String]
        let resource: PHAssetResource
        let album: String
        let date: Date?
        let name: String
    }

    /// What an upload task carries (its taskDescription survives a new start of the app).
    private struct Ticket: Codable {
        let unit: String
        let asset: String
        let all: [String]
        let body: String
        let name: String

        var encoded: String {
            (try? JSONEncoder().encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        }

        static func decode(_ text: String?) -> Ticket? {
            text.flatMap { try? JSONDecoder().decode(Ticket.self, from: Data($0.utf8)) }
        }
    }

    private func context() -> Context? {
        let settings = BackupSettings.load()
        guard settings.enabled, let library = settings.library, let account = Account.load() else {
            return nil
        }

        let key = account.server.absoluteString + "|" + library
        if key != ledgerKey || ledger == nil {
            ledger = BackupLedger(server: account.server, library: library)
            ledgerKey = key
        }

        return Context(account: account, settings: settings, library: library, ledger: ledger!)
    }

    private static var allowed: Bool {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        return status == .authorized || status == .limited
    }

    /// Hands as many files to the session as there are free places.
    private func fill() {
        guard Self.allowed, let context = context() else {
            publish(nil, pending: 0, running: 0)
            return
        }

        if blocked != nil {
            publish(context, pending: nil, running: preparing.count)
            return
        }

        if let retryAt, retryAt > Date() {
            publish(context, pending: nil, running: preparing.count)
            return
        }

        session.getAllTasks { tasks in
            self.queue.async {
                let active = tasks.filter { $0.state == .running || $0.state == .suspended }
                let busy = Set(active.compactMap { Ticket.decode($0.taskDescription)?.unit }).union(self.preparing)
                let free = max(0, Self.parallel - active.count - self.preparing.count)
                let (units, pending) = self.plan(context, busy: busy, limit: free)
                for unit in units {
                    self.prepare(unit, context)
                }

                self.publish(context, pending: pending, running: active.count + self.preparing.count)
            }
        }
    }

    /// The next files to upload (newest photos first) and how many photos are still to do.
    private func plan(_ context: Context, busy: Set<String>, limit: Int) -> ([Unit], Int) {
        let result = PHAsset.fetchAssets(with: Self.fetchOptions(context.settings))
        var units: [Unit] = []
        var pending = 0
        result.enumerateObjects { asset, _, _ in
            let id = asset.localIdentifier
            if context.ledger.isDone(asset: id) || context.ledger.skipped[id] != nil {
                return
            }

            pending += 1
            guard units.count < limit else {
                return
            }

            let resources = Self.resources(of: asset)
            guard !resources.isEmpty else {
                context.ledger.skip(id, reason: String(localized: "A photo without a file"))
                return
            }

            let keys = resources.map { Self.unitKey(id, $0) }
            var finished = true
            for (resource, key) in zip(resources, keys) where !context.ledger.isDone(unit: key) {
                finished = false
                guard !busy.contains(key), units.count < limit else {
                    continue
                }

                let album = UploadBody.albumPath(base: context.settings.album, monthly: context.settings.monthly, date: asset.creationDate)
                units.append(Unit(key: key, asset: id, all: keys, resource: resource, album: album, date: asset.creationDate, name: resource.originalFilename))
            }

            if finished {
                context.ledger.markAsset(id)
                pending -= 1
            }
        }

        return (units, pending)
    }

    /// Reads the file of the photo into the body of an upload (in pieces: a large video is never twice on the iPhone) and starts the upload.
    private func prepare(_ unit: Unit, _ context: Context) {
        preparing.insert(unit.key)
        let body = Self.outbox.appendingPathComponent(UUID().uuidString + ".upload")
        let multipart = MultipartBody()
        let writer: MultipartBody.Writer
        do {
            let fields: [(name: String, value: String)] = [("albumPath", unit.album)]
                + (unit.date.map { [("modified", ISO8601DateFormatter().string(from: $0))] } ?? [])
            writer = try MultipartBody.Writer(multipart, output: body, fields: fields, fileField: "file", fileName: unit.name,
                                              mimeType: UploadBody.mimeType(of: unit.name))
        } catch {
            preparing.remove(unit.key)
            note(error.localizedDescription)
            later()
            return
        }

        publishCurrent(unit.name)
        let failed = Box<Error?>(nil)
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        PHAssetResourceManager.default().requestData(for: unit.resource, options: options, dataReceivedHandler: { data in
            guard failed.value == nil else { return }
            do {
                try writer.append(data)
            } catch {
                failed.value = error
            }
        }, completionHandler: { error in
            self.queue.async {
                self.preparing.remove(unit.key)
                self.publishCurrent(nil)
                if let error = error ?? failed.value {
                    writer.cancel()
                    // a photo in iCloud that cannot be loaded now, a full disk: again later, given up after three tries
                    self.failures[unit.asset, default: 0] += 1
                    if self.failures[unit.asset, default: 0] >= 3 {
                        context.ledger.skip(unit.asset, reason: "\(unit.name): \(error.localizedDescription)")
                        self.fill()
                    } else {
                        self.note("\(unit.name): \(error.localizedDescription)")
                        self.later()
                    }
                    return
                }

                do {
                    try writer.finish()
                } catch {
                    writer.cancel()
                    self.note(error.localizedDescription)
                    self.later()
                    return
                }

                var request = context.account.api.upload(context.library, contentType: multipart.contentType)
                request.allowsCellularAccess = !context.settings.wifiOnly
                request.allowsExpensiveNetworkAccess = !context.settings.wifiOnly
                request.allowsConstrainedNetworkAccess = !context.settings.wifiOnly
                let task = self.session.uploadTask(with: request, fromFile: body)
                task.taskDescription = Ticket(unit: unit.key, asset: unit.asset, all: unit.all, body: body.lastPathComponent, name: unit.name).encoded
                task.resume()
            }
        })
    }

    // MARK: - URLSessionDataDelegate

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
        if let error {
            if (error as? URLError)?.code == .cancelled {
                return
            }

            note("\(ticket.name): \(error.localizedDescription)")
            later()
            return
        }

        guard let context = context(), let http = task.response as? HTTPURLResponse else {
            later()
            return
        }

        switch http.statusCode {
        case 200..<300:
            context.ledger.markUnit(ticket.unit, duplicate: UploadBody.isDuplicate(http))
            if ticket.all.allSatisfy(context.ledger.isDone(unit:)) {
                context.ledger.markAsset(ticket.asset)
            }

            failures[ticket.asset] = nil
            lastError = nil
            fill()
        case 401:
            blocked = String(localized: "MatPhoto no longer accepts this device. Please connect it again.")
            publish(context, pending: nil, running: preparing.count)
        case 403, 404:
            blocked = http.statusCode == 403
                ? String(localized: "Your account may not add photos to this library.")
                : String(localized: "The library is gone or you may no longer see it.")
            publish(context, pending: nil, running: preparing.count)
        case 400, 413, 415:
            // this file cannot go (a kind MatPhoto does not take, too large): the photo is left out, the others go on
            context.ledger.skip(ticket.asset, reason: "\(ticket.name): \(MatAPIError.from(status: http.statusCode, data: data).message)")
            fill()
        default:
            note("\(ticket.name): \(MatAPIError.from(status: http.statusCode, data: data).message)")
            later()
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        whenPrepared(deadline: Date().addingTimeInterval(20)) {
            guard let completion = self.backgroundCompletion else {
                return
            }

            self.backgroundCompletion = nil
            DispatchQueue.main.async(execute: completion)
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
                self.fill()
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

    /// Calls `done` once nothing is being read any more (or at the deadline).
    private func whenPrepared(deadline: Date, _ done: @escaping () -> Void) {
        if !preparing.isEmpty && Date() < deadline {
            queue.asyncAfter(deadline: .now() + 1) { self.whenPrepared(deadline: deadline, done) }
            return
        }

        done()
    }

    /// Tries again in a minute (no network, the server busy).
    private func later(_ seconds: Double = 60) {
        guard retryAt == nil else {
            return
        }

        retryAt = Date().addingTimeInterval(seconds)
        queue.asyncAfter(deadline: .now() + seconds) {
            self.retryAt = nil
            self.fill()
        }
    }

    private func note(_ message: String) {
        lastError = message
        let current = message
        Task { @MainActor in BackupStatus.shared.lastError = current }
    }

    private func publishCurrent(_ name: String?) {
        Task { @MainActor in BackupStatus.shared.current = name }
    }

    private func publish(_ context: Context?, pending: Int?, running: Int) {
        let numbers = context?.ledger.numbers
        let skipped = context.map { Array($0.ledger.skipped.values).sorted() } ?? []
        let blocked = blocked
        let lastError = lastError
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        Task { @MainActor in
            let shown = BackupStatus.shared
            shown.authorization = status
            if let pending {
                shown.pending = pending
            }
            shown.running = running
            shown.uploaded = numbers?.uploaded ?? 0
            shown.duplicates = numbers?.duplicates ?? 0
            shown.lastSuccess = numbers?.lastSuccess
            shown.blocked = blocked
            shown.lastError = lastError
            shown.skipped = skipped
        }
    }

    /// Tries the photos given up on again.
    func retrySkipped() {
        queue.async {
            self.context()?.ledger.retrySkipped()
            self.failures = [:]
            self.fill()
        }
    }

    static func fetchOptions(_ settings: BackupSettings) -> PHFetchOptions {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        let image = NSNumber(value: PHAssetMediaType.image.rawValue)
        let video = NSNumber(value: PHAssetMediaType.video.rawValue)
        var predicates = [settings.includeVideos
            ? NSPredicate(format: "mediaType == %@ OR mediaType == %@", image, video)
            : NSPredicate(format: "mediaType == %@", image)]
        if let since = settings.since {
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

/// A value changed from the callbacks of PhotoKit (they come one after the other).
final class Box<Value>: @unchecked Sendable {
    var value: Value

    init(_ value: Value) {
        self.value = value
    }
}

/// The background tasks that wake the app for the backup now and then (refresh) and at night on power (processing).
enum BackupScheduler {
    static let refresh = "info.schmoldt.matphoto.backup.refresh"
    static let processing = "info.schmoldt.matphoto.backup.processing"

    static func register() {
        for identifier in [refresh, processing] {
            BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: nil) { task in
                handle(task)
            }
        }
    }

    static func schedule() {
        guard BackupSettings.load().enabled else {
            return
        }

        let soon = BGAppRefreshTaskRequest(identifier: refresh)
        soon.earliestBeginDate = Date(timeIntervalSinceNow: 30 * 60)
        try? BGTaskScheduler.shared.submit(soon)

        let night = BGProcessingTaskRequest(identifier: processing)
        night.requiresNetworkConnectivity = true
        night.requiresExternalPower = false
        night.earliestBeginDate = Date(timeIntervalSinceNow: 60 * 60)
        try? BGTaskScheduler.shared.submit(night)
    }

    private static func handle(_ task: BGTask) {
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

        task.expirationHandler = { complete(false) }
        BackupService.shared.runInBackground { complete(true) }
    }
}
