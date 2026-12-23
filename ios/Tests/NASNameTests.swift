@testable import MatPhoto
import XCTest

/// The names of the files on a NAS: what it takes, one number for all files of a photo, and the hidden name of a file that is not whole yet.
final class NASNameTests: XCTestCase {
    func testANameANASRefusesIsCleaned() {
        XCTAssertEqual(NASName.file("a:b?.jpg"), "a b.jpg")
        XCTAssertEqual(NASName.file("a\\b.heic"), "a b.heic", "a folder to the NAS")
        XCTAssertEqual(NASName.file("Weihnachten 24/12.jpg"), "Weihnachten 24 12.jpg")
        XCTAssertEqual(NASName.file("???.jpg"), "Photo.jpg", "nothing but the ending is left")
        XCTAssertEqual(NASName.file(".jpg"), "Photo.jpg", "nobody would see a hidden file")
        XCTAssertEqual(NASName.file("Bild 1..."), "Bild 1")
        XCTAssertEqual(NASName.file("a.jp?g"), "a.jpg")
        XCTAssertEqual(NASName.file("a\nb.jpg"), "a b.jpg")
        XCTAssertEqual(NASName.file(""), "Photo")
        XCTAssertEqual(NASName.file(".."), "Photo")
    }

    func testAFineNameStaysAsItIs() {
        for name in ["IMG_0001.HEIC", "IMG_0001 (2).MOV", "Mr. Smith at the lake", "Müller & Söhne – 1.jpeg", "a..b.jpg", "README", "日本.png", "👨‍👩‍👧 am See.jpg"] {
            XCTAssertEqual(NASName.file(name), name)
        }

        // from a Mac "ü" often comes as two characters; SMBClient writes one, and asked for the other the file would not be there
        let decomposed = "Mu\u{308}ller.jpg"
        XCTAssertEqual(Array(NASName.file(decomposed).utf8), Array("M\u{FC}ller.jpg".utf8))
    }

    func testALongNameFitsWithEverythingThatIsAdded() {
        for name in [String(repeating: "x", count: 300) + ".jpg", String(repeating: "ü", count: 200) + ".HEIC", String(repeating: "👨‍👩‍👧", count: 40) + ".mov",
                     String(repeating: "y", count: 250), "z." + String(repeating: "e", count: 260)] {
            let file = NASName.file(name)
            XCTAssertEqual(NASName.file(file), file)
            XCTAssertGreaterThan(file.utf8.count, 200)
            for made in [file, NASName.numbered(file, NASName.numbers), NASName.part(file, key: "a|1")] {
                XCTAssertLessThanOrEqual(made.utf8.count, 255, made)
            }
        }

        XCTAssertTrue(NASName.file(String(repeating: "x", count: 300) + ".jpg").hasSuffix("x.jpg"))
        let family = NASName.file(String(repeating: "👨‍👩‍👧", count: 40) + ".mov")
        XCTAssertTrue(family.dropLast(4).allSatisfy { $0 == "👨‍👩‍👧" }, "no half characters")
    }

    func testANameTakenOnTheNASGetsANumber() {
        XCTAssertEqual(NASName.numbered("IMG_1.HEIC", 1), "IMG_1.HEIC")
        XCTAssertEqual(NASName.numbered("IMG_1.HEIC", 2), "IMG_1 (2).HEIC")
        XCTAssertEqual(NASName.numbered("README", 3), "README (3)")
        XCTAssertEqual(NASName.numbered("Mr. Smith at the lake", 2), "Mr. Smith at the lake (2)")
    }

    // MARK: - one number for a photo and its video

    /// The number for a Live Photo of 10 and 20 bytes in a folder with these files.
    private func number(_ there: [String: UInt64], sizes: [UInt64?] = [10, 20]) async throws -> Int? {
        let files = zip(["IMG_1.HEIC", "IMG_1.MOV"], sizes).map { (name: $0.0, size: $0.1) }
        return try await NASName.number(for: files) { there[$0] }
    }

    func testAPhotoAndItsVideoGetTheSameNumber() async throws {
        func check(_ there: [String: UInt64], _ expected: Int?, _ message: String, line: UInt = #line) async throws {
            let number = try await number(there)
            XCTAssertEqual(number, expected, message, line: line)
        }

        try await check([:], 1, "both names are free")
        try await check(["IMG_1.HEIC": 11], 2, "the photo of another iPhone: its video must not go beside that one")
        try await check(["IMG_1.MOV": 21], 2, "the video of another one")
        try await check(["IMG_1.HEIC": 10, "IMG_1.MOV": 20], 1, "both are there already")
        try await check(["IMG_1.HEIC": 10], 1, "the photo went, the video did not")
        try await check(["IMG_1.HEIC": 11, "IMG_1 (2).MOV": 22], 3, "one number for both")
        try await check(["IMG_1.HEIC": 11, "IMG_1 (2).HEIC": 10, "IMG_1 (2).MOV": 20], 2, "there already, with a number")
        try await check(Dictionary(uniqueKeysWithValues: (1...50).map { (NASName.numbered("IMG_1.MOV", $0), 1) }), nil, "all are taken")

        let unread = try await number(["IMG_1.MOV": 20], sizes: [10, nil])
        XCTAssertEqual(unread, 2, "the size of a video that could not be read is not known: only a free name is safe")
    }

    func testANASThatDoesNotAnswerIsNoFreeName() async {
        do {
            _ = try await NASName.number(for: [("a.jpg", 1)]) { _ in throw NASError(kind: .sessionLost) }
            XCTFail("no number without an answer")
        } catch {
            XCTAssertEqual((error as? NASError)?.kind, .sessionLost)
        }
    }

    // MARK: - files not whole yet

    func testAFileHasTheSameHiddenNameAtEveryTry() {
        let part = NASName.part("IMG_1.HEIC", key: "A/L0/001|1")
        XCTAssertEqual(part, NASName.part("IMG_1.HEIC", key: "A/L0/001|1"))
        XCTAssertNotEqual(part, NASName.part("IMG_1.HEIC", key: "B/L0/001|1"), "the photo of the same name of another iPhone")
        XCTAssertTrue(part.hasPrefix("."))
        XCTAssertTrue(part.hasSuffix(".IMG_1.HEIC.part"))
        XCTAssertTrue(NASName.isPart(part))
    }

    func testOnlyTheHiddenNamesOfTheAppAreHalves() {
        XCTAssertTrue(NASName.isPart(".1A2B3C4D.IMG_1.HEIC.part"), "as older versions named them")
        for name in ["IMG_1.HEIC", "IMG_1.HEIC.part", ".part", ".1A2B3C4D.part", ".1A2B3C4.IMG_1.HEIC.part", ".1A2B3C4X.IMG_1.HEIC.part", ".1A2B3C4D.IMG_1.HEIC",
                     "x.1A2B3C4D.IMG_1.HEIC.part", ".1A2B3C4D.IMG_1.HEIC.part.txt"] {
            XCTAssertFalse(NASName.isPart(name), name)
        }

        XCTAssertEqual(["2026", "2026.12", "Backup", "2026.12 Weihnachten", "26", "2026.1"].filter(NASName.isTime), ["2026", "2026.12"])
    }
}
