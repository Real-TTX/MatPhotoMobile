import MatKit
import XCTest
@testable import MatPhoto

/// The photo of another iPhone with the same name and size is not this one: taken for it, the second would never reach the NAS.
final class NASSameFileTests: XCTestCase {
    private func file(_ data: Data) throws -> URL {
        let folder = scratchFolder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("IMG_0001.HEIC")
        try data.write(to: url)
        return url
    }

    /// Compares `here` with `there` as if that lay on the NAS; how many bytes were read from it.
    private func compare(_ here: Data, _ there: Data) async throws -> (same: Bool, read: Int) {
        let read = Box(0)
        let same = try await NASSameFile.hasSameEnds(file(here), size: UInt64(here.count)) { offset, length in
            let part = there.dropFirst(Int(offset)).prefix(Int(length))
            read.value += part.count
            return Data(part)
        }
        return (same, read.value)
    }

    func testTheTimeOfAPhotoIsKeptToASecondOrTwo() {
        let taken = Date(timeIntervalSince1970: 1_556_975_655.4)
        XCTAssertTrue(NASSameFile.isSameTime(taken, Date(timeIntervalSince1970: 1_556_975_654)))
        XCTAssertFalse(NASSameFile.isSameTime(taken, taken.addingTimeInterval(60)))
        XCTAssertFalse(NASSameFile.isSameTime(taken, nil), "a NAS that says no time proves nothing")
    }

    func testTheEndsSayWhetherItIsTheSamePhoto() async throws {
        var large = Data(repeating: 7, count: 3_000_000)
        large[2_999_999] = 1
        let same = try await compare(large, large)
        XCTAssertTrue(same.same)
        XCTAssertEqual(same.read, 2_000_000, "of a video only the ends are read")

        var end = large
        end[2_999_990] = 9
        var start = large
        start[3] = 9
        for other in [end, start] {
            let answer = try await compare(large, other)
            XCTAssertFalse(answer.same)
        }

        let small = try await compare(Data("photo".utf8), Data("photo".utf8))
        XCTAssertTrue(small.same)
        XCTAssertEqual(small.read, 5)
        let other = try await compare(Data("photo".utf8), Data("phota".utf8))
        XCTAssertFalse(other.same)
        let short = try await compare(Data("photo".utf8), Data("ph".utf8))
        XCTAssertFalse(short.same, "what was not read whole is not known to be the same")
    }

    /// The photo of the other iPhone has the size of this one: the photo and its video both take the next number.
    func testOneOfTheSameSizeThatIsAnotherPhotoTakesTheNextNumber() async throws {
        let there: [String: UInt64] = ["IMG_1.HEIC": 10, "IMG_1.MOV": 21]
        let files: [(name: String, size: UInt64?)] = [("IMG_1.HEIC", 10), ("IMG_1.MOV", 20)]
        let number = try await NASName.number(for: files, taken: { there[$0] }) { _, _ in false }
        XCTAssertEqual(number, 2)
        let photo: [String: UInt64] = ["IMG_1.HEIC": 10]
        let another = try await NASName.number(for: files, taken: { photo[$0] }) { _, _ in false }
        XCTAssertEqual(another, 2)
        let its = try await NASName.number(for: files, taken: { photo[$0] }) { name, index in name == "IMG_1.HEIC" && index == 0 }
        XCTAssertEqual(its, 1, "the photo went before, its video did not")
    }

    /// The app installed anew finds the name of the iPhone, else everything goes into a second folder.
    func testTheNameOfTheIPhoneOutlivesAReinstall() throws {
        let suite = "test.\(UUID().uuidString)"
        let keychain = KeychainStore(service: suite)
        let before = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            before.removePersistentDomain(forName: suite)
            keychain.delete("device.name")
        }

        DeviceIdentity.settleName(defaults: before, keychain: keychain)
        XCTAssertNil(before.string(forKey: "device.name"), "no name was chosen: that of the model")
        before.set("Annas iPhone", forKey: "device.name")
        DeviceIdentity.settleName(defaults: before, keychain: keychain)
        try XCTSkipIf(keychain.read("device.name") == nil, "the simulator keeps nothing in the keychain of an unsigned app")

        before.removePersistentDomain(forName: suite)
        DeviceIdentity.settleName(defaults: before, keychain: keychain)
        XCTAssertEqual(before.string(forKey: "device.name"), "Annas iPhone")
        before.set("Bens iPhone", forKey: "device.name")
        DeviceIdentity.settleName(defaults: before, keychain: keychain)
        XCTAssertEqual(keychain.read("device.name"), "Bens iPhone")
    }
}
