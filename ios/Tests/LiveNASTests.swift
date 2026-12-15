import XCTest
@testable import MatPhoto

/// The backup onto a NAS against a real share (the throwaway Samba of the test stack, `MATPHOTO_NAS_HOST` + `_SHARE` + `_USER` + `_PASSWORD`,
/// `_FOLDER` optional; skipped without): the file gets the time the photo was taken as its times – created and written –, also after the rename
/// from its hidden name, and a second put of the same file is a duplicate.
final class LiveNASTests: XCTestCase {
    private func account() throws -> NASAccount {
        let environment = ProcessInfo.processInfo.environment
        guard let host = environment["MATPHOTO_NAS_HOST"], !host.isEmpty,
              let share = environment["MATPHOTO_NAS_SHARE"], !share.isEmpty else {
            throw XCTSkip("no test NAS (MATPHOTO_NAS_HOST, MATPHOTO_NAS_SHARE)")
        }
        return NASAccount(connectionID: "live-nas", host: host, share: share, folder: environment["MATPHOTO_NAS_FOLDER"] ?? "",
                          user: environment["MATPHOTO_NAS_USER"] ?? "", password: environment["MATPHOTO_NAS_PASSWORD"] ?? "")
    }

    func testAPutFileHasTheTimeThePhotoWasTaken() async throws {
        let session = NASSession(account: try account())
        try await session.open()
        let local = FileManager.default.temporaryDirectory.appendingPathComponent("IMG_\(UUID().uuidString.prefix(6)).JPG")
        try Data((0..<4096).map { UInt8($0 % 251) }).write(to: local)
        defer { try? FileManager.default.removeItem(at: local) }
        // 4 May 2019, 13:14:15 UTC – whole seconds: FILETIME keeps 100 ns, Samba may keep less
        let taken = Date(timeIntervalSince1970: 1_556_975_655)
        try FileManager.default.setAttributes([.modificationDate: taken, .creationDate: taken], ofItemAtPath: local.path)

        let folder = session.path("Imports/Backup LiveNASTests/2019/2019.05")
        let first = try await session.put(local, folder: folder, name: local.lastPathComponent) { _ in }
        XCTAssertFalse(first.duplicate)
        let times = await session.times(of: first.path)
        let again = try await session.put(local, folder: folder, name: local.lastPathComponent) { _ in }
        await session.remove(first.path)
        await session.close()

        let written = try XCTUnwrap(times?.written, "the file is on the share")
        XCTAssertEqual(written.timeIntervalSince1970, taken.timeIntervalSince1970, accuracy: 2, "written: \(written)")
        XCTAssertEqual(try XCTUnwrap(times?.created).timeIntervalSince1970, taken.timeIntervalSince1970, accuracy: 2, "created")
        XCTAssertTrue(again.duplicate, "the same name and size: the same photo")
        XCTAssertEqual(again.path, first.path)
    }
}
