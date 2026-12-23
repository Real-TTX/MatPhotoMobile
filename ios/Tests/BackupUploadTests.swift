import MatKit
@testable import MatPhoto
import Photos
import XCTest

/// The files of a photo, the uploads on their way, and which answer of a server proves that a file is there.
final class BackupUploadTests: XCTestCase {
    // MARK: - the files of a photo

    private func files(_ types: [PHAssetResourceType], video: Bool = false, live: Bool = false) -> [PHAssetResourceType] {
        BackupFiles.pick(types, video: video, live: live).map { types[$0] }
    }

    func testTheRAWBesideAJPEGGoesToo() {
        XCTAssertEqual(files([.photo, .alternatePhoto]), [.photo, .alternatePhoto])
        XCTAssertEqual(files([.alternatePhoto, .photo]), [.photo, .alternatePhoto])
        XCTAssertEqual(files([.photo, .alternatePhoto, .pairedVideo], live: true), [.photo, .alternatePhoto, .pairedVideo])
    }

    func testAPhotoGoesAsTheCameraWroteIt() {
        XCTAssertEqual(files([.photo]), [.photo])
        XCTAssertEqual(files([.photo, .adjustmentData, .fullSizePhoto]), [.photo], "not the edits of the Photos app")
        XCTAssertEqual(files([.fullSizePhoto]), [.fullSizePhoto], "nothing else is there")
        XCTAssertEqual(files([.photo, .pairedVideo, .fullSizePhoto, .fullSizePairedVideo], live: true), [.photo, .pairedVideo])
        XCTAssertEqual(files([.photo, .pairedVideo]), [.photo], "a Live Photo switched off is a photo")
        XCTAssertEqual(files([.video, .adjustmentData, .fullSizeVideo], video: true), [.video])
        XCTAssertEqual(files([.adjustmentData]), [])
    }

    func testTheFilesOfAPhotoHaveNamesOfTheirOwn() {
        let all: [PHAssetResourceType] = [.photo, .alternatePhoto, .pairedVideo]
        let names = all.map { BackupFiles.name("A/L0/001", $0) }
        XCTAssertEqual(Set(names).count, 3)
        XCTAssertEqual(names[0], BackupFiles.Name(asset: "A/L0/001", resource: "photo"))
        XCTAssertEqual(names[1].resource, "photo", "MatPhoto knows photo, video and pairedVideo")
        XCTAssertEqual(names[2], BackupFiles.Name(asset: "A/L0/001", resource: "pairedVideo"))
        XCTAssertEqual(BackupFiles.name("A", .video).resource, "video")
        XCTAssertTrue(names.allSatisfy { BackupFiles.asset(of: $0) == "A/L0/001" })
        XCTAssertEqual(Set(all.map { BackupFiles.key("A/L0/001", $0) }).count, 3)
        XCTAssertEqual(BackupFiles.key("A", .photo), "A|1", "as in the lists of older versions")
    }

    // MARK: - uploads on their way

    func testAnUploadCountsOnlyForItsOwnTarget() {
        XCTAssertEqual(BackupUploads.target(of: "a", targets: ["a", "b"], firstMatPhoto: "b"), "a")
        XCTAssertNil(BackupUploads.target(of: "gone", targets: ["a", "b"], firstMatPhoto: "a"), "switched off: not counted for the other MatPhoto")
        XCTAssertEqual(BackupUploads.target(of: nil, targets: ["a", "b"], firstMatPhoto: "a"), "a", "the first version named none")
        XCTAssertNil(BackupUploads.target(of: nil, targets: [], firstMatPhoto: nil))
    }

    func testAPhotoThePersonDoesNotWantThereAnyMoreIsTakenBack() {
        let unwanted = BackupUploads.unwanted(["kept", "never", "deselected", "deleted"], never: ["never", "another"],
                                              onIPhone: ["kept", "never", "deselected"], chosen: ["kept", "never"])
        XCTAssertEqual(unwanted, ["never", "deselected"], "one deleted from the iPhone meanwhile goes on: its copy is the last one")
    }

