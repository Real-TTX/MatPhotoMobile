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

    func testASmartFilterGoesBackAsItCame() throws {
        let json = #"{"minRating":2,"somethingNew":{"a":[true,null,"x"]}}"#
        let encoded = try JSONEncoder().encode(filter(json))
        XCTAssertEqual(try JSONDecoder().decode(SmartFilter.self, from: encoded), filter(json))
    }

    func testASnapshotOfAnOlderAppHasNoListsYet() throws {
        let old = #"{"revision":7,"media":{},"albums":[{"path":"A","photoCount":1}]}"#
        let snapshot = try JSONDecoder().decode(LibrarySnapshot.self, from: Data(old.utf8))
        XCTAssertEqual(snapshot.revision, 7)
        XCTAssertEqual(snapshot.lists, [])
        XCTAssertFalse(snapshot.listsLoaded)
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
    }

    func testANameTakenOnTheNASGetsANumber() {
        XCTAssertEqual(NASSession.numbered("IMG_1.HEIC", 1), "IMG_1.HEIC")
        XCTAssertEqual(NASSession.numbered("IMG_1.HEIC", 2), "IMG_1 (2).HEIC")
        XCTAssertEqual(NASSession.numbered("README", 3), "README (3)")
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

    func testANameBecomesAFolderANASTakes() {
        XCTAssertEqual(DeviceIdentity.folderName("Backup  iPhone "), "Backup iPhone")
        XCTAssertEqual(DeviceIdentity.folderName("a/b\\c:d*e?f\"g<h>i|j"), "a b c d e f g h i j")
        XCTAssertEqual(DeviceIdentity.folderName("iPad..."), "iPad")
        XCTAssertEqual(DeviceIdentity.folderName(" / "), "Backup")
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
        // read again from the file
        XCTAssertEqual(Set(BackupHistory(file: file, keepDays: { 1 }).all.map(\.id)), ["going", "today"])
        // older than the days kept already in the file: they go when it is read
        XCTAssertEqual(BackupHistory(file: file, keepDays: { 1 }).all.count, 2)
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
