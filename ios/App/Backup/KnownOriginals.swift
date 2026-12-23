import Foundation
import MatKit

/// Asks MatPhoto whether it has an original, by its content, before that is uploaded (`backup/known` with `hash` and `size`): on a new iPhone the photos have other
/// ids, and all of them went up again only to be thrown away there. A few files are asked for together. Only "it is in a library" and "it waits there" keep a photo
/// from being uploaded; no answer, another word, or somebody else's page never does: a photo missing on the server is the worst case.
final class KnownOriginals: @unchecked Sendable {
    struct Question: Sendable {
        let name: BackupFiles.Name
        let file: OriginalHash.File
    }

    typealias Ask = @Sendable ([BackupKnown]) async throws -> [BackupKnown]

    /// So many together, or what came within `patience`.
    static let batch = 20
    /// After so many originals in a row it does not have, only one in `sparse` is asked for: the first backup of an iPhone has nothing to find there.
    static let misses = 200
    static let sparse = 20

    private let patience: TimeInterval
    private let lock = NSLock()
    private var waiting: [(question: Question, answer: (Bool) -> Void)] = []
    /// How many times it was asked: the clock of a question sent meanwhile is over, and leaves those after it alone.
    private var round = 0
    private var isRefused = false
    private var missed = 0
    private var skipped = 0

    init(patience: TimeInterval = 0.25) {
        self.patience = patience
    }

    /// Whether the next original is asked for.
    func asks() -> Bool {
        lock.withLock {
            guard !isRefused else { return false }
            guard missed >= Self.misses else { return true }
            skipped += 1
            return skipped % Self.sparse == 0
        }
    }

    /// `answer` is called once, on any thread: true = MatPhoto has the file.
    func ask(_ question: Question, with ask: @escaping Ask, answer: @escaping (Bool) -> Void) {
        let (count, round) = lock.withLock {
            waiting.append((question, answer))
            return (waiting.count, self.round)
        }
        if count >= Self.batch {
            send(round, with: ask)
        } else if count == 1 {
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + patience) { self.send(round, with: ask) }
        }
    }

    private func send(_ round: Int, with ask: @escaping Ask) {
        let items = lock.withLock {
            guard round == self.round else { return [(question: Question, answer: (Bool) -> Void)]() }
            self.round += 1
            defer { waiting = [] }
            return waiting
        }
        guard !items.isEmpty else { return }
        Task.detached(priority: .utility) {
            var there: Set<BackupFiles.Name> = []
            var isAnswered = false
            do {
                there = Self.there(try await ask(items.map { item in
                    BackupKnown(asset: item.question.name.asset, resource: item.question.name.resource, hash: item.question.file.hash, size: item.question.file.size)
                }))
                isAnswered = true
            } catch let error as MatAPIError where [400, 404, 405].contains(error.status) {
                // a MatPhoto that does not know the question: as before
                self.lock.withLock { self.isRefused = true }
            } catch {}

            if isAnswered {
                // (without an answer nobody knows whether it has them)
                self.lock.withLock { self.missed = there.isEmpty ? self.missed + items.count : 0 }
            }

            for item in items {
                item.answer(there.contains(item.question.name))
            }
        }
    }

    /// The files MatPhoto has for sure.
    static func there(_ answers: [BackupKnown]) -> Set<BackupFiles.Name> {
        Set(answers.filter { $0.state == "there" || $0.state == "waiting" }.map { BackupFiles.Name(asset: $0.asset, resource: $0.resource) })
    }
}
