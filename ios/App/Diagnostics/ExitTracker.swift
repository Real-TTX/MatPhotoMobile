import Foundation
import os
import UIKit

/// What MetricKit reports only a day later, noticed at the next start: a small state file rewritten every `interval` seconds and on every change – the
/// moment, the phase of the app, what is shown, the backup, the memory (`phys_footprint`, `os_proc_available_memory`), the last memory warning. A clean end
/// is marked: in the background without time to work (iOS suspends the app and may end it then – that is how iOS works), `willTerminate`. A state that
/// ended without the mark is the report "ended" at the next start, with its last state: in the foreground mostly iOS ending the app for its memory (jetsam) or
/// a crash, in the background while it had time the background time or the memory running out – or the person swiped it away.
final class ExitTracker: @unchecked Sendable {
    static let shared = ExitTracker(folder: CrashReports.folder)
    /// How often the state is written while the app runs (and on every change).
    static let interval: TimeInterval = 10

    struct State: Codable, Hashable, Sendable {
        enum Phase: String, Codable, Sendable {
            case active, inactive, background
        }

        /// The last time the state was written.
        var at: Date
        /// When this run of the app started.
        var launched: Date
        var phase: Phase
        /// The tab shown last.
        var area: String?
        var backup: BackupNote?
        /// The memory of the app now (`phys_footprint`, what iOS measures against its limit) and the most of this run, in bytes.
        var footprint: UInt64?
        var peakFootprint: UInt64?
        /// What the app may still take before iOS ends it (`os_proc_available_memory`).
        var available: UInt64?
        /// The last memory warning of iOS in this run, how many there were and the memory then.
        var memoryWarning: Date?
        var memoryWarnings: Int?
        var footprintAtWarning: UInt64?
        /// `willTerminate` came: iOS ended the app properly.
        var terminated: Bool?
        var version: String?

        /// The end of the app here would be no surprise: in the background with no time to work (suspended, iOS may reclaim it), or ended properly.
        var clean: Bool {
            terminated == true || (phase == .background && !(backup?.hasTime ?? false))
        }

        var inForeground: Bool { phase != .background }
    }


    /// The backup as the tracker sees it (`BackupService.track`).
    struct BackupNote: Codable, Hashable, Sendable {
        /// What started the run going on now (`BackupTrigger`), nil: none.
        var trigger: String?
        /// Files being read or sent by the app itself now.
        var working: Int
        /// Uploads handed to the upload session of iOS (iOS sends them, also when the app is gone).
        var handed: Int
        var pending: Int
        /// A window gives the app time in the background: the half minute after leaving, a background task, the continued task, a wake of the session.
        var hasTime: Bool
    }

    private let file: URL
    private let queue = DispatchQueue(label: "info.schmoldt.matphoto.exits", qos: .utility)
    private let now: () -> Date
    private let measure: () -> (footprint: UInt64?, available: UInt64?)
    private var state: State

    private var writeScheduled = false
    private var timer: DispatchSourceTimer?
    private var observers: [NSObjectProtocol] = []

    init(folder: URL, now: @escaping () -> Date = Date.init, measure: @escaping () -> (footprint: UInt64?, available: UInt64?) = ExitTracker.memory) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        file = folder.appendingPathComponent("state.json")
        self.now = now
        self.measure = measure
        let start = now()
        state = State(at: start, launched: start, phase: .inactive)
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    // MARK: - The start

    /// The start of the app: the report of the run before when it ended without a clean mark, then the state of this run written.
    @discardableResult
    func launch(phase: State.Phase, version: String?) -> CrashReport? {
        queue.sync {
            let before = (try? Data(contentsOf: file)).flatMap { try? Self.decoder.decode(State.self, from: $0) }
            let start = now()
            state = State(at: start, launched: start, phase: phase, version: version)
            sampleLocked()
            writeLocked()
            return before.flatMap { Self.report(after: $0, now: start) }
        }
    }

