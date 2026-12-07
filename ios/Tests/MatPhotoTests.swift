import XCTest
@testable import MatPhoto

final class MediaTests: XCTestCase {
    /// A photo as the API for apps sends it (ThixPhoto's docs/MATPHOTO-API.md), with fields the app does not know.
    static let json = """
    {
      "id": "1834", "albumPath": "2024/2024.07.14 Sommer am See", "fileName": "IMG_2041.JPG", "kind": "photo", "isRaw": false, "size": 4821933,
      "modified": "2024-07-14T10:12:05+02:00", "takenDate": "2024-07-14T10:12:05", "width": 6000, "height": 4000,
      "cameraMake": "Canon", "cameraModel": "Canon EOS R6", "lensModel": "RF24-105mm F4 L IS USM",
      "fNumber": 4.0, "exposureTime": 0.004, "iso": 100, "focalLength": 35, "latitude": 53.55, "longitude": 10.0,
      "marks": { "rating": 4, "flag": "pick", "label": "green", "keywords": ["Familie|Julius"], "title": "", "caption": "", "creator": "", "copyright": "",
                 "faces": [ { "x": 0.2, "y": 0.3, "width": 0.12, "height": 0.16, "name": "Lena", "notNames": [] } ] },
      "develop": { "exposure": 0.3 }, "version": "v1", "pictureVersion": "p1", "developRead": true, "contentHash": "abc", "durationMs": null, "video": null
    }
    """

    func testAPhotoOfTheApiIsRead() throws {
        let media = try JSONDecoder().decode(Media.self, from: Data(Self.json.utf8))
        XCTAssertEqual(media.id, "1834")
        XCTAssertEqual(media.day, "2024-07-14")
        XCTAssertFalse(media.isVideo)
        XCTAssertEqual(media.marks?.keywords, ["Familie|Julius"])
        XCTAssertEqual(media.pictureVersion, "p1")
    }

    func testAVideoKnowsItsLength() throws {
        let text = """
        {"id":"9","albumPath":"","fileName":"MOV_1.MOV","kind":"video","takenDate":"2025-01-02T03:04:05.1234567","video":{"durationMs":61000,"play":"direct"}}
        """
        let media = try JSONDecoder().decode(Media.self, from: Data(text.utf8))
        XCTAssertTrue(media.isVideo)
        XCTAssertEqual(media.duration, 61000)
        XCTAssertEqual(media.day, "2025-01-02")
    }
}

final class LibraryTests: XCTestCase {
    private func media(_ id: String, _ taken: String, album: String = "A", name: String? = nil) -> Media {
        let text = """
        {"id":"\(id)","albumPath":"\(album)","fileName":"\(name ?? "IMG_\(id).JPG")","kind":"photo","takenDate":"\(taken)"}
        """
        return try! JSONDecoder().decode(Media.self, from: Data(text.utf8))
    }

    func testChangesReplaceAndRemove() {
        var snapshot = LibrarySnapshot(revision: 10, media: ["1": media("1", "2024-01-01T10:00:00"), "2": media("2", "2024-01-02T10:00:00")])
        let changes = Changes(items: [media("2", "2024-01-02T10:00:00", album: "B"), media("3", "2024-01-03T10:00:00")], deleted: ["1"], albums: ["B"], revision: 14)
        snapshot.apply(changes)
        XCTAssertEqual(Set(snapshot.media.keys), ["2", "3"])
        XCTAssertEqual(snapshot.media["2"]?.albumPath, "B")
        XCTAssertEqual(snapshot.revision, 14)
    }

