import CoreLocation
import XCTest
@testable import MatPhoto

final class MediaTests: XCTestCase {
    /// A photo as the API for apps sends it (MatPhotoDesktop's docs/MATPHOTO-API.md), with fields the app does not know.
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

    /// A heart, a star, a title: the photo is exchanged where it stands. What comes out is what building everything anew gives.
    func testAPhotoExchangedInTheIndexIsAsIfItWereBuiltAnew() throws {
        func media(_ id: String, _ taken: String, album: String = "A", marks: String = "null", favorite: Bool = false, name: String = "IMG.JPG") -> Media {
            let text = """
            {"id":"\(id)","albumPath":"\(album)","fileName":"\(name)","kind":"photo","takenDate":"\(taken)","marks":\(marks),"favorite":\(favorite)}
            """
            return try! JSONDecoder().decode(Media.self, from: Data(text.utf8))
        }

        /// Everything an index holds, comparable.
        func parts(_ index: LibraryIndex) -> [String] {
            func line(_ item: PhotoItem) -> String { "\(item.id) \(item.media.favorite ?? false) \(item.media.marks?.rating ?? 0) \(item.media.fileName)" }
            return index.items.map(line) + ["-"] + index.sections.flatMap { [$0.id] + $0.items.map(line) } + ["-"] + index.rejected.map(line) + ["-"]
                + index.byAlbum.sorted { $0.key < $1.key }.flatMap { [$0.key] + $0.value.map(line) } + ["-"]
                + index.byID.sorted { $0.key < $1.key }.map { line($0.value) } + index.albums.map(\.id)
        }

        var snapshot = LibrarySnapshot(revision: 1, media: [
            "1": media("1", "2024-07-14T10:00:00"),
            // the same moment and the same name: in the order of their ids
            "2": media("2", "2024-07-14T10:00:00"),
            "3": media("3", "2024-07-14T10:00:00", album: "B"),
            "4": media("4", "2023-12-24T20:00:00"),
            "5": media("5", "2024-07-14T09:00:00", marks: #"{"flag":"reject"}"#),
        ], albums: [Album(path: "A", photoCount: 4), Album(path: "B", photoCount: 1)])
        var index = LibraryIndex.build([(library: "7", snapshot: snapshot)])
        XCTAssertEqual(index.items.map(\.id), ["7/1", "7/2", "7/3", "7/5", "7/4"])

        func exchange(_ media: Media) -> Bool {
            snapshot.media[media.id] = media
            return index.replace(PhotoItem(library: "7", media: media))
        }

        for photo in [media("2", "2024-07-14T10:00:00", favorite: true), media("3", "2024-07-14T10:00:00", album: "B", marks: #"{"rating":4}"#),
                      media("5", "2024-07-14T09:00:00", marks: #"{"flag":"reject","rating":2}"#), media("4", "2023-12-24T20:00:00", marks: #"{"rating":5}"#)] {
            XCTAssertTrue(exchange(photo))
            XCTAssertEqual(parts(index), parts(LibraryIndex.build([(library: "7", snapshot: snapshot)])))
        }

        // what belongs somewhere else now, or was not here: the index has to be built, and is left alone
        let before = parts(index)
        for photo in [media("1", "2024-07-15T10:00:00"), media("1", "2024-07-14T10:00:00", album: "B"), media("1", "2024-07-14T10:00:00", name: "Boot.JPG"),
                      media("1", "2024-07-14T10:00:00", marks: #"{"flag":"reject"}"#), media("9", "2024-07-14T10:00:00")] {
            XCTAssertFalse(index.replace(PhotoItem(library: "7", media: photo)))
            XCTAssertEqual(parts(index), before)
        }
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
        XCTAssertEqual(folders.filter { !$0.isAlbum }.map(\.path), ["2024"], "a folder above albums is none itself")
    }

    /// It ended the app, and at every start again: the albums are kept on the iPhone.
    func testAPathWithoutANameIsNoFolder() {
        let folders = LibraryIndex.folders(of: "7", albums: [Album(path: "/", photoCount: 2), Album(path: "2024/See", photoCount: 3)])
        XCTAssertEqual(Set(folders.map(\.path)), ["2024", "2024/See"])
    }

    /// Photos right in the folder of a library are an album, too; MatPhoto names it with an empty path, often also when nothing lies there. The others do not
    /// count its photos.
    func testThePhotosAtTheTopOfALibraryAreAnAlbum() throws {
        func folders(atTheTop count: Int) -> Set<AlbumEntry> {
            Set(LibraryIndex.folders(of: "7", albums: [Album(path: "", photoCount: count), Album(path: "2024/See", photoCount: 3), Album(path: "Kamerarolle", photoCount: 1)]))
        }

        let others: Set = [AlbumEntry(library: "7", path: "2024", photoCount: 3, isAlbum: false), AlbumEntry(library: "7", path: "2024/See", photoCount: 3),
                           AlbumEntry(library: "7", path: "Kamerarolle", photoCount: 1)]
        XCTAssertEqual(folders(atTheTop: 0), others)
        let all = folders(atTheTop: 2)
        let top = try XCTUnwrap(all.first(where: \.isTop))
        XCTAssertEqual(top, AlbumEntry(library: "7", path: "", photoCount: 2))
        XCTAssertEqual(all.subtracting([top]), others)
        XCTAssertFalse(others.contains(where: \.isTop))
    }
}

/// What the page "Info" says about a photo, also about one with damaged facts.
@MainActor
final class PhotoFactsTests: XCTestCase {
    private func media(_ facts: String) throws -> Media {
        let json = #"{"id":"1","albumPath":"A","fileName":"IMG_1.JPG","kind":"photo","takenDate":"2025-12-24T10:00:00",\#(facts)}"#
        return try JSONDecoder().decode(Media.self, from: Data(json.utf8))
    }

    func testTheExposureIsSaidAsOnACamera() throws {
        XCTAssertEqual(InfoSheet.exposureText(of: try media(#""fNumber":2.8,"exposureTime":0.004,"iso":200,"focalLength":35.2"#)), "ƒ/2.8  1/250 s  ISO 200  35 mm")
        XCTAssertEqual(InfoSheet.exposureText(of: try media(#""exposureTime":2.5"#)), "2.5 s")
        XCTAssertNil(InfoSheet.exposureText(of: try media(#""iso":0"#)))
    }

    func testANumberNoCameraHasIsLeftOut() throws {
        XCTAssertEqual(InfoSheet.exposureText(of: try media(#""exposureTime":1e-30,"iso":200,"focalLength":1e300"#)), "ISO 200")
    }

    func testAPlaceOutsideOfTheWorldIsNone() throws {
        let place = try XCTUnwrap(InfoSheet.place(of: try media(#""latitude":52.5,"longitude":13.4"#)))
        XCTAssertEqual(place.latitude, 52.5)
        XCTAssertEqual(place.longitude, 13.4)
        XCTAssertNil(InfoSheet.place(of: try media(#""latitude":200,"longitude":13.4"#)))
        XCTAssertNil(InfoSheet.place(of: try media(#""latitude":52.5,"longitude":-181"#)))
        XCTAssertNil(InfoSheet.place(of: try media(#""latitude":52.5"#)))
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

    /// The field of the album left empty, or with nothing in it a folder can be called: the album the field shows in grey is meant.
    func testAnAlbumNobodyNamedIsTheOneTheFieldShows() {
        for typed in ["", "   ", "/", " / ", "?", "..."] {
            XCTAssertEqual(AlbumPath.named(typed, or: "Geteilt"), "Geteilt", typed)
        }
        XCTAssertEqual(AlbumPath.named(" Oma / 80 ", or: "Geteilt"), "Oma/80")
    }

    /// The album of the share sheet: a name MatPhoto takes, spelt like the album that is there – both show only after the whole file went up.
    func testSharedPhotosGoIntoTheAlbumThatIsThere() async throws {
        let server = FakeMatPhoto()
        server.add(["1"], album: "Sommer")
        server.add(["2"], album: "Reisen/Paris")
        StubServer.reset()
        StubServer.handler = { server.answer($0) }
        func path(_ typed: String) async throws -> String {
            try await ShareAlbum.path(typed, or: "Geteilt", in: "1", of: StubServer.api)
        }

        for (typed, album) in [("sommer", "Sommer"), ("reisen/Rom ", "Reisen/Rom"), ("Weihnachten 24.12.", "Weihnachten 24.12"), ("Oma: 80", "Oma 80"),
                               ("", "Geteilt"), (" / ", "Geteilt")] {
            let answer = try await path(typed)
            XCTAssertEqual(answer, album, typed)
        }

        // MatPhoto does not answer: no album is guessed, which could be a second one beside it
        server.failing = { _ in .lost() }
        do {
            _ = try await path("sommer")
            XCTFail("the albums are not known")
        } catch {
            XCTAssertNotNil(ErrorText.of(error))
        }
    }

    /// The share sheet offers the album of the last time, but not a field left empty: it did so forever once it was emptied.
    func testAnEmptiedAlbumOfTheShareSheetIsNotKept() throws {
        let name = "ShareAlbumTests"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(" ", forKey: "share.album")
        XCTAssertNil(ShareAlbum.last(in: defaults), "kept by an earlier version")
        ShareAlbum.remember("Oma/80", in: defaults)
        XCTAssertEqual(ShareAlbum.last(in: defaults), "Oma/80")
        ShareAlbum.remember(" / ", in: defaults)
        XCTAssertNil(ShareAlbum.last(in: defaults))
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
        XCTAssertEqual(made.bytes, 4)
    }

    /// A video goes into the body in pieces: none is missing, none doubled.
    func testALargeFileIsWholeInTheBody() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let content = Data((0..<9_500_003).map { UInt8(truncatingIfNeeded: $0 &* 2_654_435_761 >> 13) })
        let file = folder.appendingPathComponent("IMG_2.MOV")
        try content.write(to: file)

        let made = try UploadBody.make(file: file, fileName: "IMG_2.MOV", albumPath: "A", modified: nil, in: folder)
        XCTAssertEqual(made.bytes, 9_500_003)
        let body = try Data(contentsOf: made.body)
        let start = try XCTUnwrap(body.range(of: Data("Content-Type: video/quicktime\r\n\r\n".utf8))).upperBound
        XCTAssertEqual(body[start..<start + content.count], content)
        let boundary = try XCTUnwrap(made.contentType.components(separatedBy: "boundary=").last)
        XCTAssertEqual(String(decoding: body[(start + content.count)...], as: UTF8.self), "\r\n--\(boundary)--\r\n")
        XCTAssertFalse(String(decoding: body[..<start], as: UTF8.self).contains("modified"))

        XCTAssertThrowsError(try UploadBody.make(file: folder.appendingPathComponent("gone.MOV"), fileName: "x.MOV", albumPath: "A", modified: nil, in: folder))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(), ["IMG_2.MOV", made.body.lastPathComponent].sorted(),
                       "a body that failed is not left")
    }

    /// MatPhoto checks and copies a file before it answers: for a video of gigabytes that takes longer than the minute iOS waits, and it went up again and again.
    func testALargeUploadMayWaitLongerForItsAnswer() {
        XCTAssertEqual(UploadBody.timeout(bytes: 0), 300)
        XCTAssertEqual(UploadBody.timeout(bytes: 10_000_000), 300)
        XCTAssertEqual(UploadBody.timeout(bytes: 6_000_000_000), 1200)
        XCTAssertEqual(UploadBody.timeout(bytes: 100_000_000_000), 10_800)
        XCTAssertEqual(UploadBody.longestTimeout, 10_800)
    }

    /// A picture shared without a date of its own was one of today.
    func testASharedFileSaysWhenItWasMade() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("IMG-20190504-WA0001.jpg")
        try Data([0xFF, 0xD8, 0xFF, 0xD9]).write(to: file)
        XCTAssertNil(UploadBody.date(of: file), "just made by the system to hand it over")
        XCTAssertNotNil(UploadBody.date(of: file, now: Date().addingTimeInterval(120)))

        // 4 May 2019, 13:14:15 UTC
        let made = Date(timeIntervalSince1970: 1_556_975_655)
        try FileManager.default.setAttributes([.modificationDate: made], ofItemAtPath: file.path)
        XCTAssertEqual(UploadBody.date(of: file), made)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 0)], ofItemAtPath: file.path)
        XCTAssertNil(UploadBody.date(of: file), "a service without times says 1970")
        XCTAssertNil(UploadBody.date(of: folder.appendingPathComponent("gone.jpg")))

        try FileManager.default.setAttributes([.modificationDate: made], ofItemAtPath: file.path)
        let body = try UploadBody.make(file: file, fileName: file.lastPathComponent, albumPath: "A", modified: UploadBody.date(of: file), in: folder)
        XCTAssertTrue(String(decoding: try Data(contentsOf: body.body), as: UTF8.self).contains("name=\"modified\"\r\n\r\n2019-05-04T13:14:15Z\r\n"))
    }

    /// Two MatPhotos, switched quickly: the answer of the first comes last.
    func testOnlyTheLastQuestionCounts() {
        var asked = LatestRequest()
        let first = asked.ask()
        XCTAssertTrue(asked.isLatest(first))
        let second = asked.ask()
        XCTAssertFalse(asked.isLatest(first))
        XCTAssertTrue(asked.isLatest(second))
    }
}

final class ListAndMarksTests: XCTestCase {
    private func media(_ id: String, _ taken: String, album: String = "A", marks: String = "null", camera: String = "Canon") -> Media {
        let text = """
        {"id":"\(id)","albumPath":"\(album)","fileName":"IMG_\(id).JPG","kind":"photo","takenDate":"\(taken)","cameraMake":"\(camera)","marks":\(marks)}
        """
        return try! JSONDecoder().decode(Media.self, from: Data(text.utf8))
    }

    private func filter(_ json: String) -> SmartFilter {
        try! JSONDecoder().decode(SmartFilter.self, from: Data(json.utf8))
    }

    func testASmartListFiltersLikeMatPhoto() {
        let starred = media("1", "2025-03-01T10:00:00", marks: #"{"rating":4,"flag":"pick","label":"green","keywords":["Familie|Julius"]}"#)
        let plain = media("2", "2024-03-01T10:00:00", album: "Urlaub", camera: "Sony")
        XCTAssertTrue(filter(#"{"minRating":3}"#).matches(starred))
        XCTAssertFalse(filter(#"{"minRating":3}"#).matches(plain))
        XCTAssertTrue(filter(#"{"flag":"pick","label":"green"}"#).matches(starred))
        XCTAssertFalse(filter(#"{"flag":"reject"}"#).matches(starred))
        // a keyword finds its children too (hierarchical keywords)
        XCTAssertTrue(filter(#"{"keyword":"Familie"}"#).matches(starred))
        XCTAssertTrue(filter(#"{"search":"urlaub"}"#).matches(plain))
        XCTAssertTrue(filter(#"{"camera":"sony"}"#).matches(plain))
        XCTAssertFalse(filter(#"{"takenFrom":"2025-01-01","takenTo":null}"#).matches(plain))
        XCTAssertTrue(filter(#"{"takenFrom":"2025-01-01","takenTo":null}"#).matches(starred))
        // empty and unknown fields filter nothing
        XCTAssertTrue(filter(#"{"search":"","minRating":0,"flag":null,"label":null,"keyword":"","camera":"","somethingNew":[1,2]}"#).matches(plain))
    }

    /// "Apple iPhone" found the photos on the pages of MatPhoto and none in the app: there each word may stand somewhere else, also in the lens or the creator, a
    /// keyword only has to begin like that, and of a camera the last word counts.
    func testASmartListSearchesLikeMatPhoto() throws {
        let photo = try JSONDecoder().decode(Media.self, from: Data(#"""
        {"id":"7","albumPath":"2025/Urlaub am Gardasee","fileName":"IMG_0815.HEIC","kind":"photo","takenDate":"2025-07-01T10:00:00","cameraMake":"Apple",
         "cameraModel":"iPhone 15 Pro","lensModel":"back triple camera 6.765mm f/1.78",
         "marks":{"title":"Die Fähre","caption":"Morgens in Riva","creator":"Jérôme","keywords":["Familie|Julius","Boot"]}}
        """#.utf8))
        func finds(_ search: String) -> Bool { filter(#"{"search":"\#(search)"}"#).matches(photo) }
        for search in ["Apple iPhone", "Urlaub Apple", "triple", "jérôme", "gardasee/img_0815", "FÄHRE riva julius", "  boot  "] {
            XCTAssertTrue(finds(search), search)
        }
        for search in ["Apple Nikon", "Urlaub Rom", "Riva Apple Nikon"] {
            XCTAssertFalse(finds(search), search)
        }
        XCTAssertTrue(finds("a b c d e f g h nirgends"), "MatPhoto looks at eight words")
        XCTAssertFalse(finds("a b c d e f g nirgends"))

        for (keyword, isFound) in [("Fam", true), ("familie|jul", true), ("BOOT", true), ("Julius", false), ("oot", false)] {
            XCTAssertEqual(filter(#"{"keyword":"\#(keyword)"}"#).matches(photo), isFound, keyword)
        }
        for (camera, isFound) in [("Apple iPhone 15 Pro", true), ("apple", true), ("Canon Pro", true), ("Apple Nikon", false)] {
            XCTAssertEqual(filter(#"{"camera":"\#(camera)"}"#).matches(photo), isFound, camera)
        }
    }

    func testASmartFilterGoesBackAsItCame() throws {
        let json = #"{"minRating":2,"somethingNew":{"a":[true,null,"x"]}}"#
        let encoded = try JSONEncoder().encode(filter(json))
        XCTAssertEqual(try JSONDecoder().decode(SmartFilter.self, from: encoded), filter(json))
    }

    /// What an older version of the app kept can be read, and is loaded once more: it lacks what that one did not know.
    func testASnapshotOfAnOlderAppCanBeReadAndIsLoadedOnceMore() throws {
        let first = try JSONDecoder().decode(LibrarySnapshot.self, from: Data(#"{"revision":7,"media":{},"albums":[{"path":"A","photoCount":1}]}"#.utf8))
        XCTAssertEqual(first.revision, 7)
        XCTAssertEqual(first.lists, [])
        XCTAssertLessThan(first.schema, LibrarySnapshot.currentSchema)

        // the one before videos were cut
        let second = try JSONDecoder().decode(LibrarySnapshot.self, from: Data(#"""
        {"revision":9,"media":{"9":{"id":"9","albumPath":"A","fileName":"MOV_1.MOV","kind":"video","takenDate":"2025-01-02T03:04:05","favorite":true,
         "video":{"durationMs":61000,"play":"direct"}}},"albums":[{"path":"A","photoCount":1}],"lists":[{"id":"l","name":"Fotobuch","mediaIds":["9"]}],
         "listsLoaded":true,"schema":2}
        """#.utf8))
        XCTAssertEqual(second.media["9"]?.duration, 61_000)
        XCTAssertEqual(second.lists.map(\.name), ["Fotobuch"])
        XCTAssertLessThan(second.schema, LibrarySnapshot.currentSchema)

        let kept = try JSONDecoder().decode(LibrarySnapshot.self, from: JSONEncoder().encode(LibrarySnapshot(revision: 11, media: second.media, lists: second.lists)))
        XCTAssertEqual(kept.media, second.media)
        XCTAssertEqual(kept.schema, LibrarySnapshot.currentSchema)
    }

    func testAChangeOfMarksSendsEveryPart() throws {
        let photo = media("1", "2025-03-01T10:00:00", marks: #"{"rating":4,"flag":"pick","label":"green","keywords":["K"],"title":"T","caption":"C","creator":"Me","copyright":"(c)"}"#)
        var marks = try XCTUnwrap(photo.marks)
        marks.rating = 5
        let sent = try JSONSerialization.jsonObject(with: JSONEncoder().encode(marks)) as? [String: Any]
        XCTAssertEqual(sent?["rating"] as? Int, 5)
        XCTAssertEqual(sent?["keywords"] as? [String], ["K"])
        XCTAssertEqual(sent?["creator"] as? String, "Me")
        XCTAssertEqual(sent?["copyright"] as? String, "(c)")
        XCTAssertNil(sent?["faces"])
    }

    func testListsOfALibraryShowTheirPhotos() {
        let list = PhotoList(id: "l1", name: "Geburtstag", description: nil, mediaIds: ["2", "9", "1"], smartFilter: nil, updateDate: nil)
        let snapshot = LibrarySnapshot(revision: 1, media: ["1": media("1", "2025-01-01T10:00:00"), "2": media("2", "2025-01-02T10:00:00")], albums: [], lists: [list])
        let index = LibraryIndex.build([(library: "7", snapshot: snapshot)])
        XCTAssertEqual(index.lists.map(\.id), ["7/l1"])
        // in the order of the list; a photo the library no longer has is left out
        XCTAssertEqual(list.mediaIds.compactMap { index.byID["7/\($0)"]?.media.id }, ["2", "1"])
    }

    func testAlbumPathsAsTyped() {
        XCTAssertEqual(AlbumPath.clean(" 2026 / Weihnachten /"), "2026/Weihnachten")
        XCTAssertEqual(AlbumPath.clean("  "), "")
        let album = AlbumEntry(library: "1", path: "2024/2024.07.14 See", photoCount: 3)
        XCTAssertEqual(AlbumPath.sibling(of: album, named: "2024.07.14 Gardasee"), "2024/2024.07.14 Gardasee")
        XCTAssertEqual(AlbumPath.sibling(of: AlbumEntry(library: "1", path: "Inbox", photoCount: 0), named: "Eingang"), "Eingang")

        // only what is new is made to fit: the folder is there under its name, and so is an album whose name nobody changed
        let old = AlbumEntry(library: "1", path: "2024./Oma: 80", photoCount: 1)
        XCTAssertEqual(AlbumPath.sibling(of: old, named: " Oma: 80 "), "2024./Oma: 80")
        XCTAssertEqual(AlbumPath.sibling(of: old, named: "Oma: 81."), "2024./Oma 81")
        XCTAssertEqual(AlbumPath.clean("2024./Oma: 80"), "2024./Oma: 80", "a folder to import from is called as it is called")
    }

    /// Names people give their albums and MatPhoto takes for no folder: its pages make them fit, its API only said that the folder is not valid.
    func testANewAlbumGetsANameLikeOnThePagesOfMatPhoto() {
        for (typed, path) in [("Weihnachten 24.12.", "Weihnachten 24.12"), ("Oma: 80", "Oma 80"), ("a  b", "a b"), ("Wo ist das?", "Wo ist das"), ("2026/24.12.", "2026/24.12"),
                              (" 2026 / Sommer /", "2026/Sommer"), ("A \\ B*\"<C>|", "A B C"), ("Tab\tund\nZeile", "Tab und Zeile"), ("usw. . .", "usw"), ("..", ""), (" ?: / ", ""),
                              ("Über uns – 2. Teil", "Über uns – 2. Teil"), ("Gardasee 🏖️", "Gardasee 🏖️")] {
            XCTAssertEqual(AlbumPath.named(typed), path, typed)
        }

        // no longer than MatPhoto takes them, and then neither half a letter nor a dot at the end
        XCTAssertEqual(AlbumPath.named(String(repeating: "a", count: 130)), String(repeating: "a", count: 120))
        XCTAssertEqual(AlbumPath.named(String(repeating: "👨‍👩‍👧", count: 20)), String(repeating: "👨‍👩‍👧", count: 15), "eight units each")
        XCTAssertEqual(AlbumPath.named(String(repeating: "a", count: 118) + ". b"), String(repeating: "a", count: 118))
    }

    /// The album that is there is meant, whatever the case and however its "ü" is written.
    func testAnAlbumIsSpeltLikeTheOneThatIsThere() {
        let known = ["", "2026/See", "2026/see", "Reisen/Paris", "Sommer", "\u{DC}ber uns"]
        for (typed, path) in [("sommer", "Sommer"), ("reisen/Rom", "Reisen/Rom"), ("REISEN/PARIS/Louvre", "Reisen/Paris/Louvre"), ("U\u{308}BER UNS", "\u{DC}ber uns"),
                              ("2026/See", "2026/See"), ("2026/see", "2026/see"), ("Herbst", "Herbst"), ("Herbst/sommer", "Herbst/sommer")] {
            XCTAssertEqual(Array(AlbumPath.spelled(typed, like: known).utf8), Array(path.utf8), typed)
        }
        XCTAssertTrue(AlbumPath.isThere("Reisen", among: known), "a folder above an album")
        XCTAssertTrue(AlbumPath.isThere("Reisen/Paris", among: known))
        for path in ["Reise", "sommer", "Reisen/Paris/Louvre", "U\u{308}ber uns"] {
            XCTAssertFalse(AlbumPath.isThere(path, among: known), path)
        }
    }
}

/// The texts of the app as its tables have them.
final class TextTests: XCTestCase {
    /// The page of MatPhoto with the devices has been called "Devices" since they are backed up; the app still sent people to "Connected apps".
    func testNoTextNamesAPageMatPhotoNoLongerHas() throws {
        var tables = 0
        for (language, kinds) in [("en", ["stringsdict"]), ("de", ["strings", "stringsdict"])] {
            for kind in kinds {
                let file = try XCTUnwrap(Bundle.main.url(forResource: "Localizable", withExtension: kind, subdirectory: nil, localization: language), "\(language) \(kind)")
                let table = try PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil)
                let text = String(decoding: try PropertyListSerialization.data(fromPropertyList: table, format: .xml, options: 0), as: UTF8.self)
                for name in ["Connected apps", "Verbundene Apps"] {
                    XCTAssertFalse(text.localizedCaseInsensitiveContains(name), "\(language) \(kind): \(name)")
                }
                tables += text.contains("Einstellungen › Geräte") ? 1 : 0
            }
        }
        XCTAssertEqual(tables, 1, "where they are now")
    }
}

final class ConnectionAndBackupTests: XCTestCase {
    func testTheAddressOfANASMayCarryAPort() {
        XCTAssertEqual(NASAccount.split("nas.local").host, "nas.local")
        XCTAssertEqual(NASAccount.split("nas.local").port, 445)
        XCTAssertEqual(NASAccount.split("192.168.1.5:4450").port, 4450)
        XCTAssertEqual(NASAccount.split("smb://nas/").host, "nas")
        XCTAssertEqual(NASAccount.split("[fe80::1]:1445").host, "fe80::1")
        XCTAssertEqual(NASAccount.split("[fe80::1]:1445").port, 1445)
        XCTAssertEqual(NASAccount.split(" nas ").host, "nas")
        XCTAssertEqual(NASAccount.split("smb://nas.local:4450/Fotos").host, "nas.local")
        XCTAssertEqual(NASAccount.split("smb://nas.local:4450/Fotos").port, 4450)
    }

    /// "nas.local:445000" ended the app, and "fd00::5" was the port 5 of the host "fd00".
    func testAPortThereIsNotIsNotAsked() {
        for (text, host) in [("nas:0", "nas"), ("nas:70000", "nas"), ("nas:-5", "nas"), ("nas:x", "nas"), ("nas:99999999999999999999", "nas"), ("[::1]:99999", "::1")] {
            XCTAssertEqual(NASAccount.split(text).host, host, text)
            XCTAssertEqual(NASAccount.split(text).port, 445, text)
            XCTAssertFalse(NASAccount.portIsValid(text), text)
        }

        for (text, host, port) in [("fd00::5", "fd00::5", 445), ("fe80::1", "fe80::1", 445), ("[fd00::5]", "fd00::5", 445), ("nas:", "nas", 445), ("", "", 445),
                                   ("nas:1", "nas", 1), ("nas:65535", "nas", 65_535)] {
            XCTAssertEqual(NASAccount.split(text).host, host, text)
            XCTAssertEqual(NASAccount.split(text).port, port, text)
            XCTAssertTrue(NASAccount.portIsValid(text), text)
        }
    }

    /// The NAS gets the layout of MatPhoto's import folders: `Imports/Backup <device>/<YYYY>/<YYYY.MM>`.
    func testANASTargetPutsPhotosIntoTheImportFolderOfTheDevice() throws {
        let target = BackupTarget(connectionID: "c")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/Berlin"))
        let date = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 9)))
        XCTAssertEqual(target.nasPath(for: date, device: "iPhone von Anna", calendar: calendar), "Imports/Backup iPhone von Anna/2026/2026.03")
        XCTAssertEqual(target.nasPath(for: nil, device: "iPhone", calendar: calendar), "Imports/Backup iPhone")
        XCTAssertEqual(target.nasPath(for: date, device: "Anna's 15/Pro: neu?", calendar: calendar), "Imports/Backup Anna's 15 Pro neu/2026/2026.03")
    }

    /// With the Buddhist calendar the photos of 2026 went into a folder 2569.
    func testTheFoldersFollowTheGregorianCalendar() {
        XCTAssertEqual(Calendar.folders.identifier, .gregorian)
        XCTAssertEqual(Calendar.folders.timeZone, .current)
        let date = Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 12))!
        XCTAssertEqual(BackupTarget(connectionID: "c").nasPath(for: date, device: "iPhone"), "Imports/Backup iPhone/2026/2026.12")
        XCTAssertEqual(UploadBody.albumPath(base: "A", monthly: true, date: date), "A/2026.12")
        XCTAssertEqual(BackupStats.key(of: date), "2026-12-10")
    }

    /// Of a burst Photos gives the key photo, unless it is asked for all of them; the page of the target says so.
    func testABurstIsItsKeyPhoto() {
        XCTAssertFalse(BackupService.fetchOptions(BackupTarget(connectionID: "c")).includeAllBurstAssets)
    }

    func testANameBecomesAFolderANASTakes() {
        XCTAssertEqual(DeviceIdentity.folderName("Backup  iPhone "), "Backup iPhone")
        XCTAssertEqual(DeviceIdentity.folderName("a/b\\c:d*e?f\"g<h>i|j"), "a b c d e f g h i j")
        XCTAssertEqual(DeviceIdentity.folderName("iPad..."), "iPad")
        XCTAssertEqual(DeviceIdentity.folderName(" / "), "Backup")
        // as before: another name would be another folder beside the one with the backups so far
        XCTAssertEqual(DeviceIdentity.folderName("👩‍💻 iPhone"), "👩 💻 iPhone")
    }

    /// A target kept by version 0.2 (album, a folder per month, no choice of albums) is read with everything of today.
    func testATargetOfAnOlderVersionIsRead() throws {
        let json = #"{"id":"t","connectionID":"c","enabled":false,"library":"1","album":"Kamerarolle","monthly":true,"includeVideos":false,"wifiOnly":true}"#
        let target = try JSONDecoder().decode(BackupTarget.self, from: Data(json.utf8))
        XCTAssertFalse(target.enabled)
        XCTAssertEqual(target.library, "1")
        XCTAssertEqual(target.albums, [])
        XCTAssertTrue(target.includeScreenshots)
        XCTAssertFalse(target.includeVideos)
        let back = try JSONDecoder().decode(BackupTarget.self, from: JSONEncoder().encode(target))
        XCTAssertEqual(back, target)
    }

    /// The device as MatPhoto's backup answers it (ids as numbers or strings), and what the app sends.
    func testTheDeviceOfMatPhotosBackupIsRead() throws {
        let json = #"{"id":7,"name":"iPhone","library":"1","folder":"Imports/Backup Matthias iPhone","counts":{"backedUp":12,"waiting":5,"imported":7},"lastBackup":"2026-12-07T22:01:00Z","autoSort":true,"other":1}"#
        let device = try JSONDecoder().decode(BackupDevice.self, from: Data(json.utf8))
        XCTAssertEqual(device.id, "7")
        XCTAssertEqual(device.counts.waiting, 5)
        XCTAssertEqual(device.folder, "Imports/Backup Matthias iPhone")
        XCTAssertTrue(device.autoSort)

        let known = try JSONDecoder().decode([BackupKnown].self, from: Data(#"[{"asset":"A/L0/001","resource":"photo","state":"imported","mediaId":42},{"asset":"B","resource":"video","state":"unknown"}]"#.utf8))
        XCTAssertTrue(known[0].isKnown)
        XCTAssertEqual(known[0].mediaId, "42")
        XCTAssertFalse(known[1].isKnown)
        let sent = String(decoding: try JSONEncoder().encode(known[0]), as: UTF8.self)
        XCTAssertFalse(sent.contains("state"), "the question names the file only")

        var target = BackupTarget(connectionID: "c", library: "1")
        target.includeScreenshots = false
        target.since = Date(timeIntervalSince1970: 0)
        let body = target.deviceBody(albumNames: ["Urlaub"])
        XCTAssertEqual(body.library, "1")
        XCTAssertEqual(body.selection.albums, ["Urlaub"])
        let all = String(decoding: try JSONEncoder().encode(BackupTarget(connectionID: "c", library: "1").deviceBody(albumNames: [])), as: UTF8.self)
        XCTAssertTrue(all.contains(#""albums":null"#), "every photo is albums: null")
        // an album chosen that Photos does not have any more is no choice of every photo
        target.albums = ["gone"]
        let gone = String(decoding: try JSONEncoder().encode(target.deviceBody(albumNames: [])), as: UTF8.self)
        XCTAssertTrue(gone.contains(#""albums":[]"#), gone)

        let waiting = try JSONDecoder().decode([ImportWaiting].self, from: Data(#"[{"library":"1","libraryName":"Familie","path":"Imports/Backup Anna iPhone","name":"Backup Anna iPhone","kind":"device","device":"7","deviceName":"iPhone","count":128,"bytes":5,"owned":true}]"#.utf8))
        XCTAssertEqual(waiting.first?.folder, "Imports/Backup Anna iPhone")
        XCTAssertEqual(waiting.first?.device, "7")
        XCTAssertEqual(waiting.first?.count, 128)
        XCTAssertFalse(body.selection.screenshots)
        XCTAssertEqual(body.selection.since, "1970-01-01T00:00:00Z")
    }

    func testARunCountsWhatItDidPerTarget() {
        var run = BackupRun(id: "r", trigger: .session, started: Date())
        XCTAssertFalse(run.didSomething)
        run.results["a"] = BackupRun.Result(uploaded: 2, duplicates: 1, bytes: 300)
        run.results["b"] = BackupRun.Result(uploaded: 1, failed: 1, bytes: 50, errors: ["x"])
        XCTAssertTrue(run.didSomething)
        XCTAssertEqual(run.uploaded, 3)
        XCTAssertEqual(run.duplicates, 1)
        XCTAssertEqual(run.failed, 1)
        XCTAssertEqual(run.bytes, 350)
        XCTAssertTrue(BackupTrigger.session.isBackground)
        XCTAssertFalse(BackupTrigger.manual.isBackground)
    }

    func testTheHistoryKeepsTheNewestRunsAndUpdatesOne() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("history.json")
        let history = BackupHistory(file: file, keepDays: { 7 })
        let start = Date().addingTimeInterval(-3600)
        for index in 0..<(BackupHistory.limit + 5) {
            history.keep(BackupRun(id: "\(index)", trigger: .refresh, started: start.addingTimeInterval(Double(index))))
        }

        XCTAssertEqual(history.all.count, BackupHistory.limit)
        XCTAssertEqual(history.all.first?.id, "\(BackupHistory.limit + 4)")
        var newest = try XCTUnwrap(history.all.first)
        newest.ended = Date()
        newest.results["t"] = BackupRun.Result(uploaded: 4)
        history.keep(newest)
        XCTAssertEqual(history.all.count, BackupHistory.limit)
        XCTAssertEqual(history.all.first?.uploaded, 4)
        // read again from the file
        XCTAssertEqual(BackupHistory(file: file, keepDays: { 7 }).all.first?.uploaded, 4)
        XCTAssertEqual(history.lastBackground?.id, newest.id)
    }

    func testTheHistoryLetsRunsOlderThanTheDaysKeptGo() {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("history.json")
        var days = 7
        let history = BackupHistory(file: file, keepDays: { days })
        let now = Date()
        func run(_ id: String, daysAgo: Double, ended: Bool = true) -> BackupRun {
            var run = BackupRun(id: id, trigger: .refresh, started: now.addingTimeInterval(-daysAgo * 86_400))
            run.ended = ended ? run.started.addingTimeInterval(60) : nil
            return run
        }

        history.keep(run("old", daysAgo: 8))
        history.keep(run("going", daysAgo: 9, ended: false))
        history.keep(run("week", daysAgo: 6))
        history.keep(run("today", daysAgo: 0.1))
        // 7 days by default: the finished run of 8 days ago went, the one still going stays
        XCTAssertEqual(Set(history.all.map(\.id)), ["going", "week", "today"])

        days = 1
        XCTAssertTrue(history.pruneNow(now: now))
        XCTAssertEqual(Set(history.all.map(\.id)), ["going", "today"])
        XCTAssertFalse(history.pruneNow(now: now))
        // read again from the file, by another start of the app: the run still going ended with the one before, and is older than the days kept
        XCTAssertEqual(BackupHistory(file: file, keepDays: { 1 }).all.map(\.id), ["today"])
        XCTAssertEqual(BackupHistory.defaultKeepDays, 7)
    }

    func testAConnectionSaysWhereItGoes() {
        let nas = Connection(id: "n", kind: .nas, name: "Keller", host: "nas.local", share: "Fotos", folder: "iPhone", user: "anna")
        XCTAssertEqual(nas.detail, "smb://nas.local/Fotos/iPhone")
        let photo = Connection(id: "m", kind: .matphoto, name: "Zuhause", server: "https://photo.example.com", accountName: "anna@example.com")
        XCTAssertEqual(photo.serverURL?.host(), "photo.example.com")
        XCTAssertEqual(Connections.suggestedName(for: URL(string: "https://photo.example.com")!), "photo.example.com")
    }
}

final class LanguageTests: XCTestCase {
    private func text(_ key: String, _ count: Int, in language: String) throws -> String {
        let path = try XCTUnwrap(Bundle.main.path(forResource: language, ofType: "lproj"), "\(language).lproj is missing")
        let bundle = try XCTUnwrap(Bundle(path: path))
        return String.localizedStringWithFormat(bundle.localizedString(forKey: key, value: nil, table: nil), count)
    }

    /// English is a language of its own (the fallback for every other one), with its plurals; German says one photo as "1 Foto".
    func testCountsSayOneAndMany() throws {
        XCTAssertEqual(try text("%lld photos", 1, in: "en"), "1 photo")
        XCTAssertEqual(try text("%lld photos", 3, in: "en"), "3 photos")
        XCTAssertEqual(try text("%lld photos", 1, in: "de"), "1 Foto")
        XCTAssertEqual(try text("%lld photos", 3, in: "de"), "3 Fotos")
        XCTAssertEqual(try text("%lld stars", 1, in: "de"), "1 Stern")
        XCTAssertEqual(try text("Move %lld photos to the trash?", 1, in: "de"), "1 Foto in den Papierkorb legen?")
    }

    /// The sign-in reads the same in every app of the family.
    func testTheSignInSaysWhatTheOtherAppsSay() throws {
        let german = try XCTUnwrap(Bundle(path: try XCTUnwrap(Bundle.main.path(forResource: "de", ofType: "lproj"))))
        func text(_ key: String) -> String { german.localizedString(forKey: key, value: nil, table: nil).replacingOccurrences(of: "iPad", with: "iPhone") }
        XCTAssertEqual(text("Sign in in the browser, check that it shows this code and allow the iPhone. The app goes on by itself."),
                       "Melde dich im Browser an, prüfe, ob er diesen Code zeigt, und erlaube das iPhone. Die App macht dann von selbst weiter.")
        XCTAssertEqual(text("You sign in in the browser and allow this iPhone there. The app never sees your password."),
                       "Du meldest dich im Browser an und erlaubst dort dieses iPhone. Die App sieht dein Passwort nie.")
        XCTAssertEqual(text("The server named no valid page for the sign-in. Its public address must start with https://."),
                       "Der Server nennt keine gültige Anmeldeseite. Seine öffentliche Adresse muss mit https:// beginnen.")
        XCTAssertEqual(text("The code expired. Please connect again."), "Der Code ist abgelaufen. Bitte verbinde neu.")
        XCTAssertEqual(text("The sign-in was refused in the browser."), "Die Anmeldung wurde im Browser abgelehnt.")
    }

    /// The history of the import says "1 duplicate" (three counts in one line); the page Import is not the action Importieren.
    func testTheImportHistorySaysOneDuplicateAndThePageIsNoAction() throws {
        func bundle(_ language: String) throws -> Bundle {
            try XCTUnwrap(Bundle(path: try XCTUnwrap(Bundle.main.path(forResource: language, ofType: "lproj"))))
        }

        func line(_ imported: Int, _ duplicates: Int, _ failed: Int, in language: String) throws -> String {
            let format = try bundle(language).localizedString(forKey: "%lld imported · %lld duplicates · %lld failed", value: nil, table: nil)
            return String.localizedStringWithFormat(format, imported, duplicates, failed)
        }

        XCTAssertEqual(try line(5, 1, 0, in: "en"), "5 imported · 1 duplicate · 0 failed")
        XCTAssertEqual(try line(5, 2, 1, in: "en"), "5 imported · 2 duplicates · 1 failed")
        XCTAssertEqual(try line(5, 1, 0, in: "de"), "5 importiert · 1 Duplikat · 0 fehlgeschlagen")
        XCTAssertEqual(try line(1, 3, 2, in: "de"), "1 importiert · 3 Duplikate · 2 fehlgeschlagen")

        XCTAssertEqual(try bundle("de").localizedString(forKey: "Import (page)", value: nil, table: nil), "Import")
        XCTAssertEqual(try bundle("de").localizedString(forKey: "Import", value: nil, table: nil), "Importieren")
    }

    /// What is left of many photos: two counts in one line, in their order.
    func testWhatIsLeftIsCountedInBothLanguages() throws {
        func line(_ language: String) throws -> String {
            let bundle = try XCTUnwrap(Bundle(path: try XCTUnwrap(Bundle.main.path(forResource: language, ofType: "lproj"))))
            return String.localizedStringWithFormat(bundle.localizedString(forKey: "Still left: %lld of %lld photos.", value: nil, table: nil), 3, 250)
        }

        XCTAssertEqual(try line("en"), "Still left: 3 of 250 photos.")
        XCTAssertEqual(try line("de"), "Noch übrig: 3 von 250 Fotos.")
    }

    /// What iOS shows when the app asks for something, in both languages. Without the text for adding photos it ended the app at "Save Image" in the share sheet.
    func testEveryQuestionOfIOSHasItsText() throws {
        let path = try XCTUnwrap(Bundle.main.path(forResource: "InfoPlist", ofType: "strings", inDirectory: nil, forLocalization: "de"))
        let german = try XCTUnwrap(NSDictionary(contentsOfFile: path) as? [String: String])
        for key in ["NSPhotoLibraryUsageDescription", "NSPhotoLibraryAddUsageDescription", "NSLocalNetworkUsageDescription"] {
            let english = try XCTUnwrap(Bundle.main.infoDictionary?[key] as? String, key)
            XCTAssertFalse(english.isEmpty, key)
            let text = try XCTUnwrap(german[key], "\(key) has no German text")
            XCTAssertFalse(text.isEmpty || text == english, key)
        }

        XCTAssertTrue(try XCTUnwrap(german["NSPhotoLibraryAddUsageDescription"]).contains("speichert"))
    }

    func testDevelopmentLanguageIsEnglish() {
        XCTAssertEqual(Bundle.main.developmentLocalization, "en")
        XCTAssertTrue(Bundle.main.localizations.contains("en"))
        XCTAssertTrue(Bundle.main.localizations.contains("de"))
    }
}

/// Rejected photos (MatPhoto docs/INBOX-RULES.md, step 1): out of the memories, dimmed or hidden in albums and lists, the view Rejected, the timer.
final class RejectedTests: XCTestCase {
    private func media(_ id: String, _ taken: String, album: String = "A", marks: String = "null", favorite: Bool? = nil) -> Media {
        let heart = favorite.map { ",\"favorite\":\($0)" } ?? ""
        let text = """
        {"id":"\(id)","albumPath":"\(album)","fileName":"IMG_\(id).JPG","kind":"photo","takenDate":"\(taken)","marks":\(marks)\(heart)}
        """
        return try! JSONDecoder().decode(Media.self, from: Data(text.utf8))
    }

    private static let rejected = #"{"rating":2,"flag":"reject","label":"red","keywords":["K"],"title":"T","rejectedAt":"2026-12-09T10:15:00Z"}"#

    private func library(_ json: String) -> Library {
        try! JSONDecoder().decode(Library.self, from: Data(json.utf8))
    }

    func testTheMomentOfARejectionIsRead() {
        let photo = media("1", "2026-12-01T10:00:00", marks: Self.rejected)
        XCTAssertTrue(photo.isRejected)
        XCTAssertEqual(photo.marks?.rejectedAt, "2026-12-09T10:15:00Z")
        // a reject of Lightroom or of an older MatPhoto has none
        let older = media("2", "2026-12-01T10:00:00", marks: #"{"flag":"reject"}"#)
        XCTAssertTrue(older.isRejected)
        XCTAssertNil(older.marks?.rejectedAt)
        XCTAssertFalse(media("3", "2026-12-01T10:00:00", marks: #"{"flag":"pick"}"#).isRejected)
        XCTAssertFalse(media("4", "2026-12-01T10:00:00").isRejected)
    }

    func testTheTimerOfALibraryIsRead() {
        XCTAssertEqual(library(#"{"id":"1","name":"Fotos","photoCount":3,"canWrite":true,"rejectedTrashDays":30}"#).rejectedTrashDays, 30)
        // an older MatPhoto sends none
        XCTAssertNil(library(#"{"id":"1","name":"Fotos","photoCount":3,"canWrite":true}"#).rejectedTrashDays)
    }

    func testRejectingSendsEveryOtherMark() throws {
        var marks = try XCTUnwrap(media("1", "2026-12-01T10:00:00", marks: #"{"rating":4,"flag":"pick","label":"green","keywords":["K"],"title":"T"}"#).marks)
        marks.setRejected(true)
        let sent = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(marks)) as? [String: Any])
        XCTAssertEqual(sent["flag"] as? String, "reject")
        XCTAssertEqual(sent["rating"] as? Int, 4)
        XCTAssertEqual(sent["label"] as? String, "green")
        XCTAssertEqual(sent["keywords"] as? [String], ["K"])
        XCTAssertEqual(sent["title"] as? String, "T")
        // the moment is MatPhoto's to set
        XCTAssertNil(sent["rejectedAt"])
    }

    func testTheMomentGoesBackOnlyWhileRejected() throws {
        var marks = try XCTUnwrap(media("1", "2026-12-01T10:00:00", marks: Self.rejected).marks)
        // another mark changed: the rejection stays, and so does its moment
        marks.rating = 3
        var sent = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(marks)) as? [String: Any])
        XCTAssertEqual(sent["rejectedAt"] as? String, "2026-12-09T10:15:00Z")
        XCTAssertEqual(sent["flag"] as? String, "reject")

        // taken back: no flag, no moment, the rest as it was
        marks.setRejected(false)
        sent = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(marks)) as? [String: Any])
        XCTAssertEqual(sent["flag"] as? String, "none")
        XCTAssertNil(sent["rejectedAt"])
        XCTAssertEqual(sent["label"] as? String, "red")
        XCTAssertNil(marks.rejectedAt)

        // the flag changed in the marks of the info (to pick) never sends the old moment
        var picked = try XCTUnwrap(media("2", "2026-12-01T10:00:00", marks: Self.rejected).marks)
        picked.flag = "pick"
        sent = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(picked)) as? [String: Any])
        XCTAssertNil(sent["rejectedAt"])
    }

    func testRejectedPhotosLeaveTheTimelineAndStayInTheirAlbums() {
        let snapshot = LibrarySnapshot(revision: 1, media: [
            "1": media("1", "2026-12-01T10:00:00", album: "Haus"),
            "2": media("2", "2026-12-02T10:00:00", album: "Haus", marks: Self.rejected),
            "3": media("3", "2026-11-30T10:00:00", album: "Urlaub", marks: #"{"flag":"reject"}"#),
        ], albums: [Album(path: "Haus", photoCount: 2), Album(path: "Urlaub", photoCount: 1)])
        let index = LibraryIndex.build([(library: "7", snapshot: snapshot)])

        XCTAssertEqual(index.sections.flatMap(\.items).map(\.id), ["7/1"])
        XCTAssertEqual(index.sections.map(\.id), ["2026-12-01"])
        // the view Rejected: newest first
        XCTAssertEqual(index.rejected.map(\.id), ["7/2", "7/3"])
        // albums, lists and the viewer still find them
        XCTAssertEqual(index.byAlbum["7/Haus"]?.map(\.id), ["7/2", "7/1"])
        XCTAssertNotNil(index.byID["7/3"])
        XCTAssertEqual(index.items.count, 3)
    }

    func testHidingRejectedInAnAlbum() {
        let items = [
            PhotoItem(library: "7", media: media("2", "2026-12-02T10:00:00", marks: Self.rejected)),
            PhotoItem(library: "7", media: media("1", "2026-12-01T10:00:00", favorite: true)),
        ]
        XCTAssertEqual(RejectedToggle.shown(items, hide: false).map(\.id), ["7/2", "7/1"])
        XCTAssertEqual(RejectedToggle.shown(items, hide: true).map(\.id), ["7/1"])
        XCTAssertEqual(LibraryIndex.memories(items).map(\.id), ["7/1"])
    }

    func testASmartListOfTheRejectedShowsThem() throws {
        let filter = try JSONDecoder().decode(SmartFilter.self, from: Data(#"{"flag":"reject"}"#.utf8))
        XCTAssertTrue(filter.asksForRejected)
        XCTAssertTrue(filter.matches(media("1", "2026-12-01T10:00:00", marks: Self.rejected)))
        XCTAssertFalse(try JSONDecoder().decode(SmartFilter.self, from: Data(#"{"flag":"pick"}"#.utf8)).asksForRejected)
    }

    func testTheViewSaysTheTimer() {
        let off = library(#"{"id":"1","name":"Fotos","photoCount":3,"canWrite":true,"rejectedTrashDays":0}"#)
        let older = library(#"{"id":"2","name":"Alt","photoCount":3,"canWrite":true}"#)
        let thirty = library(#"{"id":"3","name":"Familie","photoCount":3,"canWrite":true,"rejectedTrashDays":30}"#)
        let alsoThirty = library(#"{"id":"4","name":"Reisen","photoCount":3,"canWrite":true,"rejectedTrashDays":30}"#)
        let seven = library(#"{"id":"5","name":"Haus","photoCount":3,"canWrite":true,"rejectedTrashDays":7}"#)

        XCTAssertEqual(RejectedTimer.lines([off]), [])
        XCTAssertEqual(RejectedTimer.lines([older, off]), [])
        // one sentence when every library shown has the same timer
        XCTAssertEqual(RejectedTimer.lines([thirty]).count, 1)
        XCTAssertEqual(RejectedTimer.lines([thirty, alsoThirty]).count, 1)
        XCTAssertTrue(RejectedTimer.lines([thirty])[0].contains("30"))
        // else one per library with a timer, naming it
        let mixed = RejectedTimer.lines([thirty, off, seven])
        XCTAssertEqual(mixed.count, 2)
        XCTAssertTrue(mixed[0].contains("Familie") && mixed[0].contains("30"))
        XCTAssertTrue(mixed[1].contains("Haus") && mixed[1].contains("7"))
    }

    // MARK: - the rules of the inbox and the fates of the review (MatPhoto docs/INBOX-RULES.md, step 3)

    /// The review as MatPhoto answers it: fates, rules, "Clean up"; an older MatPhoto without them still reads.
    func testTheReviewReadsFatesAndRulesAndAnOlderMatPhotoToo() throws {
        let json = #"{"token":"t","state":"review","total":3,"done":3,"imported":0,"skipped":0,"failed":0,"groups":[{"id":"5","name":"2026.12.01","include":true,"itemCount":3,"fate":"import","items":[{"id":"1","fileName":"Screenshot.png","rule":{"reason":"Bildschirmfotos","then":"suggest","dismissed":false}},{"id":"2","fileName":"IMG-WA.jpg","fate":"discard","rule":{"reason":"Kassenzettel","then":"discard","dismissed":false}},{"id":"3","fileName":"IMG.jpg"}]}],"cleanup":["1","2"],"rejected":0,"discarded":0}"#
        let run = try JSONDecoder().decode(ImportRun.self, from: Data(json.utf8))
        let group = try XCTUnwrap(run.groups.first)
        XCTAssertEqual(run.cleanup, ["1", "2"])
        XCTAssertEqual(group.items.filter(\.isCleanup).map(\.id), ["1", "2"])
        XCTAssertEqual(group.items.map { group.fate(of: $0) }, ["import", "discard", "import"])

        let older = #"{"token":"t","state":"review","total":1,"done":1,"imported":0,"skipped":0,"failed":0,"groups":[{"id":"5","name":"A","include":false,"itemCount":1,"items":[{"id":"3","fileName":"IMG.jpg"}]}]}"#
        let old = try JSONDecoder().decode(ImportRun.self, from: Data(older.utf8))
        XCTAssertNil(old.cleanup)
        XCTAssertEqual(old.groups[0].fate(of: old.groups[0].items[0]), "skip", "a skipped group imports nothing")
    }

    /// The decision sends every group with its fate and every file with a fate or a rule: `fate` null = as its group, `dismissed` = out of "Clean up".
    func testTheDecisionSendsTheFatesOfGroupsAndFiles() throws {
        var group = ImportGroup(id: "5", position: 1, name: " Urlaub ", startDate: nil, endDate: nil, place: nil, reason: nil, reasonText: nil, include: true, existingAlbum: nil,
                                itemCount: 3, items: [
                                    ImportItem(id: "1", fileName: "a", kind: nil, takenDate: nil, city: nil, duplicate: nil, state: nil, error: nil,
                                               fate: nil, rule: ImportRule(reason: "Bildschirmfotos", then: "suggest", dismissed: true)),
                                    ImportItem(id: "2", fileName: "b", kind: nil, takenDate: nil, city: nil, duplicate: nil, state: nil, error: nil, fate: "reject"),
                                    ImportItem(id: "3", fileName: "c", kind: nil, takenDate: nil, city: nil, duplicate: nil, state: nil, error: nil),
                                ], fate: "reject")
        group.include = true
        let decision = ImportDecision.of(groups: [group], target: .init(library: "1", folder: ""), start: true)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(decision)) as? [String: Any])
        let groups = try XCTUnwrap(object["groups"] as? [[String: Any]])
        XCTAssertEqual(groups[0]["fate"] as? String, "reject")
        XCTAssertEqual(groups[0]["name"] as? String, "Urlaub")
        let items = try XCTUnwrap(object["items"] as? [[String: Any]])
        XCTAssertEqual(items.count, 2)
        XCTAssertTrue(items[0]["fate"] is NSNull, "null is sent: as its group")
        XCTAssertEqual(items[0]["dismissed"] as? Bool, true)
        XCTAssertEqual(items[1]["fate"] as? String, "reject")
        XCTAssertNil(items[1]["dismissed"])
    }

    /// The rules as MatPhoto answers and keeps them: only the conditions a rule has are written, null = back to the default.
    func testTheRulesOfTheInboxReadAndWriteMatPhotosJSON() throws {
        let json = #"{"version":1,"rules":[{"name":"","enabled":true,"when":{"kinds":["screenshots"],"sources":[],"cameras":[],"aspects":[],"from":null,"to":null},"then":"suggest"},{"name":"Kassenzettel","enabled":false,"when":{"kinds":[],"sources":["WhatsApp"],"cameras":[],"aspects":["tall"],"from":"2026-01-01","to":null},"then":"discard"}],"custom":true,"canChange":true}"#
        let set = try JSONDecoder().decode(InboxRuleSet.self, from: Data(json.utf8))
        XCTAssertEqual(set.rules.count, 2)
        XCTAssertTrue(set.custom && set.canChange)
        XCTAssertEqual(set.rules[1].when.sources, ["WhatsApp"])
        XCTAssertEqual(set.rules[1].when.from, "2026-01-01")
        XCTAssertFalse(set.rules[1].enabled)
        XCTAssertEqual(set.rules[1].summary, "Kassenzettel")

        let written = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(set.rules[1])) as? [String: Any])
        let when = try XCTUnwrap(written["when"] as? [String: Any])
        XCTAssertEqual(Set(when.keys), ["sources", "aspects", "from"])
        XCTAssertNil(written["id"], "the id of the list is never sent")
        XCTAssertEqual(InboxRule.words(" WhatsApp, download ,WhatsApp,, "), ["WhatsApp", "download"])
        XCTAssertTrue(InboxRule().when.isEmpty)
    }

    // MARK: - never back up (MatPhoto docs/INBOX-RULES.md, step 2)

    /// A mark goes first, a second tap takes it away; the device tells MatPhoto the photos (the newest marks first, at most 5000), how many, and that hidden ones never go.
    func testPhotosNeverBackedUpGoIntoTheSelectionOfTheDevice() throws {
        var never = NotBackedUp()
        never.toggle(photo: "A/L0/001")
        never.toggle(photo: "B/L0/001")
        XCTAssertEqual(never.photos, ["B/L0/001", "A/L0/001"])
        never.toggle(photo: "A/L0/001")
        XCTAssertEqual(never.photos, ["B/L0/001"])
        XCTAssertEqual(never.assetIDs(), ["B/L0/001"])

        var many = NotBackedUp()
        many.photos = (0..<(NotBackedUp.maxSent + 10)).map { "P\($0)/L0/001" }
        let body = BackupTarget(connectionID: "c", library: "1").deviceBody(albumNames: [], notBackedUp: many)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(body)) as? [String: Any])
        let selection = try XCTUnwrap(object["selection"] as? [String: Any])
        let notBackedUp = try XCTUnwrap(selection["notBackedUp"] as? [String: Any])
        XCTAssertEqual((notBackedUp["photos"] as? [String])?.count, NotBackedUp.maxSent)
        XCTAssertEqual(notBackedUp["photoCount"] as? Int, NotBackedUp.maxSent + 10)
        XCTAssertEqual(notBackedUp["hidden"] as? Bool, true)
        XCTAssertEqual(notBackedUp["albums"] as? [String], [])

        // an older MatPhoto: the same without the list, the count stays
        let older = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(body.withoutPhotoList)) as? [String: Any])
        let olderNever = try XCTUnwrap((older["selection"] as? [String: Any])?["notBackedUp"] as? [String: Any])
        XCTAssertNil(olderNever["photos"])
        XCTAssertEqual(olderNever["photoCount"] as? Int, NotBackedUp.maxSent + 10)
        XCTAssertNotEqual(body, body.withoutPhotoList)
    }

    // MARK: - the image model (MatPhoto docs/INBOX-RULES.md, step 4)

    /// The rules carry "like rejected photos" and "content"; the answer the state of the image model of the library.
    func testTheRulesOfStep4AndTheImageModelAreReadAndWritten() throws {
        let json = #"{"version":1,"rules":[{"name":"","enabled":true,"when":{"kinds":[],"sources":[],"cameras":[],"aspects":[],"from":null,"to":null,"contents":["Zähler","Heizung"],"similar":"strict"},"then":"discard"}],"custom":true,"canChange":true,"imageModel":{"enabled":true,"available":true,"done":120,"total":2974}}"#
        let set = try JSONDecoder().decode(InboxRuleSet.self, from: Data(json.utf8))
        XCTAssertEqual(set.imageModel, ImageModelState(enabled: true, available: true, done: 120, total: 2974))
        let rule = try XCTUnwrap(set.rules.first)
        XCTAssertEqual(rule.when.contents, ["Zähler", "Heizung"])
        XCTAssertEqual(rule.when.similar, "strict")
        XCTAssertTrue(rule.when.needsImageModel)
        XCTAssertFalse(rule.when.isEmpty)

        let written = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(rule)) as? [String: Any])
        let when = try XCTUnwrap(written["when"] as? [String: Any])
        XCTAssertEqual(Set(when.keys), ["contents", "similar"])

        // an older MatPhoto: no image model, no new conditions
        let older = try JSONDecoder().decode(InboxRuleSet.self, from: Data(#"{"rules":[{"when":{"kinds":["screenshots"]},"then":"suggest"}],"custom":false,"canChange":true}"#.utf8))
        XCTAssertNil(older.imageModel)
        XCTAssertFalse(older.rules[0].when.needsImageModel)
    }
}
