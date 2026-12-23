import Foundation

/// Work that must not wait for ever. SMBClient has no time limit: a NAS switched off in the middle of a file kept the backup waiting until the app was ended.
enum TimeLimit {
    /// Nothing moved for the whole time allowed.
    struct Passed: Error {}

    /// Runs `work` and gives up on it when it says nothing for `quiet`; every `pulse` starts that time anew, so a large file may take as long as it needs
    /// while it moves. Giving up calls `stop` (which ends what the work waits for) and throws `Passed`; nobody waits for the work any more then.
    /// A cancelled caller still waits for the work, as without a limit: a file broken off halfway would stay on the NAS.
    static func run<T>(quiet: Duration, stop: @escaping () -> Void, _ work: @escaping (_ pulse: @escaping () -> Void) async throws -> T) async throws -> T {
        let priority = Task.currentPriority
        return try await withCheckedThrowingContinuation { continuation in
            let watch = Watch(continuation)
            let limit = Task.detached(priority: priority) {
                while let deadline = watch.deadline(quiet) {
                    if ContinuousClock.now >= deadline {
                        if watch.end(.failure(Passed())) {
                            stop()
                        }
                        return
                    }

                    try? await Task.sleep(until: deadline, clock: .continuous)
                    if deadline.duration(to: .now) > overslept {
                        // iOS had suspended the app meanwhile: the other side gets its time from now on
                        watch.pulse()
                    }
                }
            }

            Task.detached(priority: priority) {
                do {
                    watch.end(.success(try await work { watch.pulse() }))
                } catch {
                    watch.end(.failure(error))
                }

                limit.cancel()
            }
        }
    }

    /// A sleep that ends this much too late: the app was suspended.
    private static let overslept = Duration.seconds(10)

    /// Who waits for the work, and when it moved last. The first end counts.
    private final class Watch<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var waiting: CheckedContinuation<T, Error>?
        private var moved = ContinuousClock.now

        init(_ waiting: CheckedContinuation<T, Error>) {
            self.waiting = waiting
        }

        func pulse() {
            lock.withLock { moved = .now }
        }

        /// When the time is over as it stands now; nil once the work has ended.
        func deadline(_ quiet: Duration) -> ContinuousClock.Instant? {
            lock.withLock { waiting == nil ? nil : moved.advanced(by: quiet) }
        }

        /// False when it had ended already.
        @discardableResult
        func end(_ result: Result<T, Error>) -> Bool {
            let continuation = lock.withLock { () -> CheckedContinuation<T, Error>? in
                defer { waiting = nil }
                return waiting
            }

            continuation?.resume(with: result)
            return continuation != nil
        }
    }
}
