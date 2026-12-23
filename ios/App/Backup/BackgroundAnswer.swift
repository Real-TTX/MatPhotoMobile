import Foundation
import UIKit

/// The answer iOS waits for before it suspends the app: that a background task is done, that the events of the upload session were taken. Given exactly once,
/// whoever is first – the work that finished, or the time that ran out. An app that does not answer in time is ended by iOS, without a report the person sees.
final class BackgroundAnswer<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var answer: ((Value) -> Void)?

    init(_ answer: @escaping (Value) -> Void) {
        self.answer = answer
    }

    var isGiven: Bool {
        lock.withLock { answer == nil }
    }

    /// `first` is done right before, and only when nobody answered yet. True = this was the answer.
    @discardableResult
    func give(_ value: Value, first: () -> Void = {}) -> Bool {
        let answer = lock.withLock {
            defer { self.answer = nil }
            return self.answer
        }
        guard let answer else { return false }
        first()
        answer(value)
        return true
    }

    /// Answers after `seconds` when nobody did: on a queue of its own, whatever the backup is busy with then.
    func give(_ value: Value, after seconds: TimeInterval, first: @escaping @Sendable () -> Void = {}) {
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + seconds) {
            self.give(value, first: first)
        }
    }
}

extension BackgroundAnswer where Value == Void {
    @discardableResult
    func give() -> Bool {
        give(())
    }
}

/// Several things a background task waits for; `done` once the last of them is.
final class BackgroundParts: @unchecked Sendable {
    private let lock = NSLock()
    private var left: Int
    private let done: () -> Void

    init(_ count: Int, _ done: @escaping () -> Void) {
        left = count
        self.done = done
    }

    func finished() {
        let isLast = lock.withLock {
            left -= 1
            return left == 0
        }
        if isLast {
            done()
        }
    }
}

/// Pulled on the thread iOS calls at the moment it ends the time: a walk through tens of thousands of photos stops at the next one, whatever else waits in the
/// queue of the backup.
final class BackgroundBrake: @unchecked Sendable {
    private let lock = NSLock()
    private var pulled = false
    private var count = 0

    var isPulled: Bool {
        get { lock.withLock { pulled } }
        set {
            lock.withLock {
                count += newValue && !pulled ? 1 : 0
                pulled = newValue
            }
        }
    }

    /// How often it was pulled: what began before the last time and ends after it may have stopped for it, though it is released by then.
    var pulls: Int { lock.withLock { count } }
}

/// The half minute iOS gives on request when the app is left.
enum LeavingTime {
    /// Asks for it. The request ends with the answer, or when iOS ends the time (`expired` comes right before, on the main thread; nothing that takes long).
    @MainActor
    static func ask(_ name: String, expired: @escaping @MainActor () -> Void = {}) -> BackgroundAnswer<Void> {
        let id = Box(UIBackgroundTaskIdentifier.invalid)
        let answer = BackgroundAnswer<Void> {
            onMain {
                UIApplication.shared.endBackgroundTask(id.value)
                id.value = .invalid
            }
        }
        id.value = UIApplication.shared.beginBackgroundTask(withName: name) {
            // (iOS calls it on the main thread, and expects the request to have ended when it returns)
            answer.give((), first: { onMain(expired) })
        }
        return answer
    }

    private static func onMain(_ work: @escaping @MainActor () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated(work)
        } else {
            DispatchQueue.main.async { work() }
        }
    }
}