    /// The report of a run that left `state` behind: nil when it ended cleanly.
    static func report(after state: State, now: Date) -> CrashReport? {
        guard !state.clean else { return nil }
        return CrashReport(id: "ended-\(Int(state.launched.timeIntervalSince1970))-\(Int(state.at.timeIntervalSince1970))", kind: .ended,
                           date: state.at, received: now, state: state)
    }

    /// The writing every `interval` seconds and the notifications of UIKit (the app only, after `launch`).
    func start() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + Self.interval, repeating: Self.interval, leeway: .seconds(2))
        timer.setEventHandler { [weak self] in
            self?.sampleLocked()
            self?.writeLocked()
        }
        timer.resume()
        self.timer = timer

        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: nil) { [weak self] _ in
            self?.memoryWarning()
        })
        observers.append(center.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: nil) { [weak self] _ in
            self?.terminate()
        })
    }

    // MARK: - Changes

    func phase(_ phase: State.Phase) {
        // going into the background is written before the call returns: iOS may suspend the app right after
        change(now: phase == .background) { $0.phase = phase }
    }

    func shows(_ area: String) {
        change { $0.area = area }
    }

    func backup(_ note: BackupNote) {
        // (without time left iOS may suspend the app right after, and end it days later: that must not look like an end in the middle of the work)
        change(waits: !note.hasTime) { $0.backup = note }
    }

    /// iOS ends the time while the backup is busy and cannot say it itself (`BackupService.lastWords`).
    func timeEnded() {
        change(waits: true) { $0.backup?.hasTime = false }
    }

    func memoryWarning() {
        change(now: true) { state in
            state.memoryWarning = self.now()
            state.memoryWarnings = (state.memoryWarnings ?? 0) + 1
            state.footprintAtWarning = self.measure().footprint
        }
    }

    func terminate() {
        change(now: true) { $0.terminated = true }
    }

    /// The state now (tests).
    var current: State { queue.sync { state } }

    /// Measures and writes now (tests).
    func flush() {
        queue.sync {
            sampleLocked()
            writeLocked()
        }
    }

    // MARK: - Writing

    /// Applies a change; a change of the phase or of the clean mark is written at once (with `waits` or `now` before returning), the rest within a second –
    /// with `now` at once whatever it is.
    private func change(now urgent: Bool = false, waits: Bool = false, _ apply: @escaping (inout State) -> Void) {
        let work = {
            let before = self.state
            apply(&self.state)
            guard self.state != before else { return }
            if urgent || self.state.clean != before.clean || self.state.phase != before.phase {
                self.sampleLocked()
                self.writeLocked()
            } else {
                self.scheduleLocked()
            }
        }

        if urgent || waits {
            queue.sync(execute: work)
        } else {
            queue.async(execute: work)
        }
    }

    private func scheduleLocked() {
        guard !writeScheduled else { return }
        writeScheduled = true
        queue.asyncAfter(deadline: .now() + 1) { [weak self] in
            // written meanwhile (a change of the phase, the timer): nothing left to write
            guard let self, self.writeScheduled else { return }
            self.sampleLocked()
            self.writeLocked()
        }
    }

    private func sampleLocked() {
        let memory = measure()
        state.footprint = memory.footprint
        state.available = memory.available
        if let footprint = memory.footprint {
            state.peakFootprint = max(state.peakFootprint ?? 0, footprint)
        }
    }

    private func writeLocked() {
        writeScheduled = false
        state.at = now()
        if let data = try? Self.encoder.encode(state) {
            try? data.write(to: file, options: .atomic)
        }
    }

    // MARK: - Memory

    /// The memory of the app as iOS counts it against its limit, and what is left until that limit.
    static func memory() -> (footprint: UInt64?, available: UInt64?) {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }

        let available = UInt64(os_proc_available_memory())
        return (result == KERN_SUCCESS ? info.phys_footprint : nil, available > 0 ? available : nil)
    }
}
