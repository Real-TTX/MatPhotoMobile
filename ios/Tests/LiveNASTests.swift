import XCTest
@testable import MatPhoto

/// The backup onto a NAS against a real share (the throwaway Samba of the test stack, `MATPHOTO_NAS_HOST` + `_SHARE` + `_USER` + `_PASSWORD`,
/// `_FOLDER` optional; skipped without): the file gets the time the photo was taken as its times – created and written –, also after the rename
/// from its hidden name, a second put of the same file is a duplicate, a photo and its video get one number, and an upload broken off leaves nothing.
final class LiveNASTests: XCTestCase {
    private var files: URL!

    override func setUpWithError() throws {
        files = FileManager.default.temporaryDirectory.appendingPathComponent("nas-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: files)
    }

    private func account() throws -> NASAccount {
        let environment = ProcessInfo.processInfo.environment
        guard let host = environment["MATPHOTO_NAS_HOST"], !host.isEmpty,
              let share = environment["MATPHOTO_NAS_SHARE"], !share.isEmpty else {
            throw XCTSkip("no test NAS (MATPHOTO_NAS_HOST, MATPHOTO_NAS_SHARE)")
        }
        return NASAccount(connectionID: "live-nas", host: host, share: share, folder: environment["MATPHOTO_NAS_FOLDER"] ?? "",
                          user: environment["MATPHOTO_NAS_USER"] ?? "", password: environment["MATPHOTO_NAS_PASSWORD"] ?? "")
    }

    private func file(_ name: String, bytes: Int) throws -> URL {
        let url = files.appendingPathComponent(name)
        try Data((0..<bytes).map { UInt8($0 % 251) }).write(to: url)
        return url
    }

    /// What the test wrote goes, whatever it found.
    private func clear(_ folder: String, _ names: [String], _ session: NASSession) async {
        for name in names {
            await session.remove("\(folder)/\(name)")
        }

        await session.close()
    }

    func testAPutFileHasTheTimeThePhotoWasTaken() async throws {
        let session = NASSession(account: try account())
        try await session.open()
        let local = try file("IMG_\(UUID().uuidString.prefix(6)).JPG", bytes: 4096)
        // 4 May 2019, 13:14:15 UTC – whole seconds: FILETIME keeps 100 ns, Samba may keep less
        let taken = Date(timeIntervalSince1970: 1_556_975_655)
        try FileManager.default.setAttributes([.modificationDate: taken, .creationDate: taken], ofItemAtPath: local.path)

        let folder = session.path("Imports/Backup LiveNASTests/2019/2019.05")
        let first = try await session.put(local, folder: folder, name: local.lastPathComponent, key: "a|1") { _ in }
        XCTAssertFalse(first.duplicate)
        let times = await session.times(of: first.path)
        let again = try await session.put(local, folder: folder, name: local.lastPathComponent, key: "a|1") { _ in }
        await session.remove(first.path)
        await session.close()

        let written = try XCTUnwrap(times?.written, "the file is on the share")
        XCTAssertEqual(written.timeIntervalSince1970, taken.timeIntervalSince1970, accuracy: 2, "written: \(written)")
        XCTAssertEqual(try XCTUnwrap(times?.created).timeIntervalSince1970, taken.timeIntervalSince1970, accuracy: 2, "created")
        XCTAssertTrue(again.duplicate, "the same name and size: the same photo")
        XCTAssertEqual(again.path, first.path)
    }

    /// Two iPhones of one name back up into one folder, both with an IMG_0001.
    func testAPhotoAndItsVideoGetOneNumber() async throws {
        let session = NASSession(account: try account())
        try await session.open()
        let stem = "IMG_\(UUID().uuidString.prefix(6))"
        let folder = session.path("Imports/Backup LiveNASTests/2019/2019.06")
        let other = try await session.put(try file("other.HEIC", bytes: 100), folder: folder, name: "\(stem).HEIC", key: "other|1") { _ in }

        let photo = try file("\(stem).HEIC", bytes: 200)
        let video = try file("\(stem).MOV", bytes: 300)
        let sizes: [(name: String, size: UInt64?, file: URL?)] = [("\(stem).HEIC", 200, photo), ("\(stem).MOV", 300, video)]
        let number = try await session.number(for: sizes, in: folder)
        let first = try await session.put(photo, folder: folder, name: photo.lastPathComponent, number: number, key: "a|1") { _ in }
        let second = try await session.put(video, folder: folder, name: video.lastPathComponent, number: number, key: "a|9") { _ in }
        // the same photo once more (a new installation of the app): it is there
        let again = try await session.number(for: sizes, in: folder)
        let there = try await session.put(video, folder: folder, name: video.lastPathComponent, number: again, key: "a|9") { _ in }
        await clear(folder, ["\(stem).HEIC", "\(stem) (2).HEIC", "\(stem) (2).MOV"], session)

        XCTAssertEqual(other.path, "\(folder)/\(stem).HEIC")
        XCTAssertEqual(number, 2)
        XCTAssertEqual(first.path, "\(folder)/\(stem) (2).HEIC")
        XCTAssertEqual(second.path, "\(folder)/\(stem) (2).MOV")
        XCTAssertEqual(again, 2)
        XCTAssertTrue(there.duplicate)
        XCTAssertEqual(there.path, second.path)
    }

    /// The iPhone left the Wi-Fi in the middle of a video: the next try writes over what is there, under the same hidden name, and nothing stays behind.
    func testAnUploadBrokenOffLeavesNoHalfFile() async throws {
        let session = NASSession(account: try account())
        try await session.open()
        let folder = session.path("Imports/Backup LiveNASTests/2019/2019.07")
        let name = "IMG_\(UUID().uuidString.prefix(6)).MOV"
        let video = try file(name, bytes: 40_000_000)
        var broken = false
        do {
            _ = try await session.put(video, folder: folder, name: name, key: "v|1") { fraction in
                if fraction > 0.2, !broken {
                    broken = true
                    session.disconnect()
                }
            }
            XCTFail("the connection broke off")
        } catch {
            XCTAssertNotNil(error as? NASError)
        }

        XCTAssertTrue(broken)
        try await session.reopen()
        let sent = try await session.put(video, folder: folder, name: name, key: "v|1") { _ in }
        let size = try await session.size(of: sent.path)
        let left = try await session.files(in: folder).filter { $0.contains(name) }
        await clear(folder, [name], session)

        XCTAssertFalse(sent.duplicate)
        XCTAssertEqual(size, 40_000_000)
        XCTAssertEqual(left, [name], "no half beside it")
    }

    /// The hidden file by which the app knows the place again (`NASPlace`): somebody empties the folder, and what was backed up would still count as backed up.
    func testAFolderThatWasEmptiedStopsTheTarget() async throws {
        let account = try account()
        let place = NASSession(account: account).path("Imports/Backup LiveNASTests/place")
        let session = NASSession(account: NASAccount(connectionID: "live-nas", host: account.host, share: account.share, folder: place, user: account.user,
                                                     password: account.password))
        let ledger = BackupLedger(folder: files.appendingPathComponent("ledger"), build: "1")
        let file = session.path(NASSession.markName)
        try await session.open()
        // (one of a run that was broken off)
        await session.remove(file)

        let atFirst = try await NASPlace.isSame(session, ledger)
        let id = try await session.mark()
        ledger.markAsset("a")
        try await session.leaveMark("another")
        let kept = try await session.mark()
        let names = try await session.files(in: place)
        let later = try await NASPlace.isSame(session, ledger)

        await session.remove(file)
        let emptied = try await NASPlace.isSame(session, ledger)
        let stop = ledger.placeStop
        let left = try await session.mark()

        // the person goes on with new photos only
        ledger.acceptPlace()
        let accepted = try await NASPlace.isSame(session, ledger)
        let new = try await session.mark()
        await clear(place, [NASSession.markName], session)

        XCTAssertTrue(atFirst)
        XCTAssertNotNil(id)
        XCTAssertEqual(kept, id, "it is left there once")
        XCTAssertEqual(names, [NASSession.markName], "one small hidden file, nothing else")
        XCTAssertTrue(names.allSatisfy { $0.hasPrefix(".") })
        XCTAssertTrue(later)
        XCTAssertFalse(emptied)
        XCTAssertEqual(stop, .placeLost)
        XCTAssertNil(left, "nothing is left there before the person said how to go on")
        XCTAssertTrue(accepted)
        XCTAssertNotNil(new)
        XCTAssertNotEqual(new, id)
        XCTAssertEqual(ledger.place.id, new)
        XCTAssertTrue(ledger.isDone(asset: "a"))
    }

    /// The NAS went off while the file was written.
    func testAnEmptyHiddenFileIsWrittenAnew() async throws {
        let account = try account()
        let place = NASSession(account: account).path("Imports/Backup LiveNASTests/place empty")
        let session = NASSession(account: NASAccount(connectionID: "live-nas", host: account.host, share: account.share, folder: place, user: account.user,
                                                     password: account.password))
        try await session.open()
        let file = session.path(NASSession.markName)
        await session.remove(file)
        try await session.leaveMark("")
        let empty = try await session.mark()
        try await session.leaveMark("this NAS")
        let whole = try await session.mark()
        await clear(place, [NASSession.markName], session)

        XCTAssertEqual(empty, "")
        XCTAssertEqual(whole, "this NAS")
    }

    /// An account, a share: a folder there is none of is an answer, not a lost connection.
    func testAFileThereIsNoneOfHasNoSize() async throws {
        let session = NASSession(account: try account())
        try await session.open()
        let folder = session.path("Imports/Backup LiveNASTests/2019")
        try await session.ensureFolder(folder)
        let file = try await session.size(of: "\(folder)/gone.jpg")
        let below = try await session.size(of: "\(folder)/gone/gone.jpg")
        XCTAssertNil(file)
        XCTAssertNil(below)
        await session.close()
        session.disconnect()
        do {
            _ = try await session.size(of: "\(folder)/gone.jpg")
            XCTFail("a NAS that does not answer has not said that there is none")
        } catch {
            XCTAssertNotNil(error as? NASError)
        }
    }
}
