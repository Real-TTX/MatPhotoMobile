import MatKit
import XCTest
@testable import MatPhoto

/// Sorting an import (MatPhoto CONTRACT §2, 15.12.2026): skipping files, moving them, merging groups, the reviews left open under "Waiting for you" – and an
/// older MatPhoto without any of it.
final class ImportSortingTests: XCTestCase {
    private static let review = #"""
    {"token":"t","state":"review","source":{"storage":"1","name":"Backup Anna iPhone","path":"Imports/Backup Anna iPhone","move":true},
     "total":4,"done":4,"imported":0,"skipped":0,"failed":0,"target":{"library":"1","folder":""},"inbox":true,"canSkip":true,"waiting":0,
     "groups":[
       {"id":"5","position":1,"name":"Gardasee","startDate":"2026-07-01T00:00:00","endDate":"2026-07-03T00:00:00","place":"Riva","include":true,"itemCount":3,"fate":"import",
        "items":[{"id":"1","fileName":"IMG_1.JPG","hasThumb":true},{"id":"2","fileName":"IMG_2.JPG","fate":"skip","hasThumb":true},{"id":"3","fileName":"IMG_3.MOV","kind":"video","hasThumb":false}]},
       {"id":"7","position":2,"name":"Oma 80","include":false,"itemCount":1,"fate":"reject","items":[{"id":"4","fileName":"IMG_4.JPG","fate":"discard"}]}
     ],"albumChoices":[],"duplicates":[],"unreadable":[],"inPlace":false,"cleanup":[],"rejected":0,"discarded":0}
    """#

    private static let older = #"""
    {"token":"t","state":"review","total":1,"done":1,"imported":0,"skipped":0,"failed":0,
     "groups":[{"id":"5","name":"A","include":true,"itemCount":1,"items":[{"id":"1","fileName":"IMG.jpg"}]}]}
    """#

    func testTheReviewReadsSkipAndTheNewFieldsAndAnOlderMatPhotoToo() throws {
        let run = try JSONDecoder().decode(ImportRun.self, from: Data(Self.review.utf8))
        XCTAssertEqual(run.inbox, true)
        XCTAssertEqual(run.canSkip, true)
        XCTAssertEqual(run.waiting, 0)
        XCTAssertTrue(run.canSort)
        XCTAssertEqual(run.title, "Backup Anna iPhone", "a review of an import folder is named by the folder, not the library")
        let group = run.groups[0]
        XCTAssertEqual(group.items.map(\.hasThumb), [true, true, false])
        XCTAssertEqual(group.items.map { group.fate(of: $0) }, ["import", "skip", "import"])
        XCTAssertEqual(group.action, "import")
        // a skipped group: every file skipped, except one discarded on its own; its fate is kept for when it is switched on again
        let skipped = run.groups[1]
        XCTAssertEqual(skipped.action, "skip")
        XCTAssertEqual(skipped.fate, "reject")
        XCTAssertEqual(skipped.fate(of: skipped.items[0]), "discard")
        XCTAssertEqual(skipped.days, nil)
        XCTAssertTrue(group.details.contains("Riva"))

        // an older MatPhoto: no new field, nothing to sort with
        let old = try JSONDecoder().decode(ImportRun.self, from: Data(Self.older.utf8))
        XCTAssertNil(old.canSkip)
        XCTAssertNil(old.inbox)
        XCTAssertNil(old.waiting)
        XCTAssertFalse(old.canSort)
        XCTAssertNil(old.title)
        XCTAssertNil(old.groups[0].items[0].hasThumb)
        XCTAssertEqual(old.groups[0].action, "import")
    }

    /// A skipped file goes with `fate: "skip"`; a skipped group with `include: false` and the fate it had.
    func testTheDecisionSendsASkip() throws {
        let run = try JSONDecoder().decode(ImportRun.self, from: Data(Self.review.utf8))
        let decision = ImportDecision.of(groups: run.groups, target: .init(library: "1", folder: ""), start: false)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(decision)) as? [String: Any])
        XCTAssertEqual(object["start"] as? Bool, false)
        let groups = try XCTUnwrap(object["groups"] as? [[String: Any]])
        XCTAssertEqual(groups[1]["include"] as? Bool, false)
        XCTAssertEqual(groups[1]["fate"] as? String, "reject")
        let items = try XCTUnwrap(object["items"] as? [[String: Any]])
        XCTAssertEqual(items.map { $0["id"] as? String }, ["2", "4"])
        XCTAssertEqual(items.map { $0["fate"] as? String }, ["skip", "discard"])
    }

    func testMoveAndMergeSendWhatTheContractSays() throws {
        func json(_ value: some Encodable) throws -> [String: Any] {
            try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any])
        }

        let into = try json(ImportMove(items: ["12", "13"], group: "5", name: nil))
        XCTAssertEqual(into["items"] as? [String], ["12", "13"])
        XCTAssertEqual(into["group"] as? String, "5")
        XCTAssertNil(into["name"])

        // a new group: group null is sent, the name when there is one
        let new = try json(ImportMove(items: ["12"], group: nil, name: "Oma 80"))
        XCTAssertTrue(new["group"] is NSNull)
        XCTAssertEqual(new["name"] as? String, "Oma 80")
        let suggested = try json(ImportMove(items: ["12"], group: nil, name: nil))
        XCTAssertTrue(suggested["group"] is NSNull)
        XCTAssertNil(suggested["name"])

        let merge = try json(ImportMerge(group: "7", into: "5"))
        XCTAssertEqual(merge["group"] as? String, "7")
        XCTAssertEqual(merge["into"] as? String, "5")
    }

    /// "Waiting for you": a folder with a review left open (all its files held: count 0) is shown; an older MatPhoto sends neither field.
    func testTheWaitingRowsKnowTheirReview() throws {
        let json = #"""
        [{"library":1,"libraryName":"Familie","path":"Imports/Backup Anna iPhone","name":"Backup Anna iPhone","kind":"device","device":7,"deviceName":"iPhone","count":0,"bytes":0,"owned":true,"review":"abc","held":128},
         {"library":"1","libraryName":"Familie","path":"Imports/Web 2026-12-15","name":"Web 2026-12-15","kind":"web","device":null,"count":3,"bytes":12,"owned":true,"review":null,"held":0},
         {"library":"1","path":"Imports/Alt","name":"Alt","kind":"other","count":0}]
        """#
        let rows = try JSONDecoder().decode([ImportWaiting].self, from: Data(json.utf8))
        XCTAssertEqual(rows[0].library, "1")
        XCTAssertEqual(rows[0].device, "7")
        XCTAssertEqual(rows[0].review, "abc")
        XCTAssertEqual(rows[0].held, 128)
        XCTAssertEqual(rows[0].deviceName, "iPhone")
        XCTAssertEqual(rows[0].owned, true)
        XCTAssertTrue(rows[0].isShown, "a review left open is shown with nothing new waiting")
        XCTAssertNil(rows[1].review)
        XCTAssertTrue(rows[1].isShown)
        XCTAssertFalse(rows[2].isShown)
        XCTAssertEqual(rows[2].held, 0)

        // the folder of this device: by MatPhoto's id of the device, else by library and path
        let device = try JSONDecoder().decode(BackupDevice.self, from: Data(#"{"id":7,"name":"iPhone","library":"1","folder":"Imports/Backup Anna iPhone"}"#.utf8))
        XCTAssertTrue(WaitingList.isOwn(device, folder: rows[0]))
        XCTAssertFalse(WaitingList.isOwn(device, folder: rows[1]))
        let olderRow = try JSONDecoder().decode(ImportWaiting.self, from: Data(#"{"library":"1","path":"Imports/Backup Anna iPhone","name":"Backup Anna iPhone","kind":"device","count":5}"#.utf8))
        XCTAssertTrue(WaitingList.isOwn(device, folder: olderRow))
        let other = try JSONDecoder().decode(ImportWaiting.self, from: Data(#"{"library":"1","path":"Imports/Backup Ben iPad","kind":"device","device":"8","count":5}"#.utf8))
        XCTAssertFalse(WaitingList.isOwn(device, folder: other))

        // backup/sort: a new import, or the review left open
        XCTAssertEqual(try JSONDecoder().decode(BackupSort.self, from: Data(#"{"token":"n"}"#.utf8)), BackupSort(token: "n"))
        XCTAssertEqual(try JSONDecoder().decode(BackupSort.self, from: Data(#"{"token":"abc","reopened":true}"#.utf8)), BackupSort(token: "abc", reopened: true))
    }

    // MARK: - where the files go

    /// The review as it is for a folder of the storage `storage`, imported into the library "1".
    private func folder(of storage: String, move: Bool, inPlace: Bool?) throws -> ImportRun {
        let json = Self.review.replacingOccurrences(of: #""inbox":true"#, with: #""inbox":false"#)
            .replacingOccurrences(of: #"{"storage":"1","name":"Backup Anna iPhone","path":"Imports/Backup Anna iPhone","move":true}"#,
                                  with: #"{"storage":"\#(storage)","name":"Familie","path":"Kamerarolle","move":\#(move)}"#)
            .replacingOccurrences(of: #""inPlace":false"#, with: inPlace.map { #""inPlace":\#($0)"# } ?? #""older":true"#)
        return try JSONDecoder().decode(ImportRun.self, from: Data(json.utf8))
    }

    /// "Move files" was off, and the folder was empty afterwards: within a library MatPhoto moves all the same. Its pages say so, the app said nothing.
    func testTheReviewSaysWhetherTheFilesAreMoved() throws {
        let within = String(localized: "The files are moved within the library. Empty folders go into the trash.")
        let moved = String(localized: "The files are moved."), copied = String(localized: "The files are copied.")
        XCTAssertEqual(try folder(of: "1", move: false, inPlace: true).whatHappens(into: "1"), within)
        XCTAssertEqual(try folder(of: "1", move: false, inPlace: nil).whatHappens(into: "1"), within, "an older MatPhoto does not say it")
        XCTAssertEqual(try folder(of: "9", move: false, inPlace: false).whatHappens(into: "1"), copied)
        XCTAssertEqual(try folder(of: "9", move: false, inPlace: nil).whatHappens(into: "1"), copied)
        XCTAssertEqual(try folder(of: "9", move: true, inPlace: false).whatHappens(into: "1"), moved)

        // another library chosen, and not saved yet
        XCTAssertEqual(try folder(of: "2", move: false, inPlace: false).whatHappens(into: "2"), within)
        XCTAssertNil(try folder(of: "1", move: true, inPlace: true).whatHappens(into: "2"), "what was asked for shows once it is saved")

        // an import folder is emptied whatever the library, and files uploaded in the web lie nowhere else
        let inbox = try JSONDecoder().decode(ImportRun.self, from: Data(Self.review.utf8))
        XCTAssertEqual(inbox.whatHappens(into: "1"), String(localized: "The files are moved. What the library already has goes into the trash."))
        let upload = Self.review.replacingOccurrences(of: #""storage":"1","name""#, with: #""storage":null,"name""#)
            .replacingOccurrences(of: #""inbox":true"#, with: #""inbox":false"#)
        XCTAssertNil(try JSONDecoder().decode(ImportRun.self, from: Data(upload.utf8)).whatHappens(into: "1"))
    }

    /// "2024/Sommer" of two libraries were two lines alike: the photos went where other people see them.
    @MainActor
    func testAlbumsOfTheSameNameAreToldApart() async throws {
        func album(_ id: String, _ library: String?, _ path: String, _ name: String) -> ImportAlbumChoice {
            ImportAlbumChoice(id: id, library: library, path: path, name: name, startDate: nil)
        }

        let libraries = [ImportSources.Target(id: "1", name: "Familie"), .init(id: "2", name: "Privat")]
        let choices = [album("10", "1", "2024/Sommer", "Sommer"), album("11", "2", "2024/Sommer", "sommer"), album("12", "1", "2024/Herbst", "Herbst"),
                       album("13", "1", "2025/Herbst", "Herbst"), album("14", "1", "2024/Winter", "Winter"), album("15", "2", "2024/See", "See"), album("16", "9", "See", "See")]
        XCTAssertEqual(choices.map { $0.label(among: choices, libraries: libraries) },
                       ["Familie / 2024/Sommer", "Privat / 2024/Sommer", "2024/Herbst", "2025/Herbst", "Winter", "Privat / 2024/See", "See"])
        XCTAssertEqual(choices[4].place(among: choices, libraries: libraries), "2024/Winter")

        // the row of a group names the album it goes into in the same way
        let json = Self.review.replacingOccurrences(of: #""albumChoices":[]"#, with: #""albumChoices":[{"id":"10","library":"1","path":"2024/Sommer","name":"Sommer"},{"id":"11","library":"2","path":"2024/Sommer","name":"Sommer"}]"#)
            .replacingOccurrences(of: #""name":"Gardasee","#, with: #""name":"Gardasee","existingAlbum":{"id":"11","path":"2024/Sommer"},"#)
        StubServer.answers = ["GET import/t": json]
        let review = ImportReview(token: "t", api: api(), targets: libraries)
        await review.refresh()
        XCTAssertEqual(review.albumText(of: try XCTUnwrap(review.group("5"))), "Privat / 2024/Sommer")
        XCTAssertNil(review.albumText(of: try XCTUnwrap(review.group("7"))))
    }

    /// "New albums in" takes a folder like a new album; the one MatPhoto named itself stays as it is.
    @MainActor
    func testTheFolderOfTheNewAlbumsGetsANameMatPhotoTakes() async throws {
        let json = Self.review.replacingOccurrences(of: #""target":{"library":"1","folder":""}"#, with: #""target":{"library":"1","folder":"2026/24.12."}"#)
        StubServer.answers = ["GET import/t": json, "POST import/t/decide": json]
        let review = ImportReview(token: "t", api: api())
        await review.refresh()
        func sent() -> String? { (StubServer.asked("POST import/t/decide").last?.json?["target"] as? [String: Any])?["folder"] as? String }
        review.setName("Gardasee 2026", of: "5")
        let kept = await review.flush()
        XCTAssertTrue(kept)
        XCTAssertEqual(sent(), "2026/24.12.")
        review.setTargetFolder(" Oma: 80 / 24.12. ")
        let changed = await review.flush()
        XCTAssertTrue(changed)
        XCTAssertEqual(sent(), "Oma 80/24.12")
    }

    // MARK: - the review talking to MatPhoto (a stubbed server)

    private func api() -> PhotoAPI { StubServer.api }

    override func setUp() {
        StubServer.reset()
        MainActor.assumeIsolated {
            ImportUnsaved.shared.forget("t")
            ImportUnsaved.shared.notice = nil
        }
    }

    /// A name emptied is left out of a save (MatPhoto keeps its name; "" would refuse the whole save); the start sends it, MatPhoto names the album.
    func testAnEmptyNameIsLeftOutOfASaveButNotOfTheStart() throws {
        var run = try JSONDecoder().decode(ImportRun.self, from: Data(Self.review.utf8))
        run.groups[0].name = "  "
        func names(start: Bool) throws -> [Any?] {
            let decision = ImportDecision.of(groups: run.groups, target: .init(library: "1", folder: ""), start: start)
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(decision)) as? [String: Any])
            return try XCTUnwrap(object["groups"] as? [[String: Any]]).map { $0["name"] }
        }

        let saved = try names(start: false)
        XCTAssertNil(saved[0], "left out: MatPhoto keeps the name it has")
        XCTAssertEqual(saved[1] as? String, "Oma 80")
        XCTAssertEqual(try names(start: true)[0] as? String, "", "the start sends it: MatPhoto says which album needs a name")
    }

    /// "… still waiting" only for a done import that left files waiting (MatPhoto sends 0 for every other one, as for a cancelled one).
    func testTheResultSaysStillWaitingOnlyWhenFilesWait() throws {
        func run(_ state: String, waiting: String) throws -> ImportRun {
            let json = Self.review.replacingOccurrences(of: #""state":"review""#, with: #""state":"\#(state)""#)
                .replacingOccurrences(of: #""waiting":0"#, with: waiting)
            return try JSONDecoder().decode(ImportRun.self, from: Data(json.utf8))
        }

        XCTAssertEqual(try run("done", waiting: #""waiting":3"#).stillWaiting, 3)
        XCTAssertNil(try run("done", waiting: #""waiting":0"#).stillWaiting)
        XCTAssertNil(try run("cancelled", waiting: #""waiting":0"#).stillWaiting)
        XCTAssertNil(try run("failed", waiting: #""waiting":2"#).stillWaiting)
        XCTAssertNil(try run("done", waiting: #""older":true"#).stillWaiting, "an older MatPhoto")
    }

    /// Cancelling: files uploaded in the web lie only with MatPhoto until they are imported, and go with the import. Everything else stays where it is.
    func testCancellingSaysWhatBecomesOfTheFiles() throws {
        func text(_ inbox: String, _ canSkip: String) throws -> String {
            let json = Self.review.replacingOccurrences(of: #""inbox":true,"canSkip":true"#, with: #""inbox":\#(inbox),"canSkip":\#(canSkip)"#)
            return try JSONDecoder().decode(ImportRun.self, from: Data(json.utf8)).cancelText
        }

        XCTAssertEqual(try text("false", "false"), String(localized: "The uploaded files are deleted."))
        XCTAssertEqual(try text("true", "true"), String(localized: "The files stay under “Waiting for you”."))
        XCTAssertEqual(try text("false", "true"), String(localized: "The files stay where they are."))
        let older = try JSONDecoder().decode(ImportRun.self, from: Data(Self.older.utf8))
        XCTAssertEqual(older.cancelText, String(localized: "Nothing has been imported yet."), "an older MatPhoto does not say where the files lie")
    }

    /// What was changed goes first (decide, start false), then the move; its answer replaces the review. A name set to what it was changes nothing.
    @MainActor
    func testUnsavedEditsAreSavedBeforeAMove() async throws {
        let moved = Self.review.replacingOccurrences(of: #"{"id":"2","fileName":"IMG_2.JPG","fate":"skip","hasThumb":true},"#, with: "")
            .replacingOccurrences(of: #""items":[{"id":"4""#, with: #""items":[{"id":"2","fileName":"IMG_2.JPG","fate":"skip","hasThumb":true},{"id":"4""#)
        StubServer.answers = ["GET import/t": Self.review, "POST import/t/decide": Self.review, "POST import/t/move": moved]
        let review = ImportReview(token: "t", api: api(), targets: [.init(id: "1", name: "Familie")])
        await review.refresh()
        XCTAssertEqual(review.groups.count, 2)

        review.setName("Gardasee", of: "5")
        XCTAssertFalse(review.edited, "the same name is no change")
        review.setName("Gardasee 2026", of: "5")
        review.apply(.reject, to: ["1"])
        XCTAssertTrue(review.edited)

        let done = await review.move(["2"], to: "7")
        XCTAssertTrue(done)
        XCTAssertEqual(StubServer.requests.map(\.route), ["GET import/t", "POST import/t/decide", "POST import/t/move"])

        let decide = try XCTUnwrap(StubServer.requests[1].json)
        XCTAssertEqual(decide["start"] as? Bool, false)
        XCTAssertEqual((decide["groups"] as? [[String: Any]])?.first?["name"] as? String, "Gardasee 2026")
        let items = try XCTUnwrap(decide["items"] as? [[String: Any]])
        XCTAssertTrue(items.contains { $0["id"] as? String == "1" && $0["fate"] as? String == "reject" })

        let move = try XCTUnwrap(StubServer.requests[2].json)
        XCTAssertEqual(move["items"] as? [String], ["2"])
        XCTAssertEqual(move["group"] as? String, "7")

        // the answer of the move is the review now
        XCTAssertFalse(review.edited)
        XCTAssertEqual(review.group("7")?.items.map(\.id), ["2", "4"])
        XCTAssertEqual(review.group("5")?.items.map(\.id), ["1", "3"])
    }

    /// Nothing changed: the merge goes alone. A refusal says MatPhoto's words and reads the review again.
    @MainActor
    func testAMergeWithoutEditsAndARefusal() async throws {
        StubServer.answers = ["GET import/t": Self.review, "POST import/t/merge": Self.review]
        let review = ImportReview(token: "t", api: api())
        await review.refresh()
        let merged = await review.merge("7", into: "5")
        XCTAssertTrue(merged)
        XCTAssertEqual(StubServer.requests.map(\.route), ["GET import/t", "POST import/t/merge"])
        XCTAssertEqual(StubServer.requests[1].json?["into"] as? String, "5")

        StubServer.refusals = ["POST import/t/move": (409, #"{"message":"Der Import wird nicht mehr geprüft.","field":null}"#)]
        let refused = await review.move(["1"], to: nil, name: "  ")
        XCTAssertFalse(refused)
        XCTAssertEqual(review.failure, "Der Import wird nicht mehr geprüft.")
        XCTAssertTrue(StubServer.requests[2].json?["group"] is NSNull)
        XCTAssertNil(StubServer.requests[2].json?["name"], "an empty name leaves the name to MatPhoto")
        XCTAssertEqual(StubServer.requests.last?.route, "GET import/t")
    }

    /// The actions a file offers – the same in a skipped album (Import or Reject imports it out of it); no skip of single files where they would be
    /// lost (or an older MatPhoto).
    @MainActor
    func testTheActionsOfAFile() async throws {
        StubServer.answers = ["GET import/t": Self.review]
        let review = ImportReview(token: "t", api: api())
        await review.refresh()
        let group = try XCTUnwrap(review.group("5"))
        XCTAssertEqual(review.actions(for: group.items[0], in: group), [.include, .reject, .discard, .skip])
        XCTAssertEqual(review.actions(for: group.items[1], in: group), [.include, .reject, .discard, .skip, .asAlbum])
        let skipped = try XCTUnwrap(review.group("7"))
        XCTAssertEqual(review.actions(for: skipped.items[0], in: skipped), [.include, .reject, .discard, .skip, .asAlbum])
        XCTAssertEqual(review.skipTitle, String(localized: "Skip"))

        StubServer.answers = ["GET import/t": Self.review.replacingOccurrences(of: #""canSkip":true"#, with: #""canSkip":false"#)]
        await review.refresh()
        XCTAssertFalse(review.canSkipFiles)
        XCTAssertEqual(review.skipTitle, String(localized: "Don't import"))
        let upload = try XCTUnwrap(review.group("5"))
        XCTAssertEqual(review.actions(for: upload.items[0], in: upload), [.include, .reject, .discard])

        StubServer.answers = ["GET import/t": Self.older]
        await review.refresh()
        XCTAssertFalse(review.canSort)
        XCTAssertFalse(review.canSkipFiles)
    }

    /// Every album skipped: "Import" runs for an import folder (as MatPhoto: what is not imported waits there for the person, the automatic sorting leaves
    /// it, the duplicates go into the trash); a folder of a storage waits for something to do – a photo imported out of a skipped album is something.
    @MainActor
    func testEveryAlbumSkippedStartsForAnImportFolderOrWithAPhotoImportedOutOfIt() async throws {
        let skipped = Self.review.replacingOccurrences(of: #"{"id":"4","fileName":"IMG_4.JPG","fate":"discard"}"#, with: #"{"id":"4","fileName":"IMG_4.JPG"}"#)
        let review = ImportReview(token: "t", api: api())

        StubServer.answers = ["GET import/t": skipped]
        await review.refresh()
        XCTAssertTrue(review.canStart)
        review.setAction("skip", of: "5")
        XCTAssertTrue(review.canStart, "an import folder: everything waits again")

        StubServer.answers = ["GET import/t": skipped.replacingOccurrences(of: #""inbox":true"#, with: #""inbox":false"#)]
        await review.refresh()
        review.setAction("skip", of: "5")
        XCTAssertFalse(review.canStart, "a folder of a storage: nothing to do")
        review.apply(.include, to: ["4"])
        XCTAssertTrue(review.canStart, "a photo imported out of a skipped album")
        review.apply(.skip, to: ["4"])
        XCTAssertFalse(review.canStart)
        review.apply(.discard, to: ["4"])
        XCTAssertTrue(review.canStart, "a photo discarded")
    }

    /// MatPhoto's rule (`ImportService.Imports`): in a skipped album a file the person gave Import or Reject is imported out of it, one discarded is
    /// discarded, the others wait – also one its rule rejected; Reject chosen by the person for such a file takes the rule back, so it is the person's.
    @MainActor
    func testAFileImportedOrRejectedOutOfASkippedAlbumAndOneItsRuleRejected() async throws {
        let ruled = Self.review.replacingOccurrences(of: #""items":[{"id":"4","fileName":"IMG_4.JPG","fate":"discard"}]"#, with: #"""
            "items":[{"id":"4","fileName":"IMG_4.JPG","fate":"import"},{"id":"6","fileName":"IMG_6.PNG","fate":"reject","rule":{"reason":"Bildschirmfotos","then":"reject","dismissed":false}},
                     {"id":"8","fileName":"IMG_8.JPG","fate":"reject"},{"id":"10","fileName":"IMG_10.JPG","fate":"reject","rule":{"reason":"Videos","then":"suggest","dismissed":false}},
                     {"id":"11","fileName":"IMG_11.JPG"},{"id":"12","fileName":"IMG_12.JPG","fate":"discard","rule":{"reason":"Unscharf","then":"discard","dismissed":false}}]
            """#)
        StubServer.answers = ["GET import/t": ruled]
        let review = ImportReview(token: "t", api: api())
        await review.refresh()
        var group = try XCTUnwrap(review.group("7"))
        XCTAssertFalse(group.include)
        XCTAssertEqual(group.items.map { group.fate(of: $0) }, ["import", "skip", "reject", "reject", "skip", "discard"])
        XCTAssertEqual(group.items.map(\.ruleGave), [false, true, false, false, false, true])

        // the person rejects the screenshot its rule rejected: imported (rejected) out of the album, the rule taken back
        review.apply(.reject, to: ["6"])
        group = try XCTUnwrap(review.group("7"))
        XCTAssertEqual(group.fate(of: group.items[1]), "reject")
        XCTAssertEqual(group.items[1].rule?.dismissed, true)
        let decision = ImportDecision.of(groups: review.groups, target: .init(library: "1", folder: ""), start: false)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(decision)) as? [String: Any])
        let items = try XCTUnwrap(object["items"] as? [[String: Any]])
        let sent = try XCTUnwrap(items.first { $0["id"] as? String == "6" })
        XCTAssertEqual(sent["fate"] as? String, "reject")
        XCTAssertEqual(sent["dismissed"] as? Bool, true)

        // switched on again: every file as the album or its own fate
        review.setAction("import", of: "7")
        group = try XCTUnwrap(review.group("7"))
        XCTAssertEqual(group.items.map { group.fate(of: $0) }, ["import", "reject", "reject", "reject", "import", "discard"])
    }

    /// A save refused after every page of the review went (the sheet closed): nobody sees the review's alert – the refusal goes to the page that stays
    /// and the review is kept with its edits until they are saved. A page shown says it itself; a review no longer open keeps nothing.
    @MainActor
    func testASaveRefusedAfterTheReviewWasLeftIsKeptAndSaid() async throws {
        StubServer.answers = ["GET import/t": Self.review]
        StubServer.refusals = ["POST import/t/decide": (400, #"{"message":"Neue Alben nie in den Importordner.","field":"target.folder"}"#)]
        let review = ImportReview(token: "t", api: api())
        await review.refresh()
        let unsaved = ImportUnsaved.shared

        // a page shows the refusal itself
        review.pageShown("review")
        review.apply(.skip, to: ["1"])
        let shownSave = await review.flush()
        XCTAssertFalse(shownSave)
        XCTAssertEqual(review.failure, "Neue Alben nie in den Importordner.")
        XCTAssertNil(unsaved.kept("t"))
        XCTAssertNil(unsaved.notice)

        // left: the save when the page went is refused – said on the page that stays, the edits kept
        review.pageGone("review")
        review.failure = nil
        let leftSave = await review.flush()
        XCTAssertFalse(leftSave)
        XCTAssertTrue(unsaved.kept("t") === review)
        XCTAssertEqual(unsaved.notice, ImportUnsaved.Notice(message: "Neue Alben nie in den Importordner.", kept: true))
        XCTAssertTrue(review.edited)
        XCTAssertEqual(review.group("5")?.items.first?.fate, "skip")

        // opened again (reading it keeps the edits) and saved: nothing kept any more
        await review.refresh()
        XCTAssertEqual(review.group("5")?.items.first?.fate, "skip")
        StubServer.refusals = [:]
        StubServer.answers["POST import/t/decide"] = Self.review
        let saved = await review.flush()
        XCTAssertTrue(saved)
        XCTAssertNil(unsaved.kept("t"))

        // no longer in review: said, nothing kept
        unsaved.notice = nil
        StubServer.refusals = ["POST import/t/decide": (409, #"{"message":"Der Import wird nicht mehr geprüft.","field":null}"#)]
        review.apply(.reject, to: ["1"])
        let gone = await review.flush()
        XCTAssertFalse(gone)
        XCTAssertNil(unsaved.kept("t"))
        XCTAssertEqual(unsaved.notice, ImportUnsaved.Notice(message: "Der Import wird nicht mehr geprüft.", kept: false))
    }

    // MARK: - the connection breaks meanwhile

    /// The review in another state, as while MatPhoto works on it.
    private func answer(_ state: String) -> StubServer.Answer {
        .text(Self.review.replacingOccurrences(of: #""state":"review""#, with: #""state":"\#(state)""#))
    }

    /// The answer to "Import" got lost, and MatPhoto imports all the same: the page follows it and says nothing of an error (it stayed a review, and
    /// "Import" tapped once more was refused).
    @MainActor
    func testAStartWhoseAnswerGotLostIsFollowed() async throws {
        let states = [answer("review"), answer("importing"), answer("importing"), answer("done")]
        var read = 0
        StubServer.handler = { request in
            guard request.route == "GET import/t" else { return .lost(.timedOut) }
            read += 1
            return states[min(read, states.count) - 1]
        }
        var imported = 0
        let review = ImportReview(token: "t", api: api(), onImported: { imported += 1 })
        review.pause = .milliseconds(10)
        await review.refresh()
        review.start()
        await eventually("it is imported") { review.run?.state == "done" && !review.busy }
        XCTAssertNil(review.failure)
        XCTAssertEqual(imported, 1)
        XCTAssertEqual(StubServer.asked("POST import/t/decide").count, 1)
    }

    /// MatPhoto did refuse the start: the review stays, with the reason.
    @MainActor
    func testAStartThatIsRefusedSaysWhy() async throws {
        StubServer.answers = ["GET import/t": Self.review]
        StubServer.refusals = ["POST import/t/decide": (400, #"{"message":"Ein Album braucht einen Namen.","field":"group:5"}"#)]
        let review = ImportReview(token: "t", api: api())
        await review.refresh()
        review.start()
        await eventually("it is said") { review.failure != nil && !review.busy }
        XCTAssertEqual(review.failure, "Ein Album braucht einen Namen.")
        XCTAssertEqual(review.failedGroup, "5")
        XCTAssertEqual(review.run?.state, "review")
    }

    /// The connection breaks while MatPhoto imports: a word on the page, and no dialog every two seconds.
    @MainActor
    func testAnImportIsFollowedThroughABrokenConnection() async throws {
        let answers = [answer("importing"), .lost(), .lost(.notConnectedToInternet), StubServer.Answer(status: 502), answer("done")]
        var read = 0
        StubServer.handler = { _ in
            read += 1
            return answers[min(read, answers.count) - 1]
        }
        let review = ImportReview(token: "t", api: api(), targets: [.init(id: "1", name: "Familie")])
        review.pause = .milliseconds(30)
        review.appeared()
        await eventually("it is cut off") { review.isCutOff }
        XCTAssertNil(review.failure)
        await eventually("it is imported") { review.run?.state == "done" }
        XCTAssertFalse(review.isCutOff)
        XCTAssertNil(review.failure)
        XCTAssertNil(review.loadFailure)
        XCTAssertEqual(read, 5)
    }

    /// MatPhoto does not know the import any more: said once, and not asked again.
    @MainActor
    func testAnImportThatIsGoneIsSaidOnce() async throws {
        let importing = answer("importing")
        var read = 0
        StubServer.handler = { _ in
            read += 1
            return read == 1 ? importing : .refused(404, "Diesen Import gibt es nicht mehr.")
        }
        let review = ImportReview(token: "t", api: api(), targets: [.init(id: "1", name: "Familie")])
        review.pause = .milliseconds(10)
        review.appeared()
        await eventually("it is said") { review.failure == "Diesen Import gibt es nicht mehr." }
        review.failure = nil
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(review.failure)
        XCTAssertEqual(read, 2)
    }

    /// The import could not be cancelled: it is still there, and so is what was changed in it.
    @MainActor
    func testACancelThatFailedKeepsWhatWasChanged() async throws {
        StubServer.answers = ["GET import/t": Self.review]
        StubServer.refusals = ["POST import/t/cancel": (503, "")]
        let review = ImportReview(token: "t", api: api())
        await review.refresh()
        review.setName("Gardasee 2026", of: "5")
        review.cancelImport()
        await eventually("it is said, and the review read again") { review.failure != nil && StubServer.asked("GET import/t").count == 2 }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(review.edited)
        XCTAssertEqual(review.group("5")?.name, "Gardasee 2026")

        // it went through: nothing of it is left to save
        StubServer.refusals = [:]
        StubServer.answers["POST import/t/cancel"] = "{}"
        StubServer.answers["GET import/t"] = Self.review.replacingOccurrences(of: #""state":"review""#, with: #""state":"cancelled""#)
        review.cancelImport()
        await eventually("it is cancelled") { review.run?.state == "cancelled" }
        XCTAssertFalse(review.edited)
    }

    /// A page that is left while it loads says nothing: not that it failed, nor that there is nothing.
    @MainActor
    func testALoadGivenUpIsNoError() async throws {
        StubServer.answers = ["GET import/t": Self.review]
        StubServer.hold("GET import/t")
        let review = ImportReview(token: "t", api: api(), targets: [.init(id: "1", name: "Familie")])
        review.appeared()
        await eventually("it is asked for") { StubServer.requests.count == 1 }
        review.disappeared()
        await eventually("it is given up") { StubServer.cancelled == 1 }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertNil(review.loadFailure)
        XCTAssertNil(review.failure)
        XCTAssertNil(review.run)
    }

    /// "Waiting for you" asks for this device (`backup/device`, which makes it in MatPhoto) only where it backs up to; elsewhere a device folder is
    /// someone else's.
    @MainActor
    func testWaitingAsksForThisDeviceOnlyWhereItBacksUp() async throws {
        StubServer.answers = [
            "GET import/waiting": #"[{"library":"1","path":"Imports/Backup Anna iPhone","name":"Backup Anna iPhone","kind":"device","device":7,"count":4}]"#,
            "GET backup/device": #"{"id":7,"name":"iPhone","library":"1","folder":"Imports/Backup Anna iPhone"}"#,
        ]
        let connection = Connection(id: "c", kind: .matphoto, name: "MatPhoto")

        let elsewhere = try await WaitingList.rows(of: connection, api: api(), backup: nil)
        XCTAssertEqual(StubServer.requests.map(\.route), ["GET import/waiting"], "no backup/* call: it would make this device there")
        XCTAssertEqual(elsewhere.map(\.own), [false])

        StubServer.requests = []
        let target = BackupTarget(connectionID: "c", library: "1")
        let here = try await WaitingList.rows(of: connection, api: api(), backup: target)
        XCTAssertEqual(StubServer.requests.map(\.route), ["GET import/waiting", "GET backup/device"])
        XCTAssertEqual(here.map(\.own), [true])
    }

    /// The review could not be read at all: the button under the reason reads it once more, and it goes on as if nothing had been.
    @MainActor
    func testAReviewThatCouldNotBeReadIsReadAgain() async throws {
        StubServer.refusals = ["GET import/t": (503, "")]
        let review = ImportReview(token: "t", api: api(), targets: [.init(id: "1", name: "Familie")])
        review.appeared()
        await eventually("it is said") { review.loadFailure != nil }
        StubServer.refusals = [:]
        StubServer.answers = ["GET import/t": Self.review]
        try await Task.sleep(for: .milliseconds(50))
        review.readAgain()
        XCTAssertNil(review.loadFailure, "it loads")
        await eventually("it is there") { review.run?.state == "review" }
        XCTAssertNil(review.loadFailure)
    }
}
