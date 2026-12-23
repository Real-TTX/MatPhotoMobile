import Foundation
import UniformTypeIdentifiers

/// How the share extension gets what was shared: as a file. When iOS gives none, a picture is asked for as bytes (a screenshot just taken has no file); a video
/// never is – its bytes would stand whole in the memory of the extension, which iOS ends at some 120 MB, and all the photos chosen with it were lost.
enum ShareLoading {
    /// With less free the copy of a video finds no room, whatever iOS says of it.
    static let roomForVideo: Int64 = 500_000_000

    static func asksForBytes(_ type: UTType, after error: Error?) -> Bool {
        type.conforms(to: .image) && !type.conforms(to: .movie) && !isFull(error)
    }

    /// Whether it did not come because the iPhone is full. `free`: what is free on it (nil: not known).
    static func isTooFull(_ error: Error?, for type: UTType, free: Int64?) -> Bool {
        isFull(error) || (type.conforms(to: .movie) && (free ?? .max) < roomForVideo)
    }

    /// There was no room to write the file. iOS wraps what the file system said.
    static func isFull(_ error: Error?) -> Bool {
        var open = error.map { [$0 as NSError] } ?? []
        var looked = 0
        while let next = open.popLast(), looked < 16 {
            looked += 1
            switch next.domain {
            case NSCocoaErrorDomain where next.code == NSFileWriteOutOfSpaceError: return true
            case NSPOSIXErrorDomain where next.code == Int(ENOSPC) || next.code == Int(EDQUOT): return true
            default: open += next.underlyingErrors.map { $0 as NSError }
            }
        }

        return false
    }

    static func free() -> Int64? {
        (try? FileManager.default.temporaryDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage
    }
}