    func testTheTimelineIsNewestFirstInDays() {
        let first = LibrarySnapshot(revision: 1, media: [
            "1": media("1", "2024-07-14T10:00:00"),
            "2": media("2", "2024-07-14T18:30:00"),
            "3": media("3", "2023-12-24T20:00:00"),
        ], albums: [Album(path: "2024/2024.07.14 See", photoCount: 2), Album(path: "2023/2023.12.24 Weihnachten", photoCount: 1)])
        let second = LibrarySnapshot(revision: 1, media: ["1": media("1", "2024-07-14T12:00:00", album: "Kamerarolle")],
                                     albums: [Album(path: "Kamerarolle", photoCount: 1)])
        let index = LibraryIndex.build([(library: "7", snapshot: first), (library: "8", snapshot: second)])

        XCTAssertEqual(index.items.map(\.id), ["7/2", "8/1", "7/1", "7/3"])
        XCTAssertEqual(index.sections.map(\.id), ["2024-07-14", "2023-12-24"])
        XCTAssertEqual(index.sections[0].items.count, 3)
        XCTAssertNotNil(index.sections[0].date)
        XCTAssertEqual(index.byAlbum["8/Kamerarolle"]?.map(\.id), ["8/1"])
    }

    func testFoldersAboveAlbumsAreShownAndCounted() {
        let folders = LibraryIndex.folders(of: "7", albums: [
            Album(path: "2024/2024.07.14 See", photoCount: 2),
            Album(path: "2024/2024.08.01 Berge", photoCount: 5),
            Album(path: "Kamerarolle", photoCount: 1),
        ])
        let counts = Dictionary(uniqueKeysWithValues: folders.map { ($0.path, $0.photoCount) })
        XCTAssertEqual(counts["2024"], 7)
        XCTAssertEqual(counts["2024/2024.08.01 Berge"], 5)
        XCTAssertEqual(counts["Kamerarolle"], 1)

        let berge = folders.first { $0.path == "2024/2024.08.01 Berge" }
        XCTAssertEqual(berge?.name, "2024.08.01 Berge")
        XCTAssertEqual(berge?.parent, "2024")
        XCTAssertEqual(folders.first { $0.path == "2024" }?.parent, "")
    }
}

final class UploadTests: XCTestCase {
    func testTheAlbumOfABackupHasAFolderPerMonth() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        let date = calendar.date(from: DateComponents(year: 2026, month: 3, day: 9, hour: 12))!
        XCTAssertEqual(UploadBody.albumPath(base: "Kamerarolle", monthly: true, date: date, calendar: calendar), "Kamerarolle/2026.03")
        XCTAssertEqual(UploadBody.albumPath(base: " /iPhone/ Anna / ", monthly: true, date: date, calendar: calendar), "iPhone/Anna/2026.03")
        XCTAssertEqual(UploadBody.albumPath(base: "Kamerarolle", monthly: false, date: date, calendar: calendar), "Kamerarolle")
        XCTAssertEqual(UploadBody.albumPath(base: "", monthly: true, date: date, calendar: calendar), "2026.03")
        XCTAssertEqual(UploadBody.albumPath(base: "Kamerarolle", monthly: true, date: nil, calendar: calendar), "Kamerarolle")
    }

    func testFileKindsGiveTheirMimeType() {
        XCTAssertEqual(UploadBody.mimeType(of: "IMG_1.HEIC"), "image/heic")
        XCTAssertEqual(UploadBody.mimeType(of: "IMG_1.JPG"), "image/jpeg")
        XCTAssertEqual(UploadBody.mimeType(of: "IMG_1.MOV"), "video/quicktime")
        XCTAssertEqual(UploadBody.mimeType(of: "file.unknownkind"), "application/octet-stream")
    }

    func testTheBodyOfAnUploadNamesTheAlbum() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("IMG_1.JPG")
        try Data([0xFF, 0xD8, 0xFF, 0xD9]).write(to: file)

        let made = try UploadBody.make(file: file, fileName: "IMG_1.JPG", albumPath: "Kamerarolle/2026.03", modified: Date(timeIntervalSince1970: 0), in: folder)
        let text = String(decoding: try Data(contentsOf: made.body), as: UTF8.self)
        XCTAssertTrue(made.contentType.hasPrefix("multipart/form-data; boundary="))
        XCTAssertTrue(text.contains("name=\"albumPath\"\r\n\r\nKamerarolle/2026.03\r\n"))
        XCTAssertTrue(text.contains("name=\"modified\"\r\n\r\n1970-01-01T00:00:00Z\r\n"))
        XCTAssertTrue(text.contains("Content-Type: image/jpeg"))
    }
}
