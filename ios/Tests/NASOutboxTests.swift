@testable import MatPhoto
import XCTest

/// A file read for a NAS whose photo was deleted from the iPhone before it arrived: it was thrown away with the last copy in it, and the target said that
/// everything is backed up.
final class NASOutboxTests: XCTestCase {
    private var folder: URL!
    private var scratch: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("outbox-\(UUID().uuidString)")
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("scratch-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDown() {
        [folder, scratch].forEach { try? FileManager.default.removeItem(at: $0) }
    }

    /// The outbox as a new start of the app finds it.
    private var outbox: NASOutbox { NASOutbox(folder: folder) }

    private func item(_ asset: String, _ file: String) -> NASOutbox.Item {
        NASOutbox.Item(key: "\(asset)|1", asset: asset, all: ["\(asset)|1", "\(asset)|9"], folder: "Imports/Backup iPhone/2026/2026.12", name: "IMG_1.MOV",
                       file: file)
    }

    private func read(_ asset: String, _ content: String = "film") throws -> (item: NASOutbox.Item, url: URL) {
        let url = scratch.appendingPathComponent("\(asset).MOV")
        try Data(content.utf8).write(to: url)
        return (item(asset, url.lastPathComponent), url)
    }

    func testOnlyAFileNobodyElseHasIsALastCopy() {
        XCTAssertTrue(NASOutbox.isLastCopy(isThere: false, onIPhone: false))
        XCTAssertFalse(NASOutbox.isLastCopy(isThere: true, onIPhone: false), "it arrived")
        XCTAssertFalse(NASOutbox.isLastCopy(isThere: false, onIPhone: true), "it is read again")
        XCTAssertFalse(NASOutbox.isLastCopy(isThere: false, onIPhone: false, isUnwanted: true), "never backed up")
    }

    /// iOS ends the app while the video goes to the NAS.
    func testAFileOnItsWayIsStillThereAfterANewStart() throws {
        let video = try read("a")
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: video.url.path)
        let url = outbox.take(video.url, as: video.item)
        XCTAssertFalse(FileManager.default.fileExists(atPath: video.url.path), "one copy, not two")
        XCTAssertEqual(outbox.items(), [video.item])
        XCTAssertEqual(outbox.url(of: video.item), url)
        XCTAssertEqual(try Data(contentsOf: url), Data("film".utf8))
        let changed = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
        XCTAssertEqual(changed, date, "the NAS takes the time of the photo from it")

        let photo = try read("b")
        _ = outbox.take(photo.url, as: photo.item)
        XCTAssertEqual(Set(outbox.items().map(\.asset)), ["a", "b"])
        outbox.remove(video.item)
        XCTAssertEqual(outbox.items(), [photo.item])
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        outbox.removeAll()
        XCTAssertEqual(outbox.items(), [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    func testAFileThatCannotBeTakenOverGoesFromWhereItIs() throws {
        try Data().write(to: folder)
        let video = try read("a")
        XCTAssertEqual(outbox.take(video.url, as: video.item), video.url)
        XCTAssertTrue(FileManager.default.fileExists(atPath: video.url.path))
        XCTAssertEqual(outbox.items(), [])
    }

    func testANoteWithoutItsFileIsNoCopy() throws {
        let video = try read("a")
        try FileManager.default.removeItem(at: outbox.take(video.url, as: video.item))
        XCTAssertEqual(outbox.items(), [])
    }
}