    /// The way the app itself proposes: an album "Never back up" in Photos, and photos put into it there.
    func testAPhotoHiddenOrPutIntoTheNeverAlbumAfterItWasPlannedIsTakenBack() {
        let unwanted = BackupUploads.unwanted(["kept", "hidden", "put into the album"], never: ["put into the album"],
                                              onIPhone: ["kept", "hidden", "put into the album"], chosen: ["kept", "put into the album"])
        XCTAssertEqual(unwanted, ["hidden", "put into the album"])

        // nobody says which photos those are, so every upload is looked through whenever Photos may have changed
        XCTAssertEqual(BackupUploads.review(after: .settings), .everything)
        for event in [BackupUploads.Event.library, .appOpened, .appWoken] {
            XCTAssertEqual(BackupUploads.review(after: event), .photos, "\(event): the others go on, a large video would start from zero")
        }

        XCTAssertEqual(BackupUploads.review(after: .uploadsEnded), .none)
    }

    func testAnUploadFollowsTheRuleForMobileData() {
        // unchanged: left alone
        XCTAssertEqual(BackupUploads.fate(wanted: true, metered: false, wifiOnly: true, open: true), .keep)
        XCTAssertEqual(BackupUploads.fate(wanted: true, metered: true, wifiOnly: false, open: true), .keep)
        // "Only over Wi-Fi" switched on holds at once
        XCTAssertEqual(BackupUploads.fate(wanted: true, metered: true, wifiOnly: true, open: true), .replace)
        XCTAssertEqual(BackupUploads.fate(wanted: true, metered: true, wifiOnly: true, open: false), .replace)
        // switched off: anew while the app is open, else it would wait longer than before
        XCTAssertEqual(BackupUploads.fate(wanted: true, metered: false, wifiOnly: false, open: true), .replace)
        XCTAssertEqual(BackupUploads.fate(wanted: true, metered: false, wifiOnly: false, open: false), .keep)
        XCTAssertEqual(BackupUploads.fate(wanted: false, metered: false, wifiOnly: true, open: true), .cancel)
    }

    /// 300 uploads waited for Wi-Fi with the old key while the iPhone was connected again: refused at home, they stopped the backup with a key that was fine.
    func testAnUploadWithTheKeyOfAnEarlierSignInStopsNothing() {
        XCTAssertTrue(BackupUploads.isSignedIn(sent: "Bearer new", current: "Bearer new"), "refused with the key of now: the target stops")
        XCTAssertFalse(BackupUploads.isSignedIn(sent: "Bearer old", current: "Bearer new"))
        XCTAssertTrue(BackupUploads.isSignedIn(sent: "Bearer old", current: nil), "there is no key any more: the target stops")
        XCTAssertTrue(BackupUploads.isSignedIn(sent: nil, current: "Bearer new"), "nobody can tell")

        // connected again: what still waits with iOS goes with the key of now, whatever the network and whether the app is open
        XCTAssertEqual(BackupUploads.fate(wanted: true, metered: false, wifiOnly: true, open: true, signedIn: false), .replace)
        XCTAssertEqual(BackupUploads.fate(wanted: true, metered: false, wifiOnly: false, open: false, signedIn: false), .replace)
        XCTAssertEqual(BackupUploads.fate(wanted: false, metered: false, wifiOnly: true, open: true, signedIn: false), .cancel)
    }

    func testAnUploadOnlyOverWiFiUsesNoHotspotEither() {
        var request = URLRequest(url: URL(string: "https://photo.example.com")!)
        request.allowMetered(false)
        XCTAssertEqual([request.allowsCellularAccess, request.allowsExpensiveNetworkAccess, request.allowsConstrainedNetworkAccess], [false, false, false])
        request.allowMetered(true)
        XCTAssertEqual([request.allowsCellularAccess, request.allowsExpensiveNetworkAccess, request.allowsConstrainedNetworkAccess], [true, true, true])
    }

    // MARK: - an upload that did not go

    private func outcome(_ status: Int, _ body: String = "") -> BackupUploads.Outcome {
        BackupUploads.outcome(status: status, data: Data(body.utf8))
    }

