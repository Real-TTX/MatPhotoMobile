import BackgroundTasks
import Foundation
import MatKit
import Network
import Observation
import Photos
import UIKit
import UserNotifications

/// The state of one target as the views show it (`TargetCondition` says what it means).
struct TargetStatus: Equatable, Sendable {
    /// Every photo was looked at: before that the numbers below say nothing, and zeros are no "everything is backed up".
    var counted = false
    /// Photos and videos of the iPhone not backed up there yet (the ones given up on are in `skipped`).
    var pending = 0
    /// Files being read or uploaded now (MatPhoto: also the ones waiting in the upload session of the system, but not those it sends only later, which are in
    /// `handed`), see `running(preparing:going:nasOpen:isHeldUp:)`.
    var running = 0
    /// The file going now (NAS) and how far it is.
    var current: String?
    var progress: Double?
    /// Why the backup stopped until the person does something (signed out, no right to write, the NAS wants another password), and what helps.
    var blocked: String?
    var help = BackupStop.Help.tryAgain
    /// Why it is not further, though it goes on by itself (`BackupReason`).
    var lastError: String?
    /// The person can do something about it, or have it tried again at once.
    var canRetry = false
    var uploaded = 0
    var duplicates = 0
    var bytes: Int64 = 0
    var lastSuccess: Date?
    /// Photos done there (the whole photo, a Live Photo with its video), also those deleted from the iPhone since.
    var done = 0
    /// Photos of the iPhone in the choice. None: nothing is backed up, which is not "everything".
    var total = 0
    /// The app sees only the photos the person selected: `total` leaves out all the others.
    var limited = false
    /// Older photos are missing there, and the person went on without them (`BackupLedger.isPartial`).
    var partial = false
    /// Albums chosen that are gone.
    var missingAlbums = 0
    /// The photos given up on, with the reason.
    var skipped: [String] = []
    /// Of them those the server does not take.
    var refused = 0
    /// MatPhoto: this device as MatPhoto knows it (what waits in its import folder).
    var device: BackupDevice?
    /// The files read and not at the target yet: handed to the upload of iOS, or sent by the app itself now (`direct`; to a NAS always).
    var handed = 0
    var direct = 0

    /// What goes on at a target now. `nasOpen`: a NAS answered and photos go there – to ask for one that may be in another network is not to back up.
    /// `isHeldUp`: without a network, or on mobile data it may not use, what is on its way stands still.
    static func running(preparing: Int, going: Int, nasOpen: Bool, isHeldUp: Bool = false) -> Int {
        isHeldUp ? 0 : preparing + going + (nasOpen ? 1 : 0)
    }

    /// What becomes of the photos given up on (`skipped`): some the app tries again by itself, others the server refuses each time.
    var skippedNote: String {
        if refused == 0 {
            return String(localized: "MatPhoto tries them again by itself in a few days.")
        }

        return refused < skipped.count ? String(localized: "The server does not take some of these files. Back those up in another way.")
            : String(localized: "The server does not take these files. Back them up in another way.")
    }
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
///   uploads ahead (`BackupAhead`), which the system uploads on its own after the app was left; every finished upload wakes the app for a
///   moment to prepare the next ones. A file MatPhoto has already is answered `there` (nothing is written), which counts as done.
/// - **NAS** over SMB while the app runs: open, in the time iOS gives it in the background (refresh, processing) and in "Back up now", which goes on after the
///   app was left as a continued task of the system (iOS 26 and later, with its progress shown by iOS).
///
/// **What counts as backed up** (`BackupCount`): a photo is done when its target answered for every file of it. One that would not go has its turn again
/// (`BackupRests`), after the others (`BackupOrder`), and is given up on, for a while, only when it fails on its own account again and again (`BackupDoubts`,
/// `BackupLedger.Trouble`). Nobody says "everything is backed up" (`TargetCondition`) before every photo was looked at, and the target was asked whether it
/// still has what went there (`BackupLedger.isChecked`, `NASPlace`).
///
/// **What concerns every photo** stops the target until the person acts (`BackupStop`), or pauses it (`BackupPause`; the way to iCloud: `CloudGate`). In the
/// time iOS gives in the background the end of a pause is waited for.
///
/// Every run – why it started (`BackupTrigger`), when, what it did – goes into `BackupHistory`, so the person sees whether the backup runs in the background.
final class BackupService: NSObject, URLSessionDataDelegate, PHPhotoLibraryChangeObserver, @unchecked Sendable {
    static let shared = BackupService()
    static let sessionIdentifier = "info.schmoldt.matphoto.backup"

