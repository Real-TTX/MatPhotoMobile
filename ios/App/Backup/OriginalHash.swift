import CryptoKit
import Foundation

/// The content hash of an original by the rule of MatPhoto (`MediaIndexer.HashFileAsync`; `Media.contentHash` in its API): a photo is the SHA-256 of its bytes,
/// a video of up to 64 MB too, a larger one that of its size (8 bytes, little endian), its first and its last 4 MB. Another rule here would find nothing there.
enum OriginalHash {
    static let whole: Int64 = 64 * 1024 * 1024
    static let sample = 4 * 1024 * 1024

    struct File: Equatable, Sendable {
        /// 64 lowercase hex digits.
        let hash: String
        let size: Int64
    }

    /// Nil when the file cannot be read to its end, or nothing is in it (every empty file has the same hash): it is uploaded as ever.
    static func of(_ file: URL, isVideo: Bool, whole: Int64 = Self.whole, sample: Int = Self.sample) -> File? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let end = try? handle.seekToEnd(), let size = Int64(exactly: end), size > 0 else { return nil }
        var hash = SHA256()
        if isVideo, size > whole {
            withUnsafeBytes(of: size.littleEndian) { hash.update(bufferPointer: $0) }
            let part = min(size, Int64(sample))
            guard add(part, from: 0, of: handle, to: &hash), add(part, from: size - part, of: handle, to: &hash) else { return nil }
        } else {
            guard add(size, from: 0, of: handle, to: &hash) else { return nil }
        }

        return File(hash: hash.finalize().map { String(format: "%02x", $0) }.joined(), size: size)
    }

    /// In pieces, each in a pool of its own: a photo of 100 MB never lies in the memory whole.
    private static func add(_ count: Int64, from offset: Int64, of handle: FileHandle, to hash: inout SHA256) -> Bool {
        guard (try? handle.seek(toOffset: UInt64(offset))) != nil else { return false }
        var left = count
        while left > 0 {
            let read = autoreleasepool { () -> Int in
                guard let data = try? handle.read(upToCount: Int(min(left, 1_000_000))) else { return 0 }
                hash.update(data: data)
                return data.count
            }
            guard read > 0 else { return false }
            left -= Int64(read)
        }

        return true
    }
}