    func testWhatItMeansThatAFileWasNotTaken() {
        let words = #"{"error":"file","message":"Der Speicher ist voll.","field":"file"}"#
        XCTAssertEqual(outcome(200, #"{"state":"waiting"}"#), .accepted)
        XCTAssertEqual(outcome(200, page), .foreign, "the page of a hotspot")
        XCTAssertEqual(outcome(204), .foreign)
        // a rule in front of MatPhoto refuses one photo each time: about the iPhone only MatPhoto itself says something
        for status in [403, 404, 409] {
            XCTAssertEqual(outcome(status, words), .device, "\(status)")
            XCTAssertEqual(outcome(status, page), .doubt, "\(status) of something in between")
            XCTAssertEqual(outcome(status), .doubt, "\(status)")
        }

        for body in [words, page, ""] {
            XCTAssertEqual(outcome(401, body), .device, "the key, whoever refuses it")
        }

        // MatPhoto says that it does not take the file; without its words a proxy may have said so, whose limit can be raised
        for status in [400, 413, 415] {
            XCTAssertEqual(outcome(status, words), .refused, "\(status)")
            XCTAssertEqual(outcome(status, page), .doubt, "\(status) of something in between")
            XCTAssertEqual(outcome(status), .doubt, "\(status)")
        }

        // it cannot store just this one, say: that counts against the photo once another one went. A server that is away says nothing about a photo.
        XCTAssertEqual(outcome(500, words), .doubt)
        XCTAssertEqual(outcome(507, words), .full, "no room for the others either")
        for status in [500, 502, 503, 504, 520, 429, 408] {
            XCTAssertEqual(outcome(status, page), .busy, "\(status)")
        }

        XCTAssertEqual(outcome(503, words), .busy, "MatPhoto restarts, and says so")
        XCTAssertEqual(outcome(400, #"{"message":"Expected a multipart/form-data body."}"#), .busy, "the body broke off halfway")
    }

    func testAnUploadThatEndedWithoutAnAnswer() {
        XCTAssertEqual(BackupUploads.outcome(of: URLError(.notConnectedToInternet)), .busy)
        XCTAssertEqual(BackupUploads.outcome(of: URLError(.timedOut)), .busy)
        XCTAssertEqual(BackupUploads.outcome(of: URLError(.cancelled)), .takenBack)
        let swipedAway = NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled,
                                 userInfo: [NSURLErrorBackgroundTaskCancelledReasonKey: NSURLErrorCancelledReasonUserForceQuitApplication])
        XCTAssertEqual(BackupUploads.outcome(of: swipedAway), .brokenOff, "nobody took it back")
    }

    /// Deleted from the iPhone while its upload waited: the body of the upload is the last copy of the photo.
    func testTheLastCopyOfAPhotoIsKeptUntilMatPhotoHasIt() {
        let kept: Set<BackupUploads.Outcome> = [.foreign, .doubt, .busy, .full, .device, .brokenOff]
        for outcome in BackupUploads.Outcome.allCases {
            XCTAssertEqual(BackupUploads.keepsBody(outcome, onIPhone: false), kept.contains(outcome), "\(outcome)")
            XCTAssertFalse(BackupUploads.keepsBody(outcome, onIPhone: true), "\(outcome): it is read again")
        }

        // it goes again by itself, ever more seldom, and never not at all
        XCTAssertEqual(BackupUploads.wait(tries: 0), 0, "ended with the app: at once")
        XCTAssertEqual((1...7).map { BackupUploads.wait(tries: $0) / 60 }, [1, 5, 15, 60, 6 * 60, 24 * 60, 24 * 60])
    }

    /// MatPhoto was away for the night, and the last copy waited up to a day for its next try: "Back up now" did nothing for it.
    func testTheLastCopiesGoWhenThePersonLooksOrAsks() {
        for event in [BackupUploads.Event.appOpened, .askedFor, .settings, .networkBack] {
            XCTAssertTrue(BackupUploads.releasesHeld(after: event), "\(event)")
        }

        for event in [BackupUploads.Event.appWoken, .uploadsEnded, .library] {
            XCTAssertFalse(BackupUploads.releasesHeld(after: event), "\(event): the waits would never grow")
        }
    }

    // MARK: - what MatPhoto says to this iPhone

    func testMatPhotoStopsATargetOnlyWithSomethingThePersonCanChange() {
        func refusal(_ status: Int, _ body: String = "", knew: Bool = true) -> BackupRefusal {
            BackupRefusal.of(MatAPIError.from(status: status, data: Data(body.utf8)), knew: knew)
        }

        func passes(_ refusal: BackupRefusal) -> Bool {
            if case .later = refusal { return true }
            return false
        }

        let gone = #"{"error":"not_found","message":"Diese Bibliothek gibt es nicht mehr.","field":"library"}"#
        XCTAssertEqual(refusal(401), .signedOut)
        XCTAssertEqual(refusal(404, gone), .stop("Diese Bibliothek gibt es nicht mehr."), "its own words, not that it is too old")
        XCTAssertEqual(refusal(409, #"{"message":"Kein Import-Ordner."}"#), .stop("Kein Import-Ordner."))
        XCTAssertFalse(passes(refusal(403)))
        XCTAssertFalse(passes(refusal(404, knew: false)), "an older MatPhoto has no backup of devices")
        XCTAssertEqual(refusal(400, #"{"message":"Der Header X-Mat-Device nennt das Gerät.","field":"device"}"#), .later(nil),
                       "the keychain could not be read at that moment: nothing the person can change")

        XCTAssertTrue(passes(refusal(404)), "it knew this iPhone: a proxy answers while MatPhoto is updated")
        XCTAssertTrue(passes(refusal(409)))
        XCTAssertTrue(passes(refusal(502, "<html></html>")))
        XCTAssertTrue(passes(BackupRefusal.of(URLError(.notConnectedToInternet), knew: false)))
        XCTAssertEqual(BackupRefusal.of(CancellationError(), knew: true), .later(nil))
    }

    // MARK: - the answer

    private let page = "<!DOCTYPE html><html><body>Bitte melde dich an.</body></html>"

    func testOnlyTheWordOfMatPhotoProvesThatAFileIsThere() {
        for answer in [page, "", "{}", "[]", "OK", #""waiting""#, #"{"state":null}"#, #"{"state":"ok"}"#, #"{"status":"waiting"}"#] {
            XCTAssertNil(BackupFileAnswer.accepted(Data(answer.utf8)), answer)
        }

        for state in ["waiting", "imported", "there", "discarded"] {
            let answer = BackupFileAnswer.accepted(Data(#"{"state":"\#(state)","path":"Imports/x.jpg","mediaId":47}"#.utf8))
            XCTAssertEqual(answer?.state, state)
            XCTAssertEqual(answer?.isDuplicate, state != "waiting", "only a waiting one was written now")
        }
    }

    func testAFileCountsAsKnownOnlyWithAWordOfMatPhoto() throws {
        func known(_ state: String) throws -> Bool {
            try JSONDecoder().decode(BackupKnown.self, from: Data(#"{"asset":"A","resource":"photo"\#(state)}"#.utf8)).isKnown
        }

        XCTAssertTrue(try known(#","state":"waiting""#))
        XCTAssertTrue(try known(#","state":"discarded""#))
        XCTAssertFalse(try known(#","state":"unknown""#))
        XCTAssertFalse(try known(#","state":"later""#), "a word this version does not know")
        XCTAssertFalse(try known(#","state":null"#))
        XCTAssertFalse(try known(""))
    }

    /// The share extension uploads into an album: MatPhoto answers with the photo.
    func testASharedPhotoIsThereOnlyWhenMatPhotoAnswersWithIt() throws {
        func outcome(_ status: Int, _ body: String, _ headers: [String: String] = [:]) throws -> UploadBody.Outcome? {
            let url = try XCTUnwrap(URL(string: "https://photo.example.com"))
            return UploadBody.outcome(try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)), Data(body.utf8))
        }

        XCTAssertEqual(try outcome(200, #"{"id":47,"name":"IMG_1.JPG"}"#), .saved)
        XCTAssertEqual(try outcome(201, #"{"id":"47"}"#), .saved)
        XCTAssertEqual(try outcome(200, #"{"id":47}"#, ["X-MatPhoto-Duplicate": "true"]), .duplicate)
        for answer in [page, "", "{}", "[]", #"{"id":null}"#] {
            XCTAssertNil(try outcome(200, answer), answer)
        }

        XCTAssertNil(try outcome(500, #"{"id":47}"#))
        XCTAssertNil(try outcome(302, page, ["X-MatPhoto-Duplicate": "true"]))
    }
}