    /// Files read from the photo library at the same time; uploads at the same time per server.
    static let parallel = 3
    /// Uploads at the same time per server in the session of the system. It gets them while the app is open (`BackupAhead`) and sends them after the app was
    /// left, at once. An upload handed over in the background is "discretionary" for iOS whatever the session says (it waits, often for the charger and
    /// Wi-Fi), and the wakes of the session come further apart each time (iOS's rate limiter; reset when the app is opened). So the app hands over much
    /// while it is open and little in a wake.
    static let uploadsPerServer = 6
    /// How often the photos still to back up are counted through the whole library (the count shown); in between the plan stops once it has enough.
    static let countEvery: TimeInterval = 30
    /// The pause after several different photos failed one after the other: it is not the photos then.
    static let troublePause: TimeInterval = 5 * 60
    /// While nothing may be loaded from iCloud: how many photos are tried before the others are taken to lie there as well.
    static let cloudProbes = 60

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
        // every upload has its own (`UploadBody.timeout`)
        configuration.timeoutIntervalForRequest = UploadBody.longestTimeout
        configuration.timeoutIntervalForResource = 7 * 24 * 60 * 60
        // (the uploads of an earlier start come into a new session after a moment)
        queue.asyncAfter(deadline: .now() + 10) { self.cleanOutbox() }
        return URLSession(configuration: configuration, delegate: self, delegateQueue: delegateQueue)
    }()
    /// The uploads while iOS gives the app time in the background (a background task, a continued task, the half minute after leaving): sent at once by
    /// the app itself – not "discretionary" as an upload handed to the session of the system in the background. What has not finished when the time
    /// ends goes into the session of the system (`handOver`).
    private lazy var direct: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.httpMaximumConnectionsPerHost = Self.uploadsPerServer
        configuration.timeoutIntervalForRequest = UploadBody.longestTimeout
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration, delegate: self, delegateQueue: delegateQueue)
    }()

    /// What the service knows about a target. Touched on `queue` only; the tasks that ask a server carry it along and come back there with the answer.
    private final class TargetState: @unchecked Sendable {
        var target: BackupTarget
        var connection: Connection
        let ledger: BackupLedger
        /// What MatPhoto or the NAS said that only the person can change: it stands until they come back to it (`forgetStops`), or until the app is opened when
        /// it may be over by then (`tryAgain`).
        var halt: BackupStop?
        /// An album the settings name is gone: looked at anew before every look at the photos (`lookAtAlbums`).
        var albumStop: BackupStop?
        /// Why nothing goes there until the person does something.
        var stop: BackupStop? { halt ?? albumStop ?? ledger.placeStop }
        /// Albums chosen that are gone.
        var missingAlbums = 0
        /// What went wrong with everything there, until it is known to be over.
        var notice = BackupNotice()
        /// Nothing goes there for a while, and when that is over (`changePause`).
        var pause = BackupPause()
        var pauseEnd: Date?
        /// What it still misses; nil until its photos were looked at.
        var count: BackupCount?
        /// When that was counted through the whole library last (`countEvery`).
        var counted = Date.distantPast
        /// Something else is backed up there now, or to another place: the numbers of before say nothing any more, not even until the next count.
        var voided = false
        /// The photos it still misses, as Photos and the ledger said last.
        var queue = BackupQueue()
        /// Something changed (the photos, the choice, what may go): the next look counts all of them.
        var recount = true
        /// Photos that would not go for a reason that may pass (`BackupLedger.Trouble` keeps those that failed on their own account).
        var rests = BackupRests()
        /// Failures that may lie with a photo or with everything: of reading, of sending.
        var readDoubts = BackupDoubts()
        var sendDoubts = BackupDoubts()
        /// Photos whose original lies in iCloud, met while nothing may be loaded from there.
        var inCloud: Set<String> = []
        /// The look planned for the photos whose rest is over by then.
        var wakeAt: Date?
        /// Raised with every change of what is backed up there: a photo planned before it is not sent without a new look.
        var choice = 0
        /// The changes of Photos (`libraryChanges`) its photos were read after: one chosen before the last of them may not be wanted any more
        /// (`isStillWanted`).
        var seen = 0
        /// MatPhoto: something else answered an upload (a proxy, the page of a hotspot): a few files at a time until MatPhoto itself answers again.
        var doubtful = false
        /// MatPhoto: the units being read now, and how many uploads wait in the session.
        var preparing: Set<String> = []
        /// The units handed to the upload session and not answered yet. Kept here (not read from the session each time: its list comes late, and a unit
        /// between being read and being handed over would be planned twice); the tasks of an earlier start of the app are taken over once.
        var inFlight: Set<String> = []
        /// Of them the ones sent by the app itself (`direct`) now.
        var direct: Set<String> = []
        /// Of them the last copies of photos gone from the iPhone that iOS sends only later (`sendAgain`): nothing waits for those.
        var held: Set<String> = []
        var adoptedSession = false
        /// The uploads an earlier start of the app left with iOS were asked for (`readUploads`); a NAS has none.
        var uploadsRead: Bool
        var queued: Int { inFlight.count }
        /// Those on their way now.
        var going: Int { inFlight.count - held.count }
        /// NAS: the files of a photo that were read and are not there yet.
        var sending = 0
        /// NAS: files read before that did not arrive, whose photos are gone from the iPhone (`NASOutbox`); not those going now.
        var lastCopies: [NASOutbox.Item] = []
        /// What went wrong the last time something was sent there: why the last copies that wait (`held`, `lastCopies`) did not arrive.
        var heldReason: String?
        /// NAS: the loop running now has nothing to send, it only looks whether this is still the place the photos went to (`NASPlace`).
        var looksOnly = false
        /// NAS: that was asked since the app was opened or got time.
        var placeAsked = false
        /// NAS: the loop running now is connected, and it is the place the photos went to.
        var nasOpen = false
        /// A look for the next photos is on its way (one at a time: it takes what is true when it comes).
        var looking = false
        /// Photos of which a file was sent since the app started: with its last file a photo counts as backed up now, unless all of them were there before.
        var sent: Set<String> = []
        /// MatPhoto: the device as registered, with what was sent (a change of the settings or the name registers it again).
        var device: BackupDevice?
        var registered: BackupDeviceBody?
        /// Nothing changed since that was compared with what is backed up now.
        var compared = false
        var registering = false
        var checkingKnown = false
        /// MatPhoto: what it has already is asked for by its content before it is uploaded.
        let originals = KnownOriginals()
        /// A refusal of an upload registers the device again once (it was removed in MatPhoto); a second one stops.
        var registeredAgain = false
        /// The server is full: the wait running now, after which one photo asks again.
        var fullWait = LatestRequest()
        /// NAS: the loop running now.
        var nasTask: Task<Void, Never>?
        var current: String?
        var progress: Double?

        /// Photos whose turn is now.
        var open: Int { count?.open ?? 0 }
        /// The count for the views. "Nothing left" from before the last change is none: only a look at every photo may say that – and one at the uploads an
        /// earlier start of the app left with iOS, which may be the last copies of photos deleted from the iPhone since.
        var known: BackupCount? { (recount || !uploadsRead) && count?.left == 0 ? nil : count }

        /// The count for what only has to stay as it is until the next one: the last there was.
        var last: BackupCount? { known ?? (voided ? nil : count) }

        /// The photos of the iPhone, or what of them is backed up here, changed: Photos is asked anew.
        func changed() {
            queue.invalidate()
            recount = true
            compared = false
        }

        /// What was counted there says nothing any more.
        func forgetCount() {
            count = nil
            voided = true
        }

        init(target: BackupTarget, connection: Connection) {
            self.target = target
            self.connection = connection
            ledger = BackupLedger(target: target.id)
            uploadsRead = connection.kind == .nas
            if ledger.wasFull {
                // the app was ended since: why nothing went is said until the first try says something else
                notice.triesAgain(after: connection.kind == .nas ? NASError(kind: .full).stop : .serverFull)
            }
        }

        /// A NAS or a server that was full took a file, or no file is left for it.
        func hasRoom() {
            if ledger.wasFull {
                ledger.wasFull = false
            }
        }
    }

    private var states: [String: TargetState] = [:]
    /// The answers of the uploads, by session and task (two sessions count their tasks each from 1).
    private var responses: [String: Data] = [:]
    /// Uploads cancelled because they go on as a new task (`move`): their end leaves the unit alone.
    private var moved: Set<String> = []
    /// The session is being asked for the uploads of an earlier start (`readUploads`).
    private var readingUploads = false
    private var observing = false
    private var refillPending = false
    /// Photos said that the library changed: the next look asks for the photos anew (one time for a whole burst of changes).
    private var libraryChanged = false
    /// How often it may have changed since the app started (`TargetState.seen`).
    private var libraryChanges = 0
    /// Everything of the outbox changed before this was left there by an earlier start of the app (`cleanOutbox`).
    private let started = Date()
    /// The files of the outbox being written now.
    private var writing: Set<String> = []
    /// Where a photo lies on its way to a NAS. What an earlier start of the app left there goes first.
    private lazy var scratch: URL = {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("NAS", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }()
    /// What is never backed up, as the uploads on their way were planned with (`resume` looks whether it changed).
    private var never: NotBackedUp?
    /// Closed for a while when iCloud did not give several originals: then only what lies on the iPhone is read.
    private var cloud = CloudGate()
    /// The wake of the upload session iOS waits for an answer to (`endWake`).
    private var wake: BackgroundAnswer<Void>?
    /// iOS ended the time: every walk through the photos stops now (raised off the queue, `isEnding`).
    private let brake = BackgroundBrake()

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
    private var run: BackupRun?
    private var unitsDone = 0

    #if DEBUG
    /// Tests: the background task to play once the app is left (`-SimulateBackground`); nothing runs while the app is open.
    var simulating: BackupTrigger?
    /// Tests: how long a wake of the session may take.
    var wakeLasts = BackupWindows.wake
    #else
    private let wakeLasts = BackupWindows.wake
    #endif
    /// How long the last things may take once iOS ended the time; then it is answered, whatever they are at.
    static let ending: TimeInterval = 3

    private let pathMonitor = NWPathMonitor()
    private var path: NWPath?

    override init() {
        super.init()
        pathMonitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let before = self.path
            self.path = path
            let isUp = path.status == .satisfied
            if isUp && (before?.status != .satisfied || (before?.isMetered == true && !path.isMetered)) {
                // back in a network, or from mobile data into Wi-Fi: the NAS, the retries and the originals in iCloud go on
                self.cloud.open()
                for state in self.states.values {
                    state.placeAsked = false
                    self.liftPause(state)
                    state.rests.clearPassing()
                    state.inCloud = []
                    state.recount = true
                }

                self.go()
                if before != nil {
                    // (the first word about the network after a start says nothing new)
                    self.releaseHeld(after: .networkBack)
                }
            } else if !self.states.isEmpty {
                // (before the targets were read there is nothing to say yet)
                self.publish()
            }
        }
        pathMonitor.start(queue: queue)
    }

    /// Once per start of the app: what an earlier one left in the outbox without an upload that reads it goes (`BackupOutbox.clean`).
    private func cleanOutbox() {
        session.getAllTasks { tasks in
            self.queue.async {
                if tasks.isEmpty {
                    try? FileManager.default.removeItem(at: BackupOutbox.shared)
                }

                let bodies = tasks.compactMap { Ticket.decode($0.taskDescription)?.body }
                BackupOutbox.clean(keeping: self.writing.union(bodies), olderThan: self.started)
                // (those that came into the session after the first question for them)
                for state in self.states.values {
                    self.adopt(tasks, state)
                }

                if self.foreground {
                    self.releaseHeld(after: .appOpened)
                }

                self.publish()
            }
        }
    }

    // MARK: - what the app calls

    /// The app came to the front: a run of the app starts, every target goes on.
    func appBecameActive() {
        #if DEBUG
        if simulating != nil { return }
        #endif
        queue.async {
            // the windows of background tasks close (their tasks are finished, the work goes on here); a continued task goes on and its run stays
            let closed = self.windows.becameActive()
            self.brake.isPulled = false
            _ = self.session
            self.observe()
            self.begin(.app)
            for id in closed {
                self.windowDone.removeValue(forKey: id)?()
            }

            // the person looks: counted anew, and what only waited a little goes at once
            self.tryAgain()
            self.cloud.open()
            for state in self.states.values {
                state.rests.clear()
            }

            self.follow(.appOpened)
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
            self.saveRecords()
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

    /// iOS ended the half minute after leaving before it was used up. Called on the main thread, which has to end the request at once: nothing waits here.
    func leavingExpired() {
        isEnding()
        lastWords()
        expire(window: BackupWindows.leaving)
    }

    /// A setting changed, a target was added or switched on, the person wants it again after an error: forgets the stops and starts what can go. What is on
    /// its way already follows the choice as it is now (`review`). `again`: the person asks for it – photos waiting for their next try have it now.
    func resume(again: Bool = false) {
        queue.async {
            self.forgetStops(again: again)
            let never = NotBackedUp.load()
            for state in self.states.values {
                // MatPhoto is asked again who this iPhone is there: another one may answer under the same connection now (`BackupLedger.isAnotherPlace`)
                state.registered = nil
                if never != self.never {
                    state.choice += 1
                    state.voided = true
                }
            }

            self.never = never
            _ = self.session
            self.observe()
            self.follow(.settings)
        }
    }

    /// Goes on with every target after something happened, and looks through what is on its way already as far as that needs it.
    private func follow(_ event: BackupUploads.Event) {
        go()
        review(BackupUploads.review(after: event))
        releaseHeld(after: event)
    }

    /// The app was opened, or iOS gives it time again: what may be over by now is tried once more, and the photos are read anew – what happened in Photos
    /// meanwhile nobody may have told yet.
    private func tryAgain() {
        libraryChanges += 1
        for state in states.values {
            let stop = state.halt
            state.halt = BackupStop.whenTriedAgain(stop)
            if let stop, state.halt == nil {
                // (it is said on until the try says something else)
                state.notice.triesAgain(after: stop)
            }

            state.placeAsked = false
            // MatPhoto is asked for this iPhone before anything new goes there: it may have been set back to a backup of its own meanwhile (`met`)
            state.registered = nil
            liftPause(state)
            state.changed()
        }
    }

    /// Every target goes on: what stopped or delayed it is forgotten.
    private func forgetStops(again: Bool = false) {
        cloud.open()
        for state in states.values {
            state.halt = nil
            state.placeAsked = false
            liftPause(state)
            state.notice.after(.askedFor)
            state.heldReason = nil
            state.rests.clear()
            state.readDoubts.clear()
            state.sendDoubts.clear()
            state.inCloud = []
            state.changed()
            if again {
                state.ledger.retryResting()
            }
        }
    }

    /// "Back up now": a continued task of the system where there is one (iOS 26: it goes on after the app was left, with its progress shown by iOS),
    /// else a run while the app is open.
    /// ONE continued task: a tap while one is asked for or runs starts none (the stops are forgotten, the backup goes on in it).
    func backUpNow() {
        queue.async {
            self.forgetStops(again: true)
            self.releaseHeld(after: .askedFor)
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
            for target in id.map({ [$0] }) ?? Array(self.states.keys) {
                self.drop(target)
                NASOutbox(target: target).removeAll()
            }

            self.cancelUploads(of: id)
            self.publish()
        }
    }

    /// Nothing of what the targets of a NAS did before is there – the photos go to another place, or it was replaced or emptied: they start anew. (`resume`
    /// then goes on.)
    func startOver(connection id: String) {
        renew(connection: id) { $0.reset() }
    }

    /// The person goes on with a NAS as it is: only new photos go there (`BackupLedger.acceptPlace`).
    func acceptPlace(connection id: String) {
        renew(connection: id) { $0.acceptPlace() }
    }

    private func renew(connection id: String, _ change: @escaping (BackupLedger) -> Void) {
        let targets = BackupTargets.all().filter { $0.connectionID == id }.map(\.id)
        queue.async {
            for target in targets {
                self.drop(target)
                change(BackupLedger(target: target))
            }

            self.publish()
        }
    }

    /// A target is gone, or starts anew: its uploads are taken back. What is being read for it now is thrown away when it is ready (`isCurrent`).
    private func drop(_ id: String) {
        guard let state = states.removeValue(forKey: id) else { return }
        state.ledger.close()
        state.nasTask?.cancel()
        cancelUploads(of: id)
    }

    /// Whether a state is still the one of its target: work that comes back late (a photo read, an answer of MatPhoto) finds it switched off or replaced.
    private func isCurrent(_ state: TargetState) -> Bool {
        states[state.target.id] === state
    }

    /// The uploads of a target (nil: of every one) that are on their way.
    private func cancelUploads(of target: String?) {
        for session in [session, direct] {
            session.getAllTasks { tasks in
                for task in tasks where target == nil || Ticket.decode(task.taskDescription)?.target == target {
                    task.cancel()
                }
            }
        }
    }

    /// What is on its way already – with iOS or sent by the app – follows Photos and the settings as they are now: photos no longer wanted there are taken
    /// back, and the uploads of targets that are gone end. With `everything` an upload with another rule for mobile data or the key of an earlier sign-in is
    /// handed over anew.
    private func review(_ scope: BackupUploads.Review) {
        guard scope != .none else { return }
        for session in [session, direct] {
            session.getAllTasks { tasks in
                self.queue.async { self.review(tasks, of: session, scope) }
            }
        }
    }

    private func review(_ tasks: [URLSessionTask], of session: URLSession, _ scope: BackupUploads.Review) {
        let current = refreshStates()
        // (no target at all may also mean that iOS does not let the app read its settings yet: then nothing is taken back)
        guard !current.isEmpty, Self.allowed else { return }
        let firstMatPhoto = current.first { $0.connection.kind == .matphoto }?.target.id
        var uploads: [String: [(task: URLSessionTask, ticket: Ticket)]] = [:]
        for task in tasks where task.state == .running || task.state == .suspended {
            guard let ticket = Ticket.decode(task.taskDescription) else { continue }
            if let target = BackupUploads.target(of: ticket.target, targets: Set(states.keys), firstMatPhoto: firstMatPhoto) {
                uploads[target, default: []].append((task, ticket))
            } else {
                task.cancel()
            }
        }

        for state in current {
            guard let mine = uploads[state.target.id] else { continue }
            lookAtAlbums(state)
            // (with an album gone nobody can say what is wanted there: what is on its way was)
            let unwanted = state.albumStop == nil ? Self.unwanted(Set(mine.map { $0.ticket.asset }), of: state.target) : []
            let authorization = Self.authorization(of: state)
            for (task, ticket) in mine {
                // (a ticket of an older version does not say it, its request does)
                let metered = ticket.wifiOnly.map { !$0 } ?? task.originalRequest?.allowsCellularAccess ?? true
                switch BackupUploads.fate(wanted: !unwanted.contains(ticket.asset), metered: metered, wifiOnly: state.target.wifiOnly, open: foreground,
                                          signedIn: BackupUploads.isSignedIn(sent: Self.authorization(in: task.originalRequest), current: authorization)) {
                case .keep:
                    break
                case .cancel:
                    task.cancel()
                case .replace:
                    guard scope == .everything else { continue }
                    state.held.remove(ticket.unit)
                    move(task, ticket, from: session, to: session, wifiOnly: state.target.wifiOnly, authorization: authorization)
                }
            }
        }
    }

    /// Of these photos the ones a target does not take any more. They are looked for in what Photos gives for the target: a walk through the whole library
    /// after every change of it would take seconds.
    private static func unwanted(_ photos: Set<String>, of target: BackupTarget) -> Set<String> {
        guard !photos.isEmpty else { return [] }
        let lists = lists(of: target)
        var onIPhone: Set<String> = []
        var chosen: Set<String> = []
        PHAsset.fetchAssets(withLocalIdentifiers: Array(photos), options: everywhere()).enumerateObjects { asset, _, _ in
            onIPhone.insert(asset.localIdentifier)
            if lists.contains(where: { $0.contains(asset) }) {
                chosen.insert(asset.localIdentifier)
            }
        }

        return BackupUploads.unwanted(photos, never: NotBackedUp.load().assetIDs(), onIPhone: onIPhone, chosen: chosen)
    }

    /// Whether a photo that was chosen may still go there. Asked for only when something changed in Photos since it was (`seen`): meanwhile it may have been
    /// put into an album that is never backed up, or hidden.
    private func isStillWanted(_ asset: String, _ state: TargetState, seen: Int) -> Bool {
        guard seen != libraryChanges else { return true }
        lookAtAlbums(state)
        if state.stop == nil, Self.unwanted([asset], of: state.target).isEmpty {
            return true
        }

        // (else the next look would find it in the list read before)
        state.changed()
        return false
    }

    /// Every photo of the iPhone: also hidden ones, and those of albums others share.
    private static func everywhere() -> PHFetchOptions {
        let options = PHFetchOptions()
        options.includeHiddenAssets = true
        options.includeAssetSourceTypes = [.typeUserLibrary, .typeCloudShared, .typeiTunesSynced]
        return options
    }

    private static func isOnIPhone(_ asset: String) -> Bool {
        !onIPhone([asset]).isEmpty
    }

    /// Those of these photos that are on the iPhone.
    private static func onIPhone(_ assets: Set<String>) -> Set<String> {
        var there: Set<String> = []
        guard !assets.isEmpty else { return there }
        PHAsset.fetchAssets(withLocalIdentifiers: Array(assets), options: everywhere()).enumerateObjects { asset, _, _ in there.insert(asset.localIdentifier) }
        return there
    }

    private static let authorizationField = "Authorization"

    /// The key an upload carries, and the one MatPhoto takes from this iPhone now, both as they stand in a request (nil: not known).
    private static func authorization(in request: URLRequest?) -> String? {
        request?.value(forHTTPHeaderField: authorizationField)
    }

    private static func authorization(of state: TargetState) -> String? {
        Connections.account(state.connection)?.api.authorizationHeaders[authorizationField]
    }

    /// The same upload as a new task: in the session of the system, or with another rule for mobile data and the key of now. The unit stays on its way, the end
    /// of the old task is ignored (`moved`).
    private func move(_ task: URLSessionTask, _ ticket: Ticket, from: URLSession, to: URLSession, wifiOnly: Bool? = nil, authorization: String? = nil) {
        guard let anew = renewed(task, ticket, wifiOnly: wifiOnly, authorization: authorization) else {
            task.cancel()
            return
        }

        moved.insert(Self.key(from, task))
        task.cancel()
        start(anew, in: to)
    }

    /// The last copy of a photo that is gone from the iPhone did not arrive: the same body goes once more through the session of the system, which keeps it
    /// also when the app is ended. Nobody would read it again. False: the body is gone as well.
    private func sendAgain(_ task: URLSessionTask, _ ticket: Ticket, _ state: TargetState, after outcome: BackupUploads.Outcome) -> Bool {
        var ticket = ticket
        // (ended together with the app nobody tried it)
        ticket.tries = (ticket.tries ?? 0) + (outcome == .brokenOff ? 0 : 1)
        guard let anew = renewed(task, ticket, authorization: Self.authorization(of: state)) else { return false }
        let wait = BackupUploads.wait(tries: anew.ticket.tries ?? 0, after: outcome)
        start(anew, in: session, after: wait)
        if wait > 0 {
            state.held.insert(ticket.unit)
        }

        return true
    }

    /// The last copies that wait for their next try go now, when something happened that makes it worth it. They keep their count of tries: the next wait is
    /// longer all the same.
    private func releaseHeld(after event: BackupUploads.Event) {
        guard BackupUploads.releasesHeld(after: event) else { return }
        session.getAllTasks { tasks in
            self.queue.async {
                var released = false
                for task in tasks where task.state == .running || task.state == .suspended {
                    guard let ticket = Ticket.decode(task.taskDescription), let state = ticket.target.flatMap({ self.states[$0] }),
                          let begins = task.earliestBeginDate, begins > Date() else { continue }
                    // (after a new start it may not have been taken over yet: `adopt`)
                    state.inFlight.insert(ticket.unit)
                    state.held.remove(ticket.unit)
                    self.move(task, ticket, from: self.session, to: self.session, authorization: Self.authorization(of: state))
                    released = true
                }

                if released {
                    self.publish()
                }
            }
        }
    }

    private typealias Upload = (request: URLRequest, body: URL, ticket: Ticket)

    /// What a new task for the same file starts with (a task keeps the rule for mobile data and the key it began with). The body gets a new name: iOS may tell
    /// the end of the old task only at the next start of the app, which then removes the body of that name. Nil: there is no body.
    private func renewed(_ task: URLSessionTask, _ ticket: Ticket, wifiOnly: Bool? = nil, authorization: String? = nil) -> Upload? {
        var ticket = ticket
        let body = BackupOutbox.folder.appendingPathComponent(ticket.body)
        ticket.body = UUID().uuidString + ".upload"
        let moving = BackupOutbox.folder.appendingPathComponent(ticket.body)
        guard var request = task.originalRequest, (try? FileManager.default.moveItem(at: body, to: moving)) != nil else { return nil }
        // (changed now: `cleanOutbox` may have asked for the uploads just before)
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: moving.path)
        if let wifiOnly {
            ticket.wifiOnly = wifiOnly
            request.allowMetered(!wifiOnly)
        }

        if let authorization {
            request.setValue(authorization, forHTTPHeaderField: Self.authorizationField)
        }

        // (one of an older version of the app has the minute of iOS)
        request.timeoutInterval = max(request.timeoutInterval, UploadBody.timeout(bytes: ticket.bytes ?? 0))
        return (request, moving, ticket)
    }

    /// `wait`: iOS begins no sooner.
    private func start(_ upload: Upload, in session: URLSession, after wait: TimeInterval = 0) {
        let task = session.uploadTask(with: upload.request, fromFile: upload.body)
        task.taskDescription = upload.ticket.encoded
        if wait > 0 {
            task.earliestBeginDate = Date().addingTimeInterval(wait)
        }

        task.resume()
    }

    /// The system woke the app for events of the upload session: they come to the delegate, then the handler is called – after `wakeLasts` seconds at the
    /// latest, whatever is still read (PhotoKit cannot be told to stop), and shortly after that even when the queue is busy with something else.
    func handleBackgroundEvents(_ completion: @escaping () -> Void) {
        let answer = BackgroundAnswer<Void> { DispatchQueue.main.async(execute: completion) }
        answer.give((), after: wakeLasts + Self.ending, first: { self.lastWords() })
        queue.async {
            // (two wakes on top of each other: each handler is one iOS waits for)
            self.wake?.give()
            self.wake = answer
            self.windows.sessionWoke(lasts: self.wakeLasts)
            self.brake.isPulled = false
            self.queue.asyncAfter(deadline: .now() + self.wakeLasts) { self.endWake(answer) }
            // (the app slept: photos may have come, or gone into an album that is never backed up)
            self.libraryChanges += 1
            for state in self.states.values {
                state.changed()
            }

            if self.run == nil && !self.foreground {
                self.begin(.session)
            }

            _ = self.session
            // (the uploads that ended go on with what is next themselves)
            self.review(BackupUploads.review(after: .appWoken))
        }
    }

    /// The wake is over: nothing is left to do in it, or its time is.
    private func endWake(_ answer: BackgroundAnswer<Void>) {
        guard wake === answer else { return }
        wake = nil
        windows.wakeEnded()
        if run?.trigger == .session {
            end(note: nil)
        }

        saveRecords()
        track()
        answer.give()
    }

    /// iOS says that the time is over, on a thread of its own: what the queue is at stops.
    private func isEnding() {
        brake.isPulled = true
    }

    /// The end of a window came through the queue. With other time left what was broken off goes on.
    private func releaseBrake() {
        guard brake.isPulled, !windows.stopping else { return }
        brake.isPulled = false
        if mayWork {
            go()
        }
    }

    /// A background task of the system (refresh, processing): works until `seconds` are over or nothing is left, then calls `done`. With the app open or
    /// a continued task running the backup runs already: `done` at once. Several background tasks share one window. `isOver`: iOS ended the task before it
    /// began here – a window opened then would never be closed.
    func runInBackground(_ trigger: BackupTrigger, seconds: TimeInterval, isOver: @escaping () -> Bool = { false }, _ done: @escaping () -> Void) {
        queue.async {
            let id = trigger.rawValue
            guard !isOver(), self.windows.taskStarted(id, until: Date().addingTimeInterval(seconds)) else {
                done()
                return
            }

            self.brake.isPulled = false
            self.windowDone.removeValue(forKey: id)?()
            self.windowDone[id] = done
            _ = self.session
            self.begin(trigger)
            self.tryAgain()
            self.follow(.appWoken)
            self.settle(id)
        }
    }

    /// The time iOS gave a background task is over: its window closes; was it the last, the NAS stops after the file going now, the uploads of the app go
    /// into the session of the system and the run is kept with the reason. Then `done` – which iOS does not wait for longer than `ending`.
    func expire(_ trigger: BackupTrigger, _ done: @escaping () -> Void = {}) {
        isEnding()
        expire(window: trigger.rawValue, done)
    }

    private func expire(window id: String, _ done: @escaping () -> Void = {}) {
        queue.async {
            guard let before = self.windowDone[id] else {
                self.releaseBrake()
                done()
                return
            }

            self.windowDone[id] = {
                done()
                before()
            }
            self.close(id, expired: true)
            self.releaseBrake()
        }
    }

    /// Waits until the window `id` has nothing left to do (two quiet seconds) or its time is over, then closes it. A pause that ends in it is waited for. Stops
    /// once it was closed otherwise (the app came to the front).
    private func settle(_ id: String, quietSince: Date? = nil) {
        guard windowDone[id] != nil else { return }
        guard let end = windows.tasks[id], end > Date() else {
            close(id, expired: false)
            return
        }

        if states.values.contains(where: { isWorking($0) || waits($0, until: end) }) {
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
        guard windows.taskEnded(id, expired: expired) else {
            track()
            done()
            return
        }

        if expired {
            stopNAS()
        }

        if run?.trigger != .continued {
            end(note: expired ? String(localized: "iOS paused the backup.") : nil)
        }

        handOver(done)
    }

    /// The last of the time iOS gave is over: the NAS stops after the file going now.
    private func stopNAS() {
        for state in states.values {
            state.nasTask?.cancel()
        }
    }

    /// The history and the numbers of the days change with every file and are written now and then (`BundledFile`), and the widget is made again now and then:
    /// now, before iOS suspends the app.
    func saveRecords() {
        BackupHistory.shared.flush()
        BackupStats.shared.flush()
        BackupWidgetFeed.shared.flush()
    }

    /// iOS is answered by the clock, whatever the queue is at: the records, and that the time is over. (Suspended without that word the app would look like one
    /// ended at work, when iOS reclaims it later: `track`.)
    func lastWords() {
        saveRecords()
        ExitTracker.shared.timeEnded()
    }

    /// The uploads the app sends itself go into the session of the system before iOS suspends the app (they start there anew; the body stays). Calls
    /// `done` on the queue of the backup.
    private func handOver(_ done: @escaping () -> Void) {
        direct.getAllTasks { tasks in
            self.queue.async {
                for task in tasks where task.state == .running || task.state == .suspended {
                    guard let ticket = Ticket.decode(task.taskDescription), let state = ticket.target.flatMap({ self.states[$0] }) else {
                        // (its target is gone)
                        task.cancel()
                        continue
                    }

                    state.direct.remove(ticket.unit)
                    self.move(task, ticket, from: self.direct, to: self.session)
                }

                self.publish()
                self.saveRecords()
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
                let asked = state.ledger.numbers
                Task.detached(priority: .utility) {
                    guard let device = try? await account.api.backupDevice() else { return }
                    self.queue.async {
                        guard self.isCurrent(state) else { return }
                        if state.registered == nil || state.registering || state.checkingKnown {
                            // (it hears more of MatPhoto in a moment)
                            state.device = device
                        } else if self.met(device, state, asked: asked) {
                            self.fillMatPhoto(state)
                        }

                        self.publish()
                    }
                }
            }
        }
    }

    /// Tries the photos of a target given up on again.
    func retrySkipped(_ target: String) {
        queue.async {
            guard let state = self.states[target] else { return }
            state.ledger.retrySkipped()
            state.rests.clear()
            state.recount = true
            self.go()
        }
    }

    // MARK: - continued task (iOS 26)

    @available(iOS 26.0, *)
    func runContinued(_ task: BGContinuedProcessingTask) {
        let answer = BackgroundAnswer<Bool> { task.setTaskCompleted(success: $0) }
        // the service lives as long as the app (`shared`)
        task.expirationHandler = {
            self.isEnding()
            answer.give(false, after: Self.ending, first: { self.lastWords() })
            self.queue.async {
                if self.continued === task {
                    self.end(note: String(localized: "iOS paused the backup."))
                    self.finishContinued(task, answer, expired: true)
                } else {
                    // (ended before it began here, or finished already)
                    answer.give(false)
                }

                self.releaseBrake()
            }
        }

        queue.async {
            // ONE continued task: a second one iOS starts anyway is finished at once (its progress would stand beside the first one's)
            let id = task.identifier
            guard !answer.isGiven else {
                self.windows.continuedRefused()
                return
            }

            guard self.windows.continuedStarted(id) else {
                answer.give(true)
                return
            }

            self.brake.isPulled = false
            self.continued = task
            self.unitsDone = 0
            self.forgetStops()

            _ = self.session
            self.begin(.continued)
            self.go()
            self.updateContinued()
            self.whenSettled(waitForUploads: true) {
                guard self.continued === task else { return }
                self.end(note: nil)
                self.finishContinued(task, answer, expired: false)
            }
        }
    }

    /// The continued task ends: in the background with no other time left the NAS stops and the uploads of the app go to iOS first; open, the backup goes on
    /// as the run of the app.
    @available(iOS 26.0, *)
    private func finishContinued(_ task: BGContinuedProcessingTask, _ answer: BackgroundAnswer<Bool>, expired: Bool) {
        continued = nil
        let last = windows.continuedEnded(task.identifier, expired: expired)
        if last && expired {
            stopNAS()
        }

        if foreground {
            begin(.app)
        }

        publish()
        if last {
            handOver { answer.give(!expired) }
        } else {
            answer.give(!expired)
        }
    }

    private func updateContinued() {
        guard #available(iOS 26.0, *), let task = continued as? BGContinuedProcessingTask else { return }
        // (photos waiting for their next try are not waited for)
        let pending = states.values.map(\.open).reduce(0, +)
        let total = Int64(max(1, unitsDone + pending)) * 100
        let running = states.values.compactMap(\.progress).first ?? 0
        task.progress.totalUnitCount = total
        task.progress.completedUnitCount = min(total, Int64(unitsDone) * 100 + Int64(running * 99))
        task.updateTitle(String(localized: "Backing up photos"), subtitle: String(localized: "\(unitsDone) of \(unitsDone + pending)"))
    }

    // MARK: - the targets

    /// The targets switched on, as their states (made for a new target, forgotten for one removed).
    private func refreshStates() -> [TargetState] {
        let connections = Dictionary(Connections.all().map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let targets = BackupTargets.all().filter { $0.enabled && connections[$0.connectionID] != nil }
        let ids = Set(targets.map(\.id))
        for id in Array(states.keys) where !ids.contains(id) {
            drop(id)
        }

        for target in targets {
            guard let connection = connections[target.connectionID] else { continue }
            if connection.kind == .nas, let state = states[target.id], state.connection != connection {
                // another address, folder or account: what runs still goes to the NAS as it was
                drop(target.id)
            }

            if let state = states[target.id] {
                state.connection = connection
                if state.target != target {
                    var before = state.target
                    before.wifiOnly = target.wifiOnly
                    // (whether it waits for Wi-Fi changes nothing of what is there)
                    state.voided = state.voided || before != target
                    state.target = target
                    state.choice += 1
                    state.changed()
                }
            } else {
                let state = TargetState(target: target, connection: connection)
                if connection.kind == .nas {
                    state.lastCopies = lastCopies(of: state)
                }

                states[target.id] = state
            }
        }

        return targets.compactMap { states[$0.id] }
    }

    private static var allowed: Bool {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        return status == .authorized || status == .limited
    }

    /// Whether there is time to work: the app open, a background task, a continued task – and iOS does not end it at this moment.
    private var mayWork: Bool { !brake.isPulled && windows.mayWork() }

    /// Starts what can go on every target.
    private func go() {
        // (first the targets: without access to the photos the widget says so, not that the backup is off)
        let current = refreshStates()
        #if DEBUG
        // the pictures of the App Store: nothing goes to the demo server
        if ProcessInfo.processInfo.environment["MATPHOTO_DEMO_STATS"] == "done" {
            publish()
            return
        }
        #endif
        guard Self.allowed else {
            publish()
            return
        }

        readUploads()
        for state in current {
            if !state.queue.isCurrent || state.albumStop != nil {
                lookAtAlbums(state)
            }

            guard state.stop == nil ? mayGo(state) : asksForPlace(state) else { continue }
            switch state.connection.kind {
            case .matphoto:
                fillMatPhoto(state)
            case .nas:
                startNAS(state)
            }
        }

        publish()
        checkSettled()
    }

    /// Whether something may be read and sent for a target now. Where nothing goes for a while, how much is left is said right all the same.
    private func mayGo(_ state: TargetState) -> Bool {
        if BackupPause.mayFill(blocked: state.stop != nil, pause: state.pause) {
            return true
        }

        if state.stop == nil, state.recount {
            count(state)
        }

        return false
    }

    /// Whether the albums the settings name are there (`AlbumChoice`). One that is gone may come back: the person allows all photos, it arrives from iCloud.
    private func lookAtAlbums(_ state: TargetState) {
        let never = NotBackedUp.load().albums
        guard !state.target.albums.isEmpty || !never.isEmpty else {
            state.albumStop = nil
            state.missingAlbums = 0
            return
        }

        var found = AlbumChoice.titles(of: state.target.albums + never)
        let gone = state.target.albums.filter { found[$0] == nil }
        if !gone.isEmpty {
            let titles = AlbumChoice.titles()
            let refound = AlbumChoice.refound(gone, chosen: state.target.albums, titles: AlbumTitles.all(), albums: titles)
            if !refound.isEmpty {
                BackupTargets.replace(albums: refound)
                state.target.albums = state.target.albums.map { refound[$0] ?? $0 }
                found.merge(titles.filter { refound.values.contains($0.key) }) { _, now in now }
            }
        }

        // (another target may still ask for the album by its old identifier)
        AlbumTitles.remember(found, of: Set(BackupTargets.all().flatMap(\.albums) + states.values.flatMap(\.target.albums) + never))
        let there = Set(found.keys)
        state.missingAlbums = state.target.albums.filter { !there.contains($0) }.count
        let before = state.albumStop
        state.albumStop = AlbumChoice.stop(target: AlbumChoice.state(chosen: state.target.albums, found: there),
                                           never: AlbumChoice.state(chosen: never, found: there),
                                           limited: PHPhotoLibrary.authorizationStatus(for: .readWrite) == .limited)
        if let stop = state.albumStop, stop != before {
            // (what was counted before says nothing any more)
            state.forgetCount()
            record(state) { $0.add(error: stop.reason) }
        }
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

    /// The next files of a target, newest photos first, at most `limit` (to a NAS all missing files of a photo, which belong together there). On the way it
    /// counts what the target misses: over all photos when something changed or the last count is old, else only as far as it has to look. Every finished file
    /// plans again: the photos come from the list in the memory (`BackupQueue`), and Photos is asked only for those whose files go now.
    private func plan(_ state: TargetState, busy: Set<String> = [], limit: Int) -> [Unit] {
        let now = Date()
        let target = state.target
        let ledger = state.ledger
        let nas = state.connection.kind == .nas
        let mayLoad = mayLoadFromCloud(state)
        if !state.queue.isCurrent {
            lookAtAlbums(state)
            guard state.albumStop == nil else { return [] }
            Self.reopenForRAW(ledger)
            state.seen = libraryChanges
            state.queue.read(until: { brake.isPulled }, from: { add in
                Self.forEachAsset(of: target, until: { self.brake.isPulled }) { asset in
                    add(asset.localIdentifier, ledger.isDone(asset: asset.localIdentifier))
                    return true
                }
            })
            state.recount = true
        }

        // (iOS ended the time: what was not looked through is no count, and nothing new begins)
        guard !brake.isPulled else { return [] }

        let whole = state.recount || now.timeIntervalSince(state.counted) >= Self.countEvery
        var complete = true
        var count = BackupCount()
        count.done = state.queue.done
        var finished: Set<String> = []
        /// Photos sent whole whose last file did not say so (the ticket of an older version).
        var sent = 0
        var units: [Unit] = []
        var wake = Date.distantFuture
        var inCloud = 0

        /// A photo that has its turn stays open; any other is counted where it belongs.
        func isDue(_ asset: String) -> Bool {
            switch turn(of: asset, state, mayLoad: mayLoad, inCloud: inCloud, now: now) {
            case .due:
                return true
            case .resting(let until, let reason):
                count.resting += 1
                count.restReason = count.restReason ?? reason
                if until == .distantFuture {
                    inCloud += 1
                } else {
                    wake = min(wake, until)
                }
            case .givenUp(let reason):
                count.givenUp[asset] = reason
            }

            return false
        }

        var isCut = false
        BackupOrder.walk(state.queue.photos, stumbled: ledger.stumbled) { id in
            guard !brake.isPulled else {
                isCut = true
                return false
            }

            if ledger.isDone(asset: id) {
                finished.insert(id)
                return true
            }

            guard isDue(id) else { return true }
            guard units.count < limit else {
                count.open += 1
                complete = false
                return whole
            }

            if state.queue.isOnItsWay(id, isDone: ledger.isDone(unit:), busy: busy) {
                count.open += 1
                return true
            }

            // each in a pool of its own: iOS ends an app in the background that takes too much memory
            autoreleasepool {
                guard let asset = Self.asset(id) else {
                    // deleted or hidden since the list was read: it is read anew. (Should it be in it again, it waits – not one photo is left out without a word.)
                    state.queue.invalidate()
                    state.rests.rest(id, reason: nil)
                    if isDue(id) {
                        count.open += 1
                    }
                    return
                }

                let resources = BackupFiles.resources(of: asset)
                guard !resources.isEmpty else {
                    // (Photos may still be taking it in: given up on only after some tries)
                    ledger.fail(id, reason: String(localized: "A photo without a file"), now: now)
                    if isDue(id) {
                        count.open += 1
                    }
                    return
                }

                let keys = resources.map { BackupFiles.key(id, $0.type) }
                state.queue.setFiles(keys, of: id)
                let missing = zip(resources, keys).filter { !ledger.isDone(unit: $0.1) }
                guard !missing.isEmpty else {
                    ledger.markAsset(id)
                    finished.insert(id)
                    if state.sent.remove(id) != nil {
                        sent += 1
                    }
                    return
                }

                count.open += 1
                for (resource, key) in missing where !busy.contains(key) && (nas || units.count < limit) {
                    units.append(Unit(key: key, asset: id, all: keys, resource: resource, folder: nas ? target.nasPath(for: asset.creationDate) : "",
                                      date: asset.creationDate, name: nas ? NASName.file(resource.originalFilename) : resource.originalFilename))
                }
            }

            return true
        }

        guard !isCut else {
            if sent > 0 {
                record(state) { $0.photos += sent }
            }

            state.recount = true
            return []
        }

        count.done += finished.count
        if whole {
            state.queue.remove(finished)
        }

        if sent > 0 {
            record(state) { $0.photos += sent }
        }

        if whole || complete {
            state.count = count
            state.counted = now
            state.recount = false
            state.voided = false
            if count.left == 0 {
                state.hasRoom()
                state.notice.after(.nothingLeft)
            }

            if let opens = cloud.opens(now: now), count.resting > 0 {
                wake = min(wake, opens)
            }

            lookAgain(state, at: wake)
        }

        return units
    }

    /// A photo as Photos has it now; nil when it was deleted from the iPhone or hidden there.
    private static func asset(_ id: String) -> PHAsset? {
        let options = PHFetchOptions()
        // (said, or Photos chooses them by the kind of the question: an album may hold photos of others)
        options.includeAssetSourceTypes = [.typeUserLibrary, .typeCloudShared, .typeiTunesSynced]
        return PHAsset.fetchAssets(withLocalIdentifiers: [id], options: options).firstObject
    }

    /// Counts what a target misses, when that may have changed, without starting anything. A MatPhoto is counted only once it said what it has
    /// (`BackupLedger.isChecked`): before that every photo would look missing, or one that is not there backed up.
    private func count(_ state: TargetState) {
        guard state.connection.kind == .nas || state.ledger.isChecked else { return }
        _ = plan(state, limit: 0)
    }

    private enum Turn {
        case due
        case resting(until: Date, reason: String?)
        case givenUp(String)
    }

    /// Whether a photo that is not done may go now: it did not fail a moment ago, and its original may be loaded when it lies in iCloud. `inCloud`: how many
    /// newer photos wait for iCloud – behind some of them the others are not even tried (a library kept in iCloud would be read through for nothing).
    private func turn(of asset: String, _ state: TargetState, mayLoad: Bool, inCloud: Int = 0, now: Date) -> Turn {
        switch state.ledger.standing(of: asset, now: now) {
        case .givenUp(let reason):
            return .givenUp(reason)
        case .resting(let until, let reason):
            return .resting(until: until, reason: reason)
        case .due:
            break
        }

        if let rest = state.rests.rest(of: asset, now: now) {
            return .resting(until: rest.until, reason: rest.reason)
        }

        if !mayLoad && (state.inCloud.contains(asset) || inCloud >= Self.cloudProbes) {
            // (in the seconds of a wake nothing is loaded from iCloud, and nothing went wrong)
            return .resting(until: .distantFuture, reason: windows.isOnlyWoken() ? nil : BackupReadProblem.cloud.text)
        }

        return .due
    }

    /// One more look once the first of the resting photos has its turn.
    private func lookAgain(_ state: TargetState, at date: Date) {
        guard date < .distantFuture else { return }
        if let wakeAt = state.wakeAt, wakeAt > Date(), wakeAt <= date {
            return
        }

        state.wakeAt = date
        queue.asyncAfter(deadline: .now() + max(1, date.timeIntervalSinceNow)) {
            guard state.wakeAt == date else { return }
            state.wakeAt = nil
            state.recount = true
            self.go()
        }
    }

    /// Older versions left out the RAW beside a JPEG and called the photo done: once per target, those photos are open again for it.
    private static func reopenForRAW(_ ledger: BackupLedger) {
        guard !ledger.rawChecked else { return }
        for (asset, types) in BackupFiles.alternates(where: ledger.isDone(asset:)) where !ledger.isDone(unit: BackupFiles.key(asset, .alternatePhoto)) {
            ledger.reopen(asset, done: types.filter { $0 != .alternatePhoto }.map { BackupFiles.key(asset, $0) })
        }

        ledger.rawChecked = true
    }

    // MARK: - MatPhoto: the upload session of the system

    /// What an upload task carries (its taskDescription survives a new start of the app).
    private struct Ticket: Codable {
        let target: String?
        let unit: String
        let asset: String
        let all: [String]
        var body: String
        let name: String
        let bytes: Int64?
        /// It may only go in Wi-Fi.
        var wifiOnly: Bool?
        /// `all` names every file of the photo. Older versions left out a RAW: with their tickets the next look says whether the photo is done.
        var whole: Bool?
        /// The last copy of a photo that is gone from the iPhone: how often it did not arrive (`sendAgain`).
        var tries: Int?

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

    /// The iPhone is on mobile data and the target only takes Wi-Fi.
    private func waitsForWiFi(_ state: TargetState) -> Bool {
        guard let path, path.status == .satisfied else { return false }
        return path.isMetered && wifiOnly(state)
    }

    /// Whether originals may be loaded from iCloud for a target now: a network it may use, and iCloud did not fail several times in a row a moment ago.
    private func mayLoadFromCloud(_ state: TargetState) -> Bool {
        guard !cloud.isClosed(), !windows.isOnlyWoken() else { return false }
        // (just started, the network is not known yet)
        guard let path else { return !wifiOnly(state) }
        return path.status == .satisfied && BackupReading.mayLoad(wifiOnly: wifiOnly(state), metered: path.isMetered)
    }

    /// How many more uploads may be prepared for a target now, never more than `parallel` read at once:
    /// - open: many (`BackupAhead`: by what is left and the free space) – the session of the system uploads them at once and after the app was left;
    /// - time in the background: as many as the app sends at once, and a few ready behind them;
    /// - a wake of the session: a few (handed over now they are discretionary for iOS);
    /// - a server that was full: one, which asks whether there is room.
    private func room(_ state: TargetState) -> Int {
        let reading = Self.parallel - state.preparing.count
        if state.ledger.wasFull {
            return max(0, 1 - state.going - state.preparing.count)
        }

        if state.doubtful {
            return max(0, reading - state.going)
        }

        if sendsDirectly {
            return max(0, min(Self.uploadsPerServer + Self.parallel - state.direct.count - state.preparing.count, reading))
        }

        let inFlight = state.going + state.preparing.count
        let ahead: Int
        if foreground {
            let budget = budget(state)
            ahead = BackupOutbox.bytes() < budget.bytes ? budget.files : Self.parallel
        } else {
            // woken by the session: enough to keep it going until the next wake
            ahead = Self.parallel
        }

        return max(0, min(ahead - inFlight, reading))
    }

    private func budget(_ state: TargetState) -> BackupAhead.Budget {
        BackupAhead.budget(left: state.count?.left ?? 0, free: BackupAhead.free())
    }

    /// Goes on with a target in a MatPhoto. Called after every upload, so nothing here takes long: what the device looks like is asked only when something
    /// changed, and the next photos are chosen in a look of its own, one at a time.
    private func fillMatPhoto(_ state: TargetState) {
        // (the target may be gone, stopped or paused by then)
        guard isCurrent(state), mayGo(state) else { return }
        guard let account = Connections.account(state.connection), state.target.library != nil else {
            state.halt = BackupStop.signedOut
            publish()
            return
        }

        // first the device (registered again when what it backs up or its name changed), then once what MatPhoto has already – never both at a time: what
        // one MatPhoto has must not count for another one that answers under the address by now
        guard !state.checkingKnown else { return }
        if state.device == nil || state.registered == nil || !state.compared {
            let body = state.target.deviceBody(albumNames: state.target.albumNames())
            guard state.device != nil, state.registered == body else {
                if state.recount {
                    // what went before is known without MatPhoto, which may be out of reach
                    count(state)
                }

                register(state, body, account: account)
                return
            }

            state.compared = true
        }

        guard state.ledger.isChecked else {
            checkKnown(state, account: account)
            return
        }

        guard !state.looking else { return }
        state.looking = true
        guard !state.adoptedSession else {
            // (never at once: a photo that fails in `prepare` comes back here in the middle of the plan)
            queue.async { self.look(state) }
            return
        }

        session.getAllTasks { tasks in
            self.queue.async {
                self.adopt(tasks, state)
                state.adoptedSession = true
                self.look(state)
            }
        }
    }

    /// The uploads of a target the session of the system has are on their way. (Asked on the queue: one that ended meanwhile is none any more.)
    private func adopt(_ tasks: [URLSessionTask], _ state: TargetState) {
        for task in tasks where task.state == .running || task.state == .suspended {
            guard let ticket = Ticket.decode(task.taskDescription), ticket.target == state.target.id else { continue }
            state.inFlight.insert(ticket.unit)
            if let begins = task.earliestBeginDate, begins > Date() {
                state.held.insert(ticket.unit)
            }
            if ticket.whole == true {
                state.queue.setFiles(ticket.all, of: ticket.asset)
            }
        }
    }

    /// Asks once per target what an earlier start of the app left with iOS, also while MatPhoto is out of reach: before that nobody can say that nothing is
    /// left (`TargetState.known`).
    private func readUploads() {
        guard !readingUploads, states.values.contains(where: { !$0.uploadsRead }) else { return }
        readingUploads = true
        session.getAllTasks { tasks in
            self.queue.async {
                self.readingUploads = false
                for state in self.states.values where !state.uploadsRead {
                    self.adopt(tasks, state)
                    state.uploadsRead = true
                }

                self.publish()
            }
        }
    }

    /// Chooses the next photos and reads them, as far as there is room. What was true when the look was asked for may have changed since: the target was
    /// switched off, the iPhone connected again.
    private func look(_ state: TargetState) {
        state.looking = false
        guard isCurrent(state), mayGo(state), state.registered != nil, !state.registering, !state.checkingKnown, state.ledger.isChecked,
              let account = Connections.account(state.connection) else {
            checkSettled()
            return
        }

        let room = mayWork || (windows.isWoken() && !brake.isPulled) ? room(state) : 0
        for unit in plan(state, busy: state.inFlight.union(state.preparing), limit: room) {
            prepare(unit, state, account: account)
        }

        publish()
        checkSettled()
    }

    /// `PUT backup/device`: this device into the library of the target, with what it backs up. Until MatPhoto answered nothing is uploaded.
    private func register(_ state: TargetState, _ body: BackupDeviceBody, account: Account) {
        guard !state.registering else { return }
        state.registering = true
        let asked = state.ledger.numbers
        Task.detached(priority: .utility) {
            do {
                let device = try await account.api.registerDevice(body)
                self.queue.async {
                    state.registering = false
                    guard self.isCurrent(state) else { return }
                    state.notice.after(.reached, in: state.pause)
                    self.met(device, state, asked: asked)
                    state.registered = body
                    self.publish()
                    self.fillMatPhoto(state)
                }
            } catch {
                self.queue.async {
                    state.registering = false
                    guard self.isCurrent(state) else { return }
                    self.deviceError(state, error, account: account)
                }
            }
        }
    }

    /// MatPhoto said who this iPhone is there, and when the last file came. Another MatPhoto than before, or one set back to a backup of its own, does not have
    /// what counts as done here: true = that is asked for again. `asked`: the numbers of before it was asked (a file it took since says nothing).
    @discardableResult
    private func met(_ device: BackupDevice, _ state: TargetState, asked: BackupLedger.Numbers) -> Bool {
        let ledger = state.ledger
        var again = false
        if BackupLedger.isAnotherPlace(remembered: ledger.device, hadFiles: ledger.hadFiles || ledger.numbers.uploaded > 0, device: device) {
            // nothing of what was done is there: MatPhoto is asked what it has, the rest goes once more
            ledger.reset()
            state.registered = nil
            again = true
        } else if ledger.proved, BackupLedger.isRolledBack(asked, device: device) {
            // what went since the backup it was set back to is missing
            ledger.proved = false
            again = true
        }

        if again {
            state.forgetCount()
            state.changed()
        } else {
            ledger.setReported(device.counts.backedUp)
        }

        if ledger.device != device.id {
            ledger.device = device.id
        }

        if device.hasFiles && !ledger.hadFiles {
            ledger.hadFiles = true
        }

        state.device = device
        return again
    }

    /// Asks MatPhoto what it has (`POST backup/known`), each once: of the photos still to do – those uploaded by an earlier installation of the app, or there
    /// already, are done without an upload – and of those that count as done here. What is not there goes again: older versions took the page of a hotspot for
    /// the answer of MatPhoto, and it may have been set back to a backup of its own (`met`). Off the queue of the backup: every photo of the iPhone is looked
    /// at.
    private func checkKnown(_ state: TargetState, account: Account) {
        state.checkingKnown = true
        let ledger = state.ledger
        let target = state.target
        let lastUpload = ledger.numbers.lastUpload
        let device = state.device
        Task.detached(priority: .utility) {
            do {
                // (both before the first question: what MatPhoto says it has need not be asked for once more)
                let open = ledger.knownChecked ? [] : Self.openFiles(of: target, ledger)
                let done = ledger.proved ? [] : Self.doneFiles(ledger)
                // piece by piece: what is known stays so when the app is ended before the last one
                for piece in BackupUploads.pieces(open) {
                    Self.markKnown(try await Self.known(piece, account), in: ledger)
                }

                for piece in BackupUploads.pieces(done) {
                    ledger.reopen(BackupUploads.toReopen(piece, known: try await Self.known(piece, account)))
                }

                self.queue.async {
                    state.checkingKnown = false
                    guard self.isCurrent(state) else { return }
                    state.notice.after(.reached, in: state.pause)
                    ledger.knownChecked = true
                    ledger.proved = true
                    if let device {
                        ledger.setReported(device.counts.backedUp, isChecked: true)
                    }

                    if ledger.numbers.lastUpload == lastUpload {
                        // (it also answers a file it had already, and that moves its date no further: `isRolledBack` would find the same again)
                        ledger.setLastUpload(device?.lastBackupDate)
                    }

                    state.changed()
                    self.fillMatPhoto(state)
                }
            } catch {
                self.queue.async {
                    state.checkingKnown = false
                    guard self.isCurrent(state) else { return }
                    self.deviceError(state, error, account: account)
                }
            }
        }
    }

    private static func known(_ names: [BackupFiles.Name], _ account: Account) async throws -> Set<BackupFiles.Name> {
        let answers = try await account.api.backupKnown(names.map { BackupKnown(asset: $0.asset, resource: $0.resource) })
        return try BackupUploads.known(answers, of: names)
    }

    /// The files of the photos a target still misses.
    private static func openFiles(of target: BackupTarget, _ ledger: BackupLedger) -> [BackupFiles.Name] {
        var photos: [(id: String, files: [BackupFiles.Name])] = []
        forEachAsset(of: target) { asset in
            if !ledger.isDone(asset: asset.localIdentifier) {
                photos.append((asset.localIdentifier, BackupFiles.names(of: asset)))
            }

            return true
        }

        return withRAW(photos)
    }

    /// The files that count as done, of every photo of the iPhone – also of one that is hidden or not in the choice now.
    private static func doneFiles(_ ledger: BackupLedger) -> [BackupFiles.Name] {
        let all = PHAsset.fetchAssets(with: everywhere())
        var photos: [(id: String, files: [BackupFiles.Name])] = []
        for index in 0..<all.count {
            autoreleasepool {
                let asset = all.object(at: index)
                let id = asset.localIdentifier
                let files = BackupFiles.names(of: asset)
                // (a photo that is not done as a whole may have files that are)
                if ledger.isDone(asset: id) || (files + [BackupFiles.name(id, .alternatePhoto)]).contains(where: { ledger.isDone($0) }) {
                    photos.append((id, files))
                }
            }
        }

        return withRAW(photos).filter { ledger.isDone(asset: BackupFiles.asset(of: $0)) || ledger.isDone($0) }
    }

    /// The names of the files photo by photo, with the RAW taken beside a JPEG.
    private static func withRAW(_ photos: [(id: String, files: [BackupFiles.Name])]) -> [BackupFiles.Name] {
        let ids = Set(photos.map(\.id))
        let raw = BackupFiles.alternates { ids.contains($0) }
        return photos.flatMap { photo in raw[photo.id] == nil ? photo.files : photo.files + [BackupFiles.name(photo.id, .alternatePhoto)] }
    }

    /// What MatPhoto has already counts as done: a photo whose every file it has at once, else the files it has. The files of a photo are read for it (a RAW
    /// beside the JPEG shows only there), so this runs off the queue of the backup.
    private static func markKnown(_ known: Set<BackupFiles.Name>, in ledger: BackupLedger) {
        guard !known.isEmpty else { return }
        PHAsset.fetchAssets(withLocalIdentifiers: Array(Set(known.map(BackupFiles.asset(of:)))), options: everywhere()).enumerateObjects { asset, _, _ in
            let id = asset.localIdentifier
            let types = BackupFiles.resources(of: asset).map(\.type)
            let there = types.filter { known.contains(BackupFiles.name(id, $0)) }
            if !types.isEmpty && there.count == types.count {
                ledger.markAsset(id)
                return
            }

            for type in there {
                ledger.markUnit(BackupFiles.key(id, type), duplicate: true)
            }
        }
    }

    /// MatPhoto does not take this iPhone as a whole (`BackupRefusal`): the target stops until the person acts, or it goes on in a minute. `account`: what it
    /// was asked with.
    private func deviceError(_ state: TargetState, _ error: Error, account: Account? = nil) {
        switch BackupRefusal.of(error, knew: state.ledger.device != nil) {
        case .signedOut:
            signedOut(state, sent: account?.api.authorizationHeaders[Self.authorizationField])
        case .stop(let reason):
            state.halt = BackupStop(reason: reason)
            record(state) { $0.add(error: reason) }
            publish()
        case .later(let reason):
            note(state, reason)
            later(state, .sending)
        }

        checkSettled()
    }

    /// MatPhoto refused a key: every target of the connection stops – unless it was one from before the iPhone was connected again (`sent`: what was asked
    /// with). Then the target goes on with the key of now.
    private func signedOut(_ state: TargetState, sent: String?) {
        if BackupUploads.isSignedIn(sent: sent, current: Self.authorization(of: state)) {
            block(connection: state.connection.id, .signedOut)
        } else {
            fillMatPhoto(state)
        }
    }

    /// Writes the file of the photo into the body of an upload and hands it to the session. PhotoKit writes the original into a file of its own
    /// (`writeData`), which goes into the body a piece at a time: `requestData` handed over pieces PhotoKit released only at the end – a large
    /// video stood whole in memory, three at once were gigabytes, and iOS ended the app without a word (9.12.2026).
    private func prepare(_ unit: Unit, _ state: TargetState, account: Account) {
        state.preparing.insert(unit.key)
        let choice = state.choice
        let seen = state.seen
        let mayLoad = mayLoadFromCloud(state)
        let body = BackupOutbox.folder.appendingPathComponent(UUID().uuidString + ".upload")
        let multipart = MultipartBody()
        let writer: MultipartBody.Writer
        do {
            let date = BackupFiles.moment(unit.date)
            let name = BackupFiles.name(unit.asset, unit.resource.type)
            let fields: [(name: String, value: String)] = [("asset", name.asset), ("resource", name.resource)]
                + (date.map { [("takenDate", $0), ("modified", $0)] } ?? [])
            writer = try MultipartBody.Writer(multipart, output: body, fields: fields, fileField: "file", fileName: unit.name,
                                              mimeType: UploadBody.mimeType(of: unit.name))
        } catch {
            state.preparing.remove(unit.key)
            unread(unit, state, .ofCopy(error), mayLoad: mayLoad)
            fillMatPhoto(state)
            return
        }

        let raw = BackupOutbox.folder.appendingPathComponent(UUID().uuidString + ".original")
        // (Photos may give the original the time of the photo: it would look like one left by an earlier start)
        writing.formUnion([body.lastPathComponent, raw.lastPathComponent])
        let fromCloud = Box(false)
        let options = PhotoExport.options(mayLoad: mayLoad, fromCloud: fromCloud)
        let name = BackupFiles.name(unit.asset, unit.resource.type)
        let asks = asksForContent && state.originals.asks()
        let device = state.ledger.device
        PHAssetResourceManager.default().writeData(for: unit.resource, toFile: raw, options: options) { error in
            // (`isThere`: MatPhoto has just this file, nothing goes up)
            func finish(isThere: OriginalHash.File?) {
                var size = isThere?.size ?? 0
                var problem = error.map { BackupReadProblem.of($0, mayLoad: mayLoad) }
                let loaded = problem == nil && fromCloud.value
                if problem == nil, isThere == nil {
                    do {
                        size = try writer.append(contentsOf: raw)
                        try writer.finish()
                    } catch {
                        problem = .ofCopy(error)
                    }
                }

                try? FileManager.default.removeItem(at: raw)
                self.queue.async {
                    self.writing.subtract([body.lastPathComponent, raw.lastPathComponent])
                    state.preparing.remove(unit.key)
                    if loaded {
                        self.cloud.loaded()
                    }

                    guard self.isCurrent(state) else {
                        // switched off or removed while the photo was read
                        writer.cancel()
                        return
                    }

                    // (another choice meanwhile, or a photo that is never backed up now: the next look says what goes)
                    guard problem == nil, state.choice == choice, self.isStillWanted(unit.asset, state, seen: seen) else {
                        writer.cancel()
                        if state.choice == choice, let problem {
                            self.unread(unit, state, problem, mayLoad: mayLoad)
                        }

                        self.fillMatPhoto(state)
                        return
                    }

                    state.notice.after(.read, in: state.pause)
                    self.blame(state.readDoubts.settle(after: unit.asset), state)
                    if isThere != nil {
                        writer.cancel()
                        // (the word of the MatPhoto that was asked: another one may answer under the address by now, and it does not have the file)
                        if state.ledger.device == device {
                            self.arrived(unit.key, of: unit.asset, all: unit.all, state, duplicate: true, bytes: size)
                            // (iOS ends a continued task that shows no progress)
                            self.updateContinued()
                        }
                        self.fillMatPhoto(state)
                        return
                    }

                    guard state.halt != .serverFull else {
                        // full since it was read: it is on the iPhone, and goes when there is room
                        writer.cancel()
                        self.fillMatPhoto(state)
                        return
                    }

                    let wifiOnly = self.wifiOnly(state)
                    var request = account.api.backupFile(contentType: multipart.contentType)
                    request.timeoutInterval = UploadBody.timeout(bytes: size)
                    request.allowMetered(!wifiOnly)
                    // with time in the background the app sends it itself; open (or in a wake) the session of the system takes it – and a large one in the
                    // half minute after leaving, which would not be enough for it
                    let direct = self.sendsDirectly
                        && !BackupAhead.goesToSystem(size: size, isLeaving: self.windows.isLeaving, lying: BackupOutbox.bytes(), budget: self.budget(state))
                    let task = (direct ? self.direct : self.session).uploadTask(with: request, fromFile: body)
                    task.taskDescription = Ticket(target: state.target.id, unit: unit.key, asset: unit.asset, all: unit.all, body: body.lastPathComponent,
                                                  name: unit.name, bytes: size, wifiOnly: wifiOnly, whole: true).encoded
                    task.resume()
                    state.inFlight.insert(unit.key)
                    if direct {
                        state.direct.insert(unit.key)
                    }
                    self.fillMatPhoto(state)
                }
            }

            // the hash and the copy into the body off the queue of the backup (a large video takes seconds), then back to it
            DispatchQueue.global(qos: .utility).async {
                guard error == nil, asks, let file = OriginalHash.of(raw, isVideo: name.resource != "photo") else {
                    finish(isThere: nil)
                    return
                }

                state.originals.ask(.init(name: name, file: file), with: { try await account.api.backupKnown($0, within: 15) }) { isThere in
                    DispatchQueue.global(qos: .utility).async { finish(isThere: isThere ? file : nil) }
                }
            }
        }
    }

    /// Whether MatPhoto is asked by its content for an original that was read (`KnownOriginals`): with the app open, in "Back up in the background", and at the
    /// charger – the seconds iOS gives else are for sending.
    private var asksForContent: Bool {
        windows.foreground || windows.continued != nil
            || (windows.tasks[BackupTrigger.processing.rawValue] != nil && BackupSchedule.current.onlyCharging)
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
            // it went on as a new task (`move`): that one has the unit now
            return
        }

        guard let ticket = Ticket.decode(task.taskDescription) else {
            return
        }

        let firstMatPhoto = refreshStates().first { $0.connection.kind == .matphoto }?.target.id
        guard let target = BackupUploads.target(of: ticket.target, targets: Set(states.keys), firstMatPhoto: firstMatPhoto), let state = states[target] else {
            // its target was switched off or removed
            BackupOutbox.remove(ticket.body)
            return
        }

        let http = task.response as? HTTPURLResponse
        let outcome = error.map(BackupUploads.outcome(of:)) ?? http.map { BackupUploads.outcome(status: $0.statusCode, data: data) } ?? .busy
        state.direct.remove(ticket.unit)
        state.held.remove(ticket.unit)
        if !BackupUploads.keepsBody(outcome, onIPhone: Self.isOnIPhone(ticket.asset)) || !sendAgain(task, ticket, state, after: outcome) {
            BackupOutbox.remove(ticket.body)
            state.inFlight.remove(ticket.unit)
        }

        let refusal = MatAPIError.from(status: http?.statusCode ?? 0, data: data)
        switch outcome {
        case .accepted:
            let duplicate = BackupFileAnswer.accepted(data)?.isDuplicate ?? false
            if !duplicate {
                state.device?.counts.waiting += 1
                state.device?.counts.backedUp += 1
            }

            state.doubtful = false
            state.registeredAgain = false
            arrived(ticket.unit, of: ticket.asset, all: ticket.whole == true ? ticket.all : nil, state, duplicate: duplicate, bytes: ticket.bytes ?? 0,
                    taken: duplicate ? nil : http.flatMap(BackupUploads.date(of:)))
            fillMatPhoto(state)
        case .takenBack, .brokenOff:
            // the next look says what goes
            soon()
        case .foreign:
            // MatPhoto never got the file
            state.doubtful = true
            state.rests.rest(ticket.asset, reason: nil, passing: true)
            note(state, ErrorText.of(MatProblem.otherService))
            later(state, .sending, Self.troublePause)
        case .busy:
            // (a body that broke off halfway MatPhoto describes in its own way)
            let said: Error = http == nil || BackupLedger.brokeOff(refusal.message) ? MatProblem.busy : refusal
            state.rests.rest(ticket.asset, reason: nil, passing: true)
            note(state, ErrorText.of(error ?? said))
            later(state, .sending)
        case .full:
            serverIsFull(state, ticket)
        case .device where http?.statusCode == 401:
            signedOut(state, sent: Self.authorization(in: task.originalRequest))
        case .device:
            // MatPhoto says that the device was removed there (Konto › Geräte), or its library changed: registered again once, then it stops with its words. The
            // uploads refused before MatPhoto answered that say nothing new: their files go again.
            if !state.registeredAgain {
                state.registeredAgain = true
                state.device = nil
                state.registered = nil
                fillMatPhoto(state)
            } else if state.registered != nil {
                deviceError(state, refusal)
            }
        case .refused, .doubt:
            refused(ticket, state, refusal, forGood: outcome == .refused)
        }

        updateContinued()
    }

    /// The server has no room (507). Every further file would travel there for nothing, again and again: the target stops, and what iOS has not begun to send
    /// is taken back – the photos are on the iPhone. One photo asks again when the app is opened, with new time in the background, or after a while; once a
    /// file was taken everything goes on (`TargetState.hasRoom`).
    private func serverIsFull(_ state: TargetState, _ ticket: Ticket) {
        let stop = BackupStop.serverFull
        state.heldReason = stop.reason
        state.ledger.wasFull = true
        // (a large video finds no room where a photo still does: it goes behind the others)
        state.ledger.stumble(ticket.asset)
        guard state.halt == nil else { return }
        state.halt = stop
        record(state) { $0.add(error: stop.reason) }
        publish()
        takeBack(of: state)
        let wait = state.fullWait.ask()
        queue.asyncAfter(deadline: .now() + BackupStop.fullWait) {
            // (tried again meanwhile, and full again: that one has a wait of its own)
            guard state.fullWait.isLatest(wait), self.isCurrent(state), state.halt == stop else { return }
            state.halt = nil
            state.notice.triesAgain(after: stop)
            state.recount = true
            self.go()
        }
    }

    /// The uploads of a target that have not begun, as far as their photos are on the iPhone: the last copy of a photo stays where it is.
    private func takeBack(of state: TargetState) {
        for session in [session, direct] {
            session.getAllTasks { tasks in
                self.queue.async {
                    guard state.halt != nil else { return }
                    let waiting = tasks.filter { ($0.state == .running || $0.state == .suspended) && $0.countOfBytesSent == 0 }.compactMap { task in
                        Ticket.decode(task.taskDescription).flatMap { $0.target == state.target.id ? (task: task, asset: $0.asset) : nil }
                    }
                    // (asked for together: there may be a thousand)
                    let there = Self.onIPhone(Set(waiting.map(\.asset)))
                    for (task, asset) in waiting where there.contains(asset) {
                        task.cancel()
                    }
                }
            }
        }
    }

    /// A file that was not taken. `forGood`: MatPhoto says that it does not take it – a kind it does not know, too large –, and the photo is left out. Else it
    /// may lie with the file, or with something in between: that counts against the photo only once another one was taken. The others go on.
    private func refused(_ ticket: Ticket, _ state: TargetState, _ error: MatAPIError, forGood: Bool) {
        let reason: String
        if error.status == 413 || error.hasOwnMessage {
            reason = ErrorText.of(error) ?? ""
        } else {
            reason = String(localized: "The server does not take this file.")
        }

        state.heldReason = reason
        let message = "\(ticket.name): \(reason)"
        record(state) { $0.failed += 1; $0.add(error: message) }
        if forGood {
            state.ledger.refuse(ticket.asset, reason: message)
            state.recount = true
        } else {
            state.ledger.stumble(ticket.asset)
            state.rests.rest(ticket.asset, reason: message)
            if state.sendDoubts.add(ticket.asset, reason: message, known: state.ledger.hasFailed(ticket.asset)) {
                // several different files in a row: it is not the files
                note(state, error.status == 413 || error.hasOwnMessage ? reason : ErrorText.of(MatProblem.otherService))
                later(state, .sending, Self.troublePause)
            }
        }

        fillMatPhoto(state)
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        // (with a wake after this one what is read then is no longer about this one)
        let wake = wake
        whenSettled {
            if let now = self.wake, wake == nil || wake === now {
                self.endWake(now)
            } else if self.wake == nil, self.run?.trigger == .session {
                self.end(note: nil)
            }
        }
    }

    // MARK: - NAS over SMB

    private func startNAS(_ state: TargetState) {
        guard let account = Connections.nas(state.connection) else {
            state.halt = BackupStop(reason: String(localized: "The NAS is not set up completely."), help: .changeNAS)
            return
        }

        // (a loop that runs counts by itself)
        guard state.nasTask == nil else { return }
        if state.stop == nil {
            // how much is left is known before the NAS answers, which may be in another network
            count(state)
        }

        // with nothing to do it is left asleep, but for a look now and then whether it is still the same one
        let looksOnly = state.stop != nil || (state.open == 0 && !state.lastCopies.contains { state.rests.rest(of: $0.asset) == nil })
        lookAgainForCopies(state)
        guard mayWork, !waitsForWiFi(state), !looksOnly || asksForPlace(state) else { return }
        state.looksOnly = looksOnly
        state.placeAsked = true
        let scratch = scratch
        let pulls = brake.pulls
        state.nasTask = Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            await self.nasLoop(state, account: account, scratch: scratch)
            let cancelled = Task.isCancelled
            self.queue.async {
                state.nasTask = nil
                state.nasOpen = false
                state.looksOnly = false
                state.current = nil
                state.progress = nil
                state.sending = 0
                self.lookAgainForCopies(state)
                // (iOS ended one of several times, or a task with the app open: the loop stopped for it, and the time goes on)
                let cancelled = cancelled || self.brake.pulls != pulls
                if self.isCurrent(state), BackupWindows.restarts(cancelled: cancelled, recount: state.recount, mayWork: self.mayWork) {
                    self.go()
                } else {
                    self.publish()
                }

                self.checkSettled()
            }
        }
    }

    /// Whether a NAS to which nothing goes now is asked if it still has what went there (`NASPlace.isDue`): one time each time the app is opened, gets time or
    /// is back in a network.
    private func asksForPlace(_ state: TargetState) -> Bool {
        guard state.connection.kind == .nas, state.halt == nil, state.albumStop == nil, !state.placeAsked, !state.pause.holds() else { return false }
        return NASPlace.isDue(state.ledger, foreground: foreground)
    }

    /// Runs on the queue and hands the answer to an async caller.
    private func onQueue<T>(_ work: @escaping () -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: work()) }
        }
    }

    /// What happens with a photo of the batch when its turn comes, and once more with each of its files: the time, the network, the choice or the photo may
    /// have changed since.
    private enum Step {
        case send(mayLoad: Bool)
        case skip
        case planAgain
        case end
    }

    /// The loop still has its target, time, and a network it may use.
    private func mayGoOn(_ state: TargetState) -> Bool {
        isCurrent(state) && mayWork && state.stop == nil && !waitsForWiFi(state)
    }

    /// `isRead`: whether the photo has its turn is not asked any more (one of its files could not be read, the others go), only whether it may still go.
    private func step(_ asset: String, _ state: TargetState, choice: Int, seen: Int, isRead: Bool) -> Step {
        guard mayGoOn(state) else { return .end }
        guard state.choice == choice else { return .planAgain }
        let mayLoad = mayLoadFromCloud(state)
        if isRead {
            return isStillWanted(asset, state, seen: seen) ? .send(mayLoad: mayLoad) : .planAgain
        }

        if case .due = turn(of: asset, state, mayLoad: mayLoad, now: Date()) {
            return .send(mayLoad: mayLoad)
        }

        return .skip
    }

    /// What the loop does after a photo.
    private enum Next {
        case goesOn
        case planAgain
        case end
    }

    /// Backs up onto the NAS one photo after the other while there is time – when it still is the one the photos went to so far.
    private func nasLoop(_ state: TargetState, account: NASAccount, scratch: URL) async {
        let nas = NASSession(account: account)
        guard await isSamePlace(nas, state) else {
            await nas.close()
            return
        }

        await clearLeftovers(state, on: nas)
        loop: while !Task.isCancelled {
            // (before every look at the photos: one may also have been deleted between its reading and its turn)
            guard await sendLastCopies(state, onto: nas) else { break }
            let (batch, choice, seen): ([Unit], Int, Int) = await onQueue {
                guard self.isCurrent(state), self.mayWork, state.stop == nil else { return ([], 0, 0) }
                let batch = self.plan(state, limit: 8)
                state.looksOnly = state.looksOnly && batch.isEmpty
                return (batch, state.choice, state.seen)
            }

            if batch.isEmpty {
                break
            }

            // (the files of a photo stand one after the other)
            var rest = batch[...]
            while let asset = rest.first?.asset {
                let files = Array(rest.prefix { $0.asset == asset })
                rest = rest.dropFirst(files.count)
                guard !Task.isCancelled else { break loop }
                let next = await send(files, of: asset, state, choice: choice, seen: seen, onto: nas, scratch: scratch)
                await onQueue {
                    self.tidyOutbox(state)
                    state.sending = 0
                }
                switch next {
                case .goesOn: continue
                case .planAgain: continue loop
                case .end: break loop
                }
            }
        }

        await nas.close()
    }

    /// Opens the connection and looks whether what went there so far is there (`NASPlace`). False: nothing goes there now.
    private func isSamePlace(_ nas: NASSession, _ state: TargetState) async -> Bool {
        let wasLost = state.ledger.place.isLost
        do {
            try await nas.open()
            let isSame = try await NASPlace.isSame(nas, state.ledger)
            return await onQueue {
                guard self.isCurrent(state) else { return false }
                state.notice.after(.reached, in: state.pause)
                state.nasOpen = isSame
                if isSame == wasLost {
                    // it is gone, or there again: what was counted before says nothing any more
                    state.forgetCount()
                    state.changed()
                    if !isSame {
                        self.record(state) { $0.add(error: BackupStop.placeLost.reason) }
                    }
                }

                self.publish()
                return isSame
            }
        } catch {
            await onQueue {
                // (with nothing to do nobody has to know that the NAS is out of reach)
                guard self.isCurrent(state), !state.looksOnly else { return }
                self.nasError(state, NASError.from(error), file: nil)
            }
            return false
        }
    }

    /// Once per target: what earlier versions of the app left in the folders of this iPhone (`NASSession.clearLeftovers`).
    private func clearLeftovers(_ state: TargetState, on nas: NASSession) async {
        guard !state.ledger.leftoversRemoved else { return }
        let folder = await onQueue { state.target.nasPath(for: nil) }
        do {
            try await nas.clearLeftovers(below: nas.path(folder))
            state.ledger.leftoversRemoved = true
        } catch let error as NASError where error.kind == .notFound {
            // nothing was backed up there yet
            state.ledger.leftoversRemoved = true
        } catch {
            // the next time
        }
    }

    /// A photo with everything that belongs to it (the video of a Live Photo, a RAW) onto the NAS: first its files are read, then they go there under one
    /// number. A file that could not be read keeps none of the others here.
    private func send(_ units: [Unit], of asset: String, _ state: TargetState, choice: Int, seen: Int, onto nas: NASSession, scratch: URL) async -> Next {
        let mayLoad: Bool
        switch await onQueue({ self.step(asset, state, choice: choice, seen: seen, isRead: false) }) {
        case .send(let allowed): mayLoad = allowed
        case .skip: return .goesOn
        case .planAgain: return .planAgain
        case .end: return .end
        }

        var files: [ReadFile] = []
        var read: [URL] = []
        defer {
            // (most lie in the outbox by now: what becomes of those says `tidyOutbox`)
            for url in read {
                try? FileManager.default.removeItem(at: url)
            }
        }

        let outbox = await onQueue { NASOutbox(target: state.target.id) }
        for unit in units {
            let url = scratch.appendingPathComponent(UUID().uuidString).appendingPathExtension((unit.name as NSString).pathExtension)
            await onQueue {
                state.current = unit.name
                state.progress = 0
                self.publish()
            }

            do {
                let (bytes, fromCloud) = try await PhotoExport.write(unit.resource, to: url, date: unit.date, mayLoad: mayLoad)
                read.append(url)
                let item = NASOutbox.Item(key: unit.key, asset: unit.asset, all: unit.all, folder: unit.folder, name: unit.name, file: url.lastPathComponent)
                files.append((item, outbox.take(url, as: item), bytes))
                await onQueue {
                    if fromCloud {
                        self.cloud.loaded()
                    }

                    state.notice.after(.read, in: state.pause)
                    self.blame(state.readDoubts.settle(after: asset), state)
                }
            } catch {
                try? FileManager.default.removeItem(at: url)
                let paused = await onQueue { self.unread(unit, state, .of(error, mayLoad: mayLoad), mayLoad: mayLoad) }
                if paused {
                    return .end
                }
            }
        }

        // (their photo may be deleted from the iPhone by now: until they are there this is no "everything is backed up")
        let count = files.count
        await onQueue { state.sending = count }
        return await deliver(files, names: units.map { ($0.key, $0.name) }, state, onto: nas) {
            await self.onQueue { self.step(asset, state, choice: choice, seen: seen, isRead: true) }
        }
    }

    /// The last copies of photos gone from the iPhone (`NASOutbox`) go before anything new. False: nothing goes there for now.
    private func sendLastCopies(_ state: TargetState, onto nas: NASSession) async -> Bool {
        let (outbox, due) = await onQueue {
            self.tidyOutbox(state)
            return (NASOutbox(target: state.target.id), state.lastCopies.filter { state.rests.rest(of: $0.asset) == nil })
        }

        var copies = due
        while let asset = copies.first?.asset {
            let items = copies.filter { $0.asset == asset }
            copies.removeAll { $0.asset == asset }
            let files: [ReadFile] = items.map { item in
                let url = outbox.url(of: item)
                return (item, url, (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0)
            }

            await onQueue {
                state.lastCopies.removeAll { $0.asset == asset }
                state.sending = files.count
                self.publish()
            }

            let next = await deliver(files, names: items.map { ($0.key, $0.name) }, state, onto: nas) {
                await self.onQueue { self.mayGoOn(state) ? .send(mayLoad: false) : .end }
            }
            await onQueue {
                if case .end = next, state.pause.holds(.sending) {
                    // (it may be the one file at which the connection breaks off each time: the others go before its next try)
                    state.rests.rest(asset, reason: nil, passing: true)
                }

                self.tidyOutbox(state)
                state.sending = 0
                self.publish()
            }
            if case .end = next {
                return false
            }
        }

        return !Task.isCancelled
    }

    /// Of the files read for a NAS the last copies: not there, and their photos are gone from the iPhone (`NASOutbox.isLastCopy`).
    private func lastCopies(of state: TargetState) -> [NASOutbox.Item] {
        let items = NASOutbox(target: state.target.id).items()
        guard !items.isEmpty else { return [] }
        let never = NotBackedUp.load().assetIDs()
        return items.filter {
            NASOutbox.isLastCopy(isThere: state.ledger.isDone(unit: $0.key), onIPhone: Self.isOnIPhone($0.asset), isUnwanted: never.contains($0.asset))
        }
    }

    /// Between two photos: what arrived goes from the outbox, and what can be read again; the last copies stay. (Only in the loop of the target: while a photo
    /// is sent its files lie there too.)
    private func tidyOutbox(_ state: TargetState) {
        let outbox = NASOutbox(target: state.target.id)
        guard isCurrent(state) else {
            // the target goes to another place meanwhile and has a state of its own, or it was switched off
            if let now = states[state.target.id] {
                now.lastCopies = lastCopies(of: now)
            } else if !BackupTargets.all().contains(where: { $0.id == state.target.id && $0.enabled }) {
                outbox.removeAll()
            }
            return
        }

        state.lastCopies = lastCopies(of: state)
        for item in outbox.items() where !state.lastCopies.contains(item) {
            outbox.remove(item)
        }
    }

    /// One more look once the first of the last copies that rest has its turn.
    private func lookAgainForCopies(_ state: TargetState) {
        guard isCurrent(state), let next = state.lastCopies.compactMap({ state.rests.rest(of: $0.asset)?.until }).min() else { return }
        lookAgain(state, at: next)
    }

    /// A file that was read, and where it lies now.
    private typealias ReadFile = (item: NASOutbox.Item, url: URL, bytes: Int64)

    /// The files of a photo that were read go onto the NAS, under one number. `names`: all of its files that were to go; `mayGo` is asked before each of them.
    private func deliver(_ files: [ReadFile], names: [(key: String, name: String)], _ state: TargetState, onto nas: NASSession,
                         mayGo: () async -> Step) async -> Next {
        var number: Int?
        for file in files {
            guard !Task.isCancelled else { return .end }
            switch await mayGo() {
            case .send, .skip: break
            case .planAgain: return .planAgain
            case .end: return .end
            }

            do {
                if number == nil {
                    let sizes: [(name: String, size: UInt64?, file: URL?)] = names.map { file in
                        let read = files.first { $0.item.key == file.key }
                        return (name: file.name, size: read.map { UInt64($0.bytes) }, file: read?.url)
                    }
                    number = try await self.number(for: sizes, file.item, state, on: nas)
                }

                let duplicate = try await put(file.url, file.item, number: number ?? 1, state, onto: nas)
                await onQueue {
                    guard self.isCurrent(state) else { return }
                    state.sending -= 1
                    self.arrived(file.item.key, of: file.item.asset, all: file.item.all, state, duplicate: duplicate, bytes: file.bytes)
                    self.updateContinued()
                    self.publish()
                }
            } catch {
                return await onQueue { self.unsent(file.item, state, NASError.from(error)) } ? .goesOn : .end
            }
        }

        return .goesOn
    }

    /// The number the files of a photo get on the NAS. One of several files keeps it (`BackupLedger.number`), so that a file that goes later stays with the
    /// others; without a remembered one those that went before have none in their names.
    private func number(for files: [(name: String, size: UInt64?, file: URL?)], _ unit: NASOutbox.Item, _ state: TargetState,
                        on nas: NASSession) async throws -> Int {
        guard unit.all.count > 1 else { return 1 }
        if let known = state.ledger.number(of: unit.asset) {
            return known
        }

        guard files.count == unit.all.count else { return 1 }
        let number = try await again(nas) { try await nas.number(for: files, in: nas.path(unit.folder)) }
        if number > 1 {
            state.ledger.setNumber(number, of: unit.asset)
        }

        return number
    }

    /// Puts a file onto the NAS; true = it was there already.
    private func put(_ file: URL, _ unit: NASOutbox.Item, number: Int, _ state: TargetState, onto nas: NASSession) async throws -> Bool {
        try await again(nas) {
            try await nas.put(file, folder: nas.path(unit.folder), name: unit.name, number: number, key: unit.key) { fraction in
                self.queue.async {
                    state.current = unit.name
                    // (of an empty file SMBClient says 0 of 0, which is no number, and turning that into one ends the app)
                    state.progress = fraction.isFinite ? min(max(fraction, 0), 1) : 0
                    self.updateContinued()
                }
            }.duplicate
        }
    }

    /// Something with the NAS – and once more over a new connection when the NAS forgot the session, the connection broke off or a folder went meanwhile.
    private func again<T>(_ nas: NASSession, _ work: () async throws -> T) async throws -> T {
        do {
            return try await work()
        } catch let error as NASError where error.reaction(repeated: false) == .again {
            try await nas.reopen()
            return try await work()
        }
    }

    /// A file the NAS did not take. False = the loop ends: the person has to act, or the NAS is away for now.
    private func unsent(_ unit: NASOutbox.Item, _ state: TargetState, _ error: NASError) -> Bool {
        guard isCurrent(state) else { return false }
        guard error.reaction(repeated: true) == .next else {
            // (a video too large for the room left, or one at which the connection breaks off each time: smaller ones go before it the next time)
            state.ledger.stumble(unit.asset)
            nasError(state, error, file: unit.name)
            return false
        }

        state.heldReason = error.localizedDescription
        let message = "\(unit.name): \(error.localizedDescription)"
        record(state) { $0.failed += 1; $0.add(error: message) }
        state.ledger.stumble(unit.asset)
        state.rests.rest(unit.asset, reason: message)
        guard state.sendDoubts.add(unit.asset, reason: message, known: state.ledger.hasFailed(unit.asset)) else {
            // (one file is no news about the NAS: the history names it, and the target once nothing else is left)
            publish()
            return true
        }

        // several different files in a row: it is the NAS, not the files
        note(state, error.localizedDescription)
        later(state, .sending, Self.troublePause)
        return false
    }

    private func nasError(_ state: TargetState, _ error: NASError, file: String?) {
        let message = error.localizedDescription
        record(state) { $0.add(error: file.map { "\($0): \(message)" } ?? message) }
        if error.stops {
            state.halt = error.stop
            state.ledger.wasFull = error.kind == .full
            publish()
        } else {
            note(state, message)
            later(state, .sending)
        }
    }

    // MARK: - what went, and what did not

    /// A file is at its target. `all` = every file of its photo (nil: not known, the next look says whether the photo is done).
    /// `taken`: MatPhoto took it as a new one, at this moment of its clock.
    private func arrived(_ unit: String, of asset: String, all: [String]?, _ state: TargetState, duplicate: Bool, bytes: Int64, taken: Date? = nil) {
        let ledger = state.ledger
        ledger.markUnit(unit, duplicate: duplicate, bytes: bytes, taken: taken)
        if !duplicate {
            state.sent.insert(asset)
        }

        var photos = 0
        if let all, !ledger.isDone(asset: asset), all.allSatisfy(ledger.isDone(unit:)) {
            ledger.markAsset(asset)
            state.count?.finishOne()
            photos = state.sent.remove(asset) == nil ? 0 : 1
        }

        if state.open == 0 {
            // "everything is backed up" says a look at every photo of the iPhone, not a subtraction
            state.changed()
        }

        state.rests.clear(asset)
        blame(state.sendDoubts.settle(after: asset), state)
        changePause(state) { $0.worked() }
        let event = BackupNotice.arrival(isDuplicate: duplicate, wasFull: ledger.wasFull)
        if event == .arrived {
            state.hasRoom()
        }

        state.notice.after(event, in: state.pause)

        unitsDone += 1
        record(state) {
            if duplicate { $0.duplicates += 1 } else { $0.uploaded += 1; $0.bytes += bytes }
            $0.photos += photos
        }
    }

    /// Another photo went through: these failed on their own account.
    private func blame(_ photos: [String: String], _ state: TargetState) {
        guard !photos.isEmpty else { return }
        state.ledger.fail(photos)
        state.recount = true
    }

    /// A photo that could not be read: it rests, the next ones go on. True = they do not, for now: several in a row failed.
    @discardableResult
    private func unread(_ unit: Unit, _ state: TargetState, _ problem: BackupReadProblem, mayLoad: Bool) -> Bool {
        guard isCurrent(state) else { return true }
        if problem == .cloud, !mayLoad {
            // (nothing failed: it goes when it may be loaded)
            state.inCloud.insert(unit.asset)
            return false
        }

        state.ledger.stumble(unit.asset)
        switch problem {
        case .cloud:
            state.rests.rest(unit.asset, reason: problem.text)
            cloud.failed(unit.asset)
            return false
        case .space, .stopped:
            state.rests.rest(unit.asset, reason: problem.text)
            guard state.readDoubts.add(unit.asset, reason: nil) else { return false }
        case .file:
            let message = "\(unit.name): \(problem.text ?? "")"
            state.rests.rest(unit.asset, reason: message)
            guard Self.asset(unit.asset) != nil else {
                // deleted from the iPhone meanwhile, or hidden there
                return false
            }

            record(state) { $0.failed += 1; $0.add(error: message) }
            guard state.readDoubts.add(unit.asset, reason: message, known: state.ledger.hasFailed(unit.asset)) else { return false }
        }

        note(state, problem.text, .reading)
        later(state, .reading, Self.troublePause)
        return true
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
        BackupStats.shared.add(uploaded: result.uploaded - before.uploaded, bytes: result.bytes - before.bytes, photos: result.photos - before.photos,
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
        run.pending = states.values.compactMap { $0.known?.left }.max()
        self.run = nil
        if run.trigger.isBackground || run.didSomething || note != nil {
            BackupHistory.shared.keep(run)
        }

        BackupStats.shared.flush()
        BackupWakes.note(run)
        if run.pending == 0 || run.photos > 0 { Task { @MainActor in BackupAlerts.shared.looked() } }
        if run.trigger.isBackground, run.photos > 0, BackupTargets.notify {
            Self.notify(run)
        }

        publish()
    }

    private static func notify(_ run: BackupRun) {
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Backup in the background")
        content.body = notificationText(photos: run.photos, limited: PHPhotoLibrary.authorizationStatus(for: .readWrite) == .limited)
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "backup-\(run.id)", content: content, trigger: nil))
    }

    /// `limited`: the app sees only the photos the person selected.
    static func notificationText(photos: Int, limited: Bool) -> String {
        let text = photos == 1 ? String(localized: "1 photo backed up.") : String(localized: "\(photos) photos backed up.")
        return limited ? text + " " + String(localized: "MatPhoto sees only the selected photos.") : text
    }

    /// A run of the app ends once there is nothing left to do while it is open.
    private func checkSettled() {
        guard let run, run.trigger == .app || run.trigger == .manual else { return }
        let busy = states.values.contains { state in
            isWorking(state) || state.going > 0 || state.looking || (state.open > 0 && state.stop == nil && !state.pause.holds())
        }
        if !busy {
            end(note: nil)
        }
    }

    /// Something is read for a target or sent by the app itself now, or its server is asked.
    private func isWorking(_ state: TargetState) -> Bool {
        !state.preparing.isEmpty || !state.direct.isEmpty || state.nasTask != nil || state.registering || state.checkingKnown
    }

    /// Nothing goes to a target for now, but that is over before the time is that iOS gave (nil: nobody knows when that ends): the photos left go then.
    private func waits(_ state: TargetState, until end: Date?) -> Bool {
        guard state.stop == nil, !waitsForWiFi(state) else { return false }
        return state.pause.isWork(waiting: state.count.map { $0.left > 0 } ?? true, next: state.rests.nextPassing(), windowEnd: end)
            || cloud.isWork(resting: (state.count?.resting ?? 0) > 0, windowEnd: end)
    }

    /// Calls `done` once nothing is read, sent by the app itself or to the NAS any more (or the deadline is reached); with `waitForUploads` also once every
    /// photo that has its turn went, or has it when a pause is over. Quiet for two seconds first: between a finished upload and the next one read nothing is
    /// busy for a moment.
    private func whenSettled(waitForUploads: Bool = false, quietSince: Date? = nil, _ done: @escaping () -> Void) {
        let working = states.values.contains(where: isWorking)
        let waiting = waitForUploads && states.values.contains { state in
            state.stop == nil && (state.pause.isBusy(open: state.open, going: state.going, waitsForWiFi: waitsForWiFi(state))
                || waits(state, until: deadline))
        }
        let timeLeft = deadline.map { $0 > Date() } ?? true
        guard timeLeft && !windows.stopping else {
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
            self.libraryChanged = true
            self.libraryChanges += 1
            self.soon(3)
        }
    }

    /// One look at every target after a moment, for a burst of events (new photos, uploads taken back).
    private func soon(_ seconds: Double = 1) {
        guard !refillPending else { return }
        refillPending = true
        queue.asyncAfter(deadline: .now() + seconds) {
            self.refillPending = false
            let library = self.libraryChanged
            self.libraryChanged = false
            if library {
                for state in self.states.values {
                    state.changed()
                }
            }

            self.follow(library ? .library : .uploadsEnded)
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

    private func block(connection: String, _ stop: BackupStop) {
        for state in states.values where state.connection.id == connection {
            state.halt = stop
            record(state) { $0.add(error: stop.reason) }
        }

        publish()
    }

    /// Nothing goes to a target for a while – by default a minute (no network, the server busy).
    private func later(_ state: TargetState, _ cause: BackupPause.Cause, _ seconds: TimeInterval = 60) {
        changePause(state) { $0.begin(cause, for: seconds) }
    }

    /// Its pause is over before its time, whatever began it.
    private func liftPause(_ state: TargetState) {
        changePause(state) { $0.lift() }
        state.notice.after(.triesAgain)
    }

    /// Changes the pause of a target; when the one that holds then is over, it goes on.
    private func changePause(_ state: TargetState, _ change: (inout BackupPause) -> Void) {
        change(&state.pause)
        let end = state.pause.end()
        guard state.pauseEnd != end else { return }
        state.pauseEnd = end
        guard let end else { return }
        queue.asyncAfter(deadline: .now() + max(0, end.timeIntervalSinceNow)) {
            // (lifted meanwhile, or another one holds: that has its own)
            guard state.pauseEnd == end else { return }
            state.pauseEnd = nil
            state.pause.finish()
            state.notice.after(.triesAgain)
            self.go()
        }
    }

    /// What went wrong with everything at a target, for the person (nil: nothing to say).
    private func note(_ state: TargetState, _ message: String?, _ cause: BackupPause.Cause = .sending) {
        if let message {
            state.notice.failed(message, cause)
            if cause == .sending {
                state.heldReason = message
            }
        }

        publish()
    }

    /// What is on its way to a target stands still: there is no network, or only mobile data it may not use.
    private func isHeldUp(_ state: TargetState) -> Bool {
        path.map { $0.status != .satisfied || ($0.isMetered && state.target.wifiOnly) } ?? false
    }

    /// The state of a target for every view that shows it.
    private func shown(_ state: TargetState, limited: Bool) -> TargetStatus {
        let numbers = state.ledger.numbers
        let known = state.known
        let reason = BackupReason.of(known, failure: state.notice.text, waitsForWiFi: waitsForWiFi(state),
                                     heldReason: state.held.isEmpty && state.lastCopies.isEmpty ? nil : state.heldReason)
        let givenUp = state.last?.givenUp ?? state.ledger.givenUp()
        return TargetStatus(counted: known != nil, pending: known?.left ?? 0,
                            running: TargetStatus.running(preparing: state.preparing.count, going: state.going, nasOpen: state.nasOpen && !state.looksOnly,
                                                          isHeldUp: isHeldUp(state)),
                            current: state.current, progress: state.progress, blocked: state.stop?.reason, help: state.stop?.help ?? .tryAgain,
                            lastError: reason?.text, canRetry: state.stop != nil || reason?.canRetry == true, uploaded: numbers.uploaded,
                            duplicates: numbers.duplicates, bytes: numbers.bytes, lastSuccess: numbers.lastSuccess, done: state.ledger.doneAssets,
                            total: known?.total ?? 0, limited: limited, partial: state.ledger.isPartial,
                            missingAlbums: state.missingAlbums, skipped: givenUp.values.sorted(),
                            refused: state.ledger.refused().intersection(givenUp.keys).count, device: state.device,
                            handed: state.queued + state.sending + state.lastCopies.count,
                            direct: state.direct.count + state.sending + state.lastCopies.count)
    }

    /// How far the backup is, over the targets that go on; one that is stopped or was not looked at yet keeps it from saying that everything is done. Nil when
    /// none was ever counted.
    private func estimate(_ history: [BackupRun], limited: Bool) -> BackupEstimate? {
        let running = states.values.filter { $0.stop == nil }
        let counted = running.compactMap { state in BackupEstimate.basis(known: state.known, last: state.count).map { (state, $0) } }
        guard !counted.isEmpty else { return nil }
        return BackupEstimate.make(
            targets: counted.map { state, basis in
                let numbers = state.ledger.numbers
                let count = basis.count
                // (photos that wait for the network or the end of a pause go on by themselves in a moment)
                let isPaused = isHeldUp(state) || waitsForWiFi(state) || waits(state, until: nil)
                return BackupEstimate.Target(pending: count.left, done: count.done, givenUp: count.givenUp.count, resting: isPaused ? 0 : count.resting,
                                             everDone: state.ledger.doneAssets, files: numbers.uploaded, duplicates: numbers.duplicates, bytes: numbers.bytes)
            },
            live: BackupStats.shared.speed(), runs: history, sending: running.reduce(0) { $0 + $1.queued + $1.sending + $1.lastCopies.count },
            moving: running.reduce(0) { $0 + $1.going + $1.sending }, unchecked: counted.count < running.count || counted.contains { $0.1.unchecked },
            stopped: running.count < states.count, limited: limited, partial: running.contains { $0.ledger.isPartial })
    }

    private func publish() {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        let limited = status == .limited
        #if DEBUG
        // the pictures of the App Store: everything is backed up (MATPHOTO_DEMO_STATS=done)
        let targets = ProcessInfo.processInfo.environment["MATPHOTO_DEMO_STATS"] == "done"
            ? states.mapValues { _ in TargetStatus(counted: true, lastSuccess: Date().addingTimeInterval(-240), done: 15_020, total: 15_020) }
            : states.mapValues { shown($0, limited: limited) }
        #else
        let targets = states.mapValues { shown($0, limited: limited) }
        #endif
        let run = run
        let history = BackupHistory.shared.all
        let estimate = estimate(history, limited: limited)
        #if DEBUG
        // the screenshots: a backup under way (MATPHOTO_DEMO_STATS=1)
        let shownEstimate = ProcessInfo.processInfo.environment["MATPHOTO_DEMO_STATS"] == "1"
            ? BackupEstimate(pending: 1_284, done: 13_736, sending: 6, moving: 6, bytesLeft: 4_310_000_000, speed: 6_300_000, live: true) : estimate
        let working = ProcessInfo.processInfo.environment["MATPHOTO_DEMO_STATS"] == "1"
        #else
        let shownEstimate = estimate
        let working = false
        #endif
        let statsVersion = statsVersion
        let offline = path.map { $0.status != .satisfied } ?? false
        let continuedRunning = !windows.showsLiveActivity
        let expensive = path.map { $0.isExpensive || $0.usesInterfaceType(.cellular) } ?? false
        // the widget: every target in the order of the settings, and when their photos were counted
        let counted = states.values.filter { $0.stop == nil && $0.known != nil }.map(\.counted).min() ?? Date()
        // (a MatPhoto that was not asked yet whether it has what went there: older versions may have said "up to date" too soon)
        let voided = states.values.filter { $0.voided || ($0.connection.kind == .matphoto && !$0.ledger.isChecked) }.map(\.target.id)
        let order = BackupTargets.all().map(\.id)
        let widgetTargets = states.values.sorted { (order.firstIndex(of: $0.target.id) ?? .max) < (order.firstIndex(of: $1.target.id) ?? .max) }.map { state in
            let shown = targets[state.target.id] ?? TargetStatus()
            return BackupSummary.Target(id: state.target.id, name: state.connection.name, nas: state.connection.kind == .nas,
                                        pending: state.known?.left, done: shown.done, running: shown.running,
                                        lastSuccess: shown.lastSuccess, blocked: shown.blocked, error: shown.lastError, waiting: state.device?.counts.waiting,
                                        skipped: state.known?.givenUp.count, total: state.known?.total, sending: shown.handed, partial: shown.partial)
        }
        BackupWidgetFeed.shared.update(BackupSummary(updated: counted, allowed: status == .authorized || limited, limited: limited, targets: widgetTargets),
                                       voided: Set(voided))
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
            BackupAlerts.shared.check(shown)
        }

        track()
    }

    /// For the crash reports (`ExitTracker`): an end while iOS gave time in the background is no usual one. So every time that ends is noted, before iOS hears
    /// of it.
    private func track() {
        let working = states.values.reduce(0) { $0 + $1.preparing.count + $1.direct.count + ($1.nasTask == nil ? 0 : 1) }
        ExitTracker.shared.backup(ExitTracker.BackupNote(trigger: run?.trigger.rawValue, working: working, handed: states.values.reduce(0) { $0 + $1.queued },
                                                         pending: states.values.map(\.open).max() ?? 0,
                                                         hasTime: !windows.tasks.isEmpty || windows.continued != nil || wake != nil))
    }

    /// What a target backs up. Of a burst Photos gives the key photo only (`includeAllBurstAssets` is not set; the page of the target says so).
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

    /// The photos of a target as Photos gives them: all of the iPhone in one list, or one list for each of the albums chosen.
    private static func lists(of target: BackupTarget) -> [PHFetchResult<PHAsset>] {
        let options = fetchOptions(target)
        guard !target.albums.isEmpty else { return [PHAsset.fetchAssets(with: options)] }
        var lists: [PHFetchResult<PHAsset>] = []
        PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: target.albums, options: nil).enumerateObjects { collection, _, _ in
            lists.append(PHAsset.fetchAssets(in: collection, options: options))
        }

        return lists
    }

    /// Every photo of a target, newest first, until `body` answers false: all of the iPhone, or those of the albums chosen (a photo in two of them once).
    /// What this iPhone never backs up (`NotBackedUp`: albums and single photos) is left out for every target. Each photo in a pool of its own: a library of
    /// tens of thousands would keep every PHAsset until the end.
    static func forEachAsset(of target: BackupTarget, _ body: (PHAsset) -> Bool) {
        forEachAsset(of: target, until: { false }, body)
    }

    /// `stops` ends it, also while the photos of the albums are collected.
    static func forEachAsset(of target: BackupTarget, until stops: @escaping () -> Bool, _ body: (PHAsset) -> Bool) {
        let lists = lists(of: target)
        let never = NotBackedUp.load().assetIDs()
        guard !target.albums.isEmpty else {
            for result in lists {
                for index in 0..<result.count {
                    guard !stops() else { return }
                    let more = autoreleasepool {
                        let asset = result.object(at: index)
                        return never.contains(asset.localIdentifier) ? true : body(asset)
                    }
                    if !more {
                        return
                    }
                }
            }

            return
        }

        var seen: Set<String> = []
        var assets: [PHAsset] = []
        for result in lists {
            result.enumerateObjects { asset, _, stop in
                guard !stops() else {
                    stop.pointee = true
                    return
                }

                if !never.contains(asset.localIdentifier), seen.insert(asset.localIdentifier).inserted {
                    assets.append(asset)
                }
            }
        }

        guard !stops() else { return }

        assets.sort { ($0.creationDate ?? .distantPast) > ($1.creationDate ?? .distantPast) }
        for asset in assets {
            guard !stops() else { return }
            let more = autoreleasepool { body(asset) }
            if !more {
                return
            }
        }
    }
}

