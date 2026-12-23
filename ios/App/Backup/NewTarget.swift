import Foundation
import MatKit

/// A target made with one tap, or chosen by the person: this iPhone in a library of a MatPhoto, sorted into albums by itself.
@MainActor
enum NewTarget {
    enum Outcome: Equatable {
        /// `note`: what did not work all the same.
        case made(note: String?)
        case refused(String)
        case cancelled
    }

    /// The library the one button backs up into: the one the person has chosen to see, else the one with the most photos they may add to.
    nonisolated static func library(of libraries: [Library], shown: String?, photos: (String) -> Int) -> Library? {
        let writable = libraries.filter(\.canWrite)
        return writable.first { $0.id == shown } ?? writable.max { photos($0.id) < photos($1.id) }
    }

    /// Keeps the target once MatPhoto takes this iPhone (`BackupSetup.keep`), then has it sort by itself or not. That it may not sort is no reason to go without
    /// a backup.
    static func make(_ target: BackupTarget, sorts: Bool, api: PhotoAPI, save: @MainActor (BackupTarget) -> Void) async -> Outcome {
        switch await BackupSetup.keep(target, knew: false, api: api, save: save) {
        case .refused(let reason): return .refused(reason)
        case .cancelled: return .cancelled
        case .kept:
            let failure = await BackupSetup.setAutoSort(sorts, api: api)
            guard let failure else { return .made(note: nil) }
            // (a new MatPhoto sorts a new device by itself: who does not want that has to know)
            return .made(note: sorts ? String(localized: "The backup is set up. Sorting automatically did not work: \(failure)")
                         : String(localized: "The backup is set up. Automatic sorting could not be switched off: \(failure)"))
        }
    }
}
