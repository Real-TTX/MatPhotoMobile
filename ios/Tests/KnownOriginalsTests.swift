import MatKit
import XCTest
@testable import MatPhoto

/// What MatPhoto has already is found by its content – by exactly its rule – and only its own clear word keeps a photo from being uploaded.
final class KnownOriginalsTests: XCTestCase {
    // MARK: - the hash

    /// The hashes were made apart from this code with the rule of `MediaIndexer.HashFileAsync`: 64 times a block of 1 MiB (byte i = i * 7 + i / 256) and "MatPhoto!".
    func testTheHashIsThatOfMatPhoto() throws {
        let folder = scratchFolder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let small = folder.appendingPathComponent("small")
        try Data("MatPhoto".utf8).write(to: small)
        let text = "c01b20f4ed305ef6e3e874076f047f06765c0e6c2d704b497e89cf506a2d9aba"
        XCTAssertEqual(OriginalHash.of(small, isVideo: false), .init(hash: text, size: 8))
        XCTAssertEqual(OriginalHash.of(small, isVideo: true)?.hash, text, "a small video goes whole, too")

        let block = Data((0..<1_048_576).map { UInt8(truncatingIfNeeded: $0 * 7 + $0 >> 8) })
        let large = folder.appendingPathComponent("large")
        FileManager.default.createFile(atPath: large.path, contents: nil)
        let handle = try FileHandle(forWritingTo: large)
        for _ in 0..<64 {
            try handle.write(contentsOf: block)
        }

        XCTAssertEqual(OriginalHash.of(large, isVideo: true), .init(hash: "35a477c6d711cfbfc35e7857d6d975474c8efb1e8c7fe956bdefc5e7caecc6a2", size: 67_108_864), "64 MB: still the whole file")
        try handle.write(contentsOf: Data("MatPhoto!".utf8))
        try handle.close()
        XCTAssertEqual(OriginalHash.of(large, isVideo: true),
                       .init(hash: "e06ed1b8d2068fc2eac440dd88766ca274f7671dd2c0ff188b532d0f10aee684", size: 67_108_873), "its size, its first and its last 4 MB")
        XCTAssertEqual(OriginalHash.of(large, isVideo: false)?.hash, "c32b7ae6804f0b559a169e849052a4ee0a3eff6a8a237884a482e6f0b492ea2f", "a photo always whole")
        XCTAssertNil(OriginalHash.of(folder.appendingPathComponent("gone"), isVideo: false))
        let empty = folder.appendingPathComponent("empty")
        try Data().write(to: empty)
        XCTAssertNil(OriginalHash.of(empty, isVideo: false), "any other empty file would pass for it")
    }

    // MARK: - the question

    private func question(_ id: String, resource: String = "photo") -> KnownOriginals.Question {
        .init(name: .init(asset: id, resource: resource), file: .init(hash: "hash-\(id)", size: 7))
    }

    private func answer(_ item: BackupKnown, _ state: String?) -> BackupKnown {
        var copy = item
        copy.state = state
        return copy
    }

    /// Asks for all of them at once; the answers by name, and what was asked.
    private func ask(_ questions: [KnownOriginals.Question], of originals: KnownOriginals = KnownOriginals(patience: 0.05),
                     _ reply: @escaping @Sendable ([BackupKnown]) throws -> [BackupKnown]) -> (there: [String: Bool], calls: [[BackupKnown]]) {
        let calls = Box<[[BackupKnown]]>([])
        let there = Box<[String: Bool]>([:])
        let lock = NSLock()
        let done = expectation(description: "answered")
        done.expectedFulfillmentCount = questions.count
        for item in questions {
            originals.ask(item, with: { items in
                lock.withLock { calls.value.append(items) }
                return try reply(items)
            }) { has in
                lock.withLock { there.value["\(item.name.asset)|\(item.name.resource)"] = has }
                done.fulfill()
            }
        }

        wait(for: [done], timeout: 10)
        return (there.value, calls.value)
    }

