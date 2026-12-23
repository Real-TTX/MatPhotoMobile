import Foundation

/// How much is read and handed to the upload of iOS while the app is open. The app decides it by what is left and by the room on the iPhone (until December
/// 2026 the person did, with a switch "Turbo"): with tens of thousands of photos the night should find enough to send, and an iPhone almost full keeps its room.
enum BackupAhead {
    /// What a day's photos need.
    static let files = 300
    static let bytes: Int64 = 4_000_000_000
    /// A first backup, or the one after a long journey.
    static let manyFiles = 1000
    static let manyBytes: Int64 = 16_000_000_000
    /// Below this much free space nothing is prepared ahead.
    static let keepFree: Int64 = 5_000_000_000

    struct Budget: Equatable {
        let files: Int
        let bytes: Int64
    }

    /// `left`: the photos the target still misses. `free`: what is free on the iPhone, with what lies there for the uploads already taken off it.
    static func budget(left: Int, free: Int64) -> Budget {
        let above = max(0, free - keepFree)
        let little = min(bytes, above)
        guard left > files else { return Budget(files: files, bytes: little) }
        return Budget(files: manyFiles, bytes: min(manyBytes, max(little, above / 4)))
    }

    static func free() -> Int64 {
        (try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage ?? 0
    }

    /// Larger than this a file does not go in the half minute after the app was left: the app would send it itself, iOS suspends it halfway, and the upload
    /// of iOS starts with it from zero.
    static let large: Int64 = 32_000_000

    /// Whether a file read with time in the background goes to the upload of iOS at once, not through the app itself. `isLeaving`: that half minute is all
    /// there is. `lying`: what lies there for the uploads already – no more than the budget comes to it, or a row of videos would fill the iPhone.
    static func goesToSystem(size: Int64, isLeaving: Bool, lying: Int64, budget: Budget) -> Bool {
        isLeaving && size > large && lying < budget.bytes
    }
}
