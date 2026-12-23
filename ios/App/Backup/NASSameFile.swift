import Foundation
import SMBClient

/// Whether a file of a name and size on the NAS is the photo that goes there. The size alone proves nothing: two iPhones of one name have an IMG_0001 each, and
/// the photo of the second would count as backed up without being anywhere.
enum NASSameFile {
    /// The part looked at from either end where the times differ.
    static let edge: UInt64 = 1_000_000

    /// How far two times of the same photo lie apart at most: the disk of a NAS may keep whole or even seconds only.
    static let tolerance: TimeInterval = 2

    static func isSameTime(_ a: Date?, _ b: Date?) -> Bool {
        guard let a, let b else { return false }
        return abs(a.timeIntervalSince(b)) <= tolerance
    }

    /// Reads the first and the last megabyte of both and compares them. `there` reads that many bytes of the file on the NAS from an offset. Whatever cannot be
    /// read is not the same: the photo then goes there under a name of its own.
    static func hasSameEnds(_ file: URL, size: UInt64, there: (_ offset: UInt64, _ length: UInt32) async throws -> Data) async throws -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return false }
        defer { try? handle.close() }
        let length = min(size, edge)
        for offset in size > edge ? [0, size - edge] : [0] {
            guard length > 0 else { continue }
            guard (try? handle.seek(toOffset: offset)) != nil, let here = try? handle.read(upToCount: Int(length)), here.count == Int(length) else { return false }
            let other = try await there(offset, UInt32(length))
            guard other == here else { return false }
        }

        return true
    }
}

extension NASSession {
    /// Whether the file at `path`, which has the size of `file`, is the same one: written at the same moment (the app sets the time the photo was taken), or
    /// with the same first and last megabyte (its time could not be set, or a copy of the NAS changed it).
    func isSame(_ path: String, as file: URL, size: UInt64) async throws -> Bool {
        let taken = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
        if NASSameFile.isSameTime(await times(of: path)?.written, taken) {
            return true
        }

        do {
            return try await NASSameFile.hasSameEnds(file, size: size) { offset, length in try await self.read(path, offset: offset, length: length) }
        } catch let error as NASError where error.reaction(repeated: true) == .next || error.kind == .readOnly {
            // (it may not be read, or another device writes it: not known to be this photo)
            return false
        }
    }
}