    func testAFewAreAskedForTogetherAndOnlyAClearWordCounts() {
        let states = ["a": "there", "b": "waiting", "c": "unknown", "d": "imported", "e": "discarded"]
        let asked = ask(["a", "b", "c", "d", "e", "f"].map { question($0) }) { items in
            // (f is not answered at all)
            items.filter { $0.asset != "f" }.map { self.answer($0, states[$0.asset]) }
        }
        XCTAssertEqual(asked.calls.count, 1)
        XCTAssertEqual(asked.calls.first?.first?.hash, "hash-a")
        XCTAssertEqual(asked.calls.first?.first?.size, 7)
        XCTAssertEqual(asked.there, ["a|photo": true, "b|photo": true, "c|photo": false, "d|photo": false, "e|photo": false, "f|photo": false])
    }

    /// The photo of a Live Photo is there, its video is not: that one goes up.
    func testTheVideoOfALivePhotoIsAskedForItself() {
        let asked = ask([question("a"), question("a", resource: "pairedVideo")]) { items in items.map { self.answer($0, $0.resource == "photo" ? "there" : "unknown") } }
        XCTAssertEqual(asked.there, ["a|photo": true, "a|pairedVideo": false])
    }

    func testWithoutAnAnswerThePhotoGoesUp() {
        let originals = KnownOriginals(patience: 0.05)
        let asked = ask([question("a")], of: originals) { _ in throw URLError(.timedOut) }
        XCTAssertEqual(asked.there, ["a|photo": false])
        XCTAssertTrue(originals.asks(), "the next one may be answered")

        let refused = ask([question("b")], of: originals) { _ in throw MatAPIError(status: 404, message: "") }
        XCTAssertEqual(refused.there, ["b|photo": false])
        XCTAssertFalse(originals.asks(), "an older MatPhoto: as before")
    }

    /// Twenty were sent before their time was over: that time does not send the next ones, one by one and with the question of before.
    func testTheTimeOfAQuestionSentLeavesTheNextOnesAlone() {
        let originals = KnownOriginals(patience: 0.3)
        _ = ask((0..<KnownOriginals.batch).map { question("\($0)") }, of: originals) { items in items.map { self.answer($0, "unknown") } }
        let next = ask([question("next")], of: originals) { items in items.map { self.answer($0, "there") } }
        XCTAssertEqual(next.there, ["next|photo": true])
        XCTAssertEqual(next.calls.count, 1)
    }

    func testAServerThatDoesNotAnswerSaysNothingAboutThePhotos() {
        let originals = KnownOriginals(patience: 0.05)
        _ = ask((0..<KnownOriginals.misses).map { question("\($0)") }, of: originals) { _ in throw URLError(.notConnectedToInternet) }
        XCTAssertEqual((0..<100).filter { _ in originals.asks() }.count, 100)
    }

    func testAFirstBackupDoesNotAskForEveryPhoto() {
        let originals = KnownOriginals(patience: 0.05)
        _ = ask((0..<KnownOriginals.misses).map { question("\($0)") }, of: originals) { items in items.map { self.answer($0, "unknown") } }
        XCTAssertEqual((0..<100).filter { _ in originals.asks() }.count, 5)
        // the older photos of a new iPhone are there: from then on each is asked for
        _ = ask([question("old")], of: originals) { items in items.map { self.answer($0, "there") } }
        XCTAssertEqual((0..<100).filter { _ in originals.asks() }.count, 100)
    }

    func testTheQuestionNamesTheContentAndTheOldOneStaysAsItWas() throws {
        let item = BackupKnown(asset: "a", resource: "photo", hash: "ff", size: 3)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: MatClient.encoder.encode(item)) as? [String: Any])
        XCTAssertEqual(object["hash"] as? String, "ff")
        XCTAssertEqual(object["size"] as? Int, 3)
        let plain = try XCTUnwrap(JSONSerialization.jsonObject(with: MatClient.encoder.encode(BackupKnown(asset: "a", resource: "photo"))) as? [String: Any])
        XCTAssertEqual(Set(plain.keys), ["asset", "resource"])
    }
}
