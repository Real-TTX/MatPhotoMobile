import Foundation

/// A file that changes with every photo backed up and holds far more than that photo: the history, the numbers of the days. Written whole after every file, a
/// first backup of thousands of photos wrote it thousands of times. It is written at most every few seconds, and at once with `flush`: at the end of a run,
/// before iOS suspends the app. What a target has (`BackupLedger`) is not kept this way: that is written with every file.
final class BundledFile: @unchecked Sendable {
    static let interval: TimeInterval = 5

    private let url: URL?
    private let lock = NSLock()
    /// What goes into it next; nil: it holds the newest.
    private var content: (() -> Data?)?
    private var written = Date.distantPast
    private var planned = false
    /// It is there but did not open (the iPhone was not unlocked yet): it is never replaced by an empty one.
    private var closed = false

    /// Nil: nothing is kept (the tests).
    init(_ url: URL?) {
        self.url = url
        if let url {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
    }

    func read() -> Data? {
        guard let url else { return nil }
        let data = try? Data(contentsOf: url)
        lock.withLock { closed = data == nil && FileManager.default.fileExists(atPath: url.path) }
        return data
    }

    /// Something changed. `content` is asked for the whole file when it is written – at once after a quiet time, else a few seconds later. (Call it without the
    /// lock `content` takes.)
    func changed(_ content: @escaping () -> Data?) {
        guard url != nil else { return }
        lock.withLock {
            self.content = content
            let passed = Date().timeIntervalSince(written)
            guard (0..<Self.interval).contains(passed) else {
                write()
                return
            }

            guard !planned else { return }
            planned = true
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + Self.interval - passed) { self.flush() }
        }
    }

    /// Writes what still waits now.
    func flush() {
        lock.withLock {
            planned = false
            write()
        }
    }

    private func write() {
        guard let url, !closed, let data = content?() else { return }
        written = Date()
        if (try? data.write(to: url, options: .atomic)) != nil {
            content = nil
        }
    }
}