/// Writes the original of a photo into a file (PhotoKit streams it there: a large video is never in memory), with the time it was taken.
enum PhotoExport {
    /// `fromCloud` says afterwards whether the original was loaded from iCloud: only then Photos tells how far it is.
    static func options(mayLoad: Bool, fromCloud: Box<Bool>) -> PHAssetResourceRequestOptions {
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = mayLoad
        options.progressHandler = { _ in fromCloud.value = true }
        return options
    }

    /// `mayLoad`: an original in iCloud may be loaded for it.
    static func write(_ resource: PHAssetResource, to file: URL, date: Date?, mayLoad: Bool) async throws -> (bytes: Int64, fromCloud: Bool) {
        try? FileManager.default.removeItem(at: file)
        let fromCloud = Box(false)
        let options = options(mayLoad: mayLoad, fromCloud: fromCloud)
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
            // the NAS takes the times of the file (MatPhoto and MatPhoto Desktop read the date of a photo without EXIF from it)
            try? FileManager.default.setAttributes([.modificationDate: date, .creationDate: date], ofItemAtPath: file.path)
        }

        let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value ?? 0
        return (size, fromCloud.value)
    }
}

extension URLRequest {
    /// Whether it may go over mobile data, a hotspot and in Low Data Mode.
    mutating func allowMetered(_ allowed: Bool) {
        allowsCellularAccess = allowed
        allowsExpensiveNetworkAccess = allowed
        allowsConstrainedNetworkAccess = allowed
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
        BackupWakes.noteWoken()
        schedule()
        let answer = BackgroundAnswer<Bool> { task.setTaskCompleted(success: $0) }
        // the widgets have their part of every background task: made anew once a day, though nobody opens the app
        let parts = BackgroundParts(2) { answer.give(true) }
        task.expirationHandler = {
            Task { @MainActor in WidgetFeed.shared.breakOff() }
            // the uploads the app sends itself go into the session of the system first – as far as it gets
            BackupService.shared.expire(trigger) { answer.give(false) }
            answer.give(false, after: BackupService.ending, first: { BackupService.shared.lastWords() })
        }
        Task { @MainActor in
            await WidgetFeed.shared.renew()
            parts.finished()
        }

        // the short task follows the schedule itself (the long one asked iOS for the charger): not at the charger, or outside the night = nothing
        if trigger == .refresh {
            let charging = DispatchQueue.main.sync {
                UIDevice.current.isBatteryMonitoringEnabled = true
                return UIDevice.current.batteryState == .charging || UIDevice.current.batteryState == .full
            }

            guard BackupSchedule.current.allowsShortRun(at: Date(), charging: charging) else {
                parts.finished()
                return
            }
        }

        BackupService.shared.runInBackground(trigger, seconds: seconds, isOver: { answer.isGiven }) { parts.finished() }
    }
}
