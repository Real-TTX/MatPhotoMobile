import Foundation
import Network
import Photos

/// Why a photo could not be read from the iPhone. Only `file` may lie with the photo itself; the others pass, and no photo is given up on for them.
enum BackupReadProblem: Equatable, Sendable {
    /// The original lies in iCloud and did not come: no network, none it may use, or iCloud has a problem.
    case cloud
    /// The iPhone has no room for the copy that is sent.
    case space
    /// iOS or the person ended the reading: the app was left, the access to the photos was taken away.
    case stopped
    case file

    /// `mayLoad`: the original could have been loaded from iCloud (`BackupReading.mayLoad`, online). Without it only a photo that lies on the iPhone can be
    /// read, whatever the error says.
    static func of(_ error: Error, mayLoad: Bool) -> BackupReadProblem {
        let causes = causes(of: error)
        if causes.contains(where: isSpace) {
            return .space
        }

        if causes.contains(where: isStop) {
            return .stopped
        }

        return !mayLoad || causes.contains(where: isCloud) ? .cloud : .file
    }

    /// The photo was read, but its copy could not be written: never the fault of the photo.
    static func ofCopy(_ error: Error) -> BackupReadProblem {
        causes(of: error).contains(where: isSpace) ? .space : .stopped
    }

    /// What the person reads; nil for what needs no words (it was stopped, and goes on by itself).
    var text: String? {
        switch self {
        case .cloud: String(localized: "Some originals could not be loaded from iCloud.")
        case .space: String(localized: "There is not enough free space on this iPhone.")
        case .stopped: nil
        case .file: String(localized: "The photo could not be read.")
        }
    }

    /// The error with everything below it: Photos wraps what iCloud and the file system said.
    private static func causes(of error: Error) -> [NSError] {
        var found: [NSError] = []
        var open = [error as NSError]
        while let next = open.popLast(), found.count < 16 {
            found.append(next)
            open += next.underlyingErrors.map { $0 as NSError }
        }

        return found
    }

    private static func isSpace(_ error: NSError) -> Bool {
        switch error.domain {
        case NSCocoaErrorDomain: error.code == NSFileWriteOutOfSpaceError
        case NSPOSIXErrorDomain: error.code == Int(ENOSPC) || error.code == Int(EDQUOT)
        case PHPhotosErrorDomain: error.code == PHPhotosError.Code.notEnoughSpace.rawValue
        default: false
        }
    }

    private static func isStop(_ error: NSError) -> Bool {
        if (error as Error) is CancellationError || (error.domain == NSCocoaErrorDomain && error.code == NSUserCancelledError) {
            return true
        }

        guard error.domain == PHPhotosErrorDomain, let code = PHPhotosError.Code(rawValue: error.code) else { return false }
        switch code {
        case .userCancelled, .operationInterrupted, .accessRestricted, .accessUserDenied, .libraryVolumeOffline, .relinquishingLibraryBundleToWriter,
             .switchingSystemPhotoLibrary:
            return true
        default:
            return false
        }
    }

    private static func isCloud(_ error: NSError) -> Bool {
        if error.domain == PHPhotosErrorDomain {
            return error.code == PHPhotosError.Code.networkAccessRequired.rawValue || error.code == PHPhotosError.Code.networkError.rawValue
        }

        // (Photos names no constant for the domain of iCloud Photos, nor does it need CloudKit here for the other one)
        return [NSURLErrorDomain, "CloudPhotoLibraryErrorDomain", "CKErrorDomain"].contains(error.domain)
    }
}

/// The rules of reading the originals.
enum BackupReading {
    /// "Only over Wi-Fi" means the way from iCloud as well: an original loaded over mobile data costs as much as one uploaded over it.
    static func mayLoad(wifiOnly: Bool, metered: Bool) -> Bool {
        !(wifiOnly && metered)
    }
}

extension NWPath {
    /// Mobile data or a hotspot: a target "only over Wi-Fi" waits.
    var isMetered: Bool { isExpensive || usesInterfaceType(.cellular) }
}

/// Photos that would not go for a reason that may pass: when each has its turn again. In the memory only, so a new start of the app tries them at once.
struct BackupRests {
    private struct Rest {
        var tries: Int
        var until: Date
        var reason: String?
        var passing: Bool
    }

    /// The wait after the first, the second and every further time.
    static let waits: [TimeInterval] = [5 * 60, 15 * 60, 60 * 60]
    /// With the network or the server away the first wait is as long as the pause of the target: mostly the photo goes then.
    static let passingWait: TimeInterval = 60

    private var rests: [String: Rest] = [:]

    /// `passing`: nobody took the file for now, which says nothing about it. It rests all the same: when it is the one file a proxy never takes, it would else
    /// be read and sent again without an end.
    mutating func rest(_ asset: String, reason: String?, passing: Bool = false, now: Date = Date()) {
        let tries = (rests[asset]?.tries ?? 0) + 1
        let waits = passing ? [Self.passingWait] + Self.waits : Self.waits
        rests[asset] = Rest(tries: tries, until: now.addingTimeInterval(waits[min(tries, waits.count) - 1]), reason: reason, passing: passing)
    }

    /// When a photo has its turn again, and why it waits; nil = now.
    func rest(of asset: String, now: Date = Date()) -> (until: Date, reason: String?)? {
        guard let rest = rests[asset], rest.until > now else { return nil }
        return (rest.until, rest.reason)
    }

    /// When the first of the photos that rest only because nobody took them has its turn again; nil: none does.
    func nextPassing(now: Date = Date()) -> Date? {
        rests.values.filter { $0.passing && $0.until > now }.map(\.until).min()
    }

    /// It went after all.
    mutating func clear(_ asset: String) {
        rests[asset] = nil
    }

    /// The network is back: what did not go for want of it has its turn.
    mutating func clearPassing() {
        rests = rests.filter { !$0.value.passing }
    }

    /// Every photo has its turn now.
    mutating func clear() {
        rests = [:]
    }
}

/// Failures that may lie with a photo – or with the iPhone or the NAS as a whole. They count against the photos only once another photo went through after
/// them, and three different photos one after the other pause the target. So a problem of a day costs a photo one of its tries at most.
struct BackupDoubts {
    static let limit = 3

    /// What failed since the last photo went through, with the reason.
    private var photos: [String: String] = [:]
    /// Of them the ones that failed one after the other just now.
    private var row: Set<String> = []

    /// A photo failed. `reason`: what counts against it once another one goes through (nil: this never does). `known`: it failed on its own account
    /// before, which says nothing about the others – some damaged photos would pause the target again and again. True = the limit is reached, the row
    /// starts anew.
    mutating func add(_ asset: String, reason: String?, known: Bool = false) -> Bool {
        if let reason {
            photos[asset] = reason
        }

        guard !known else { return false }
        row.insert(asset)
        guard row.count >= Self.limit else { return false }
        row = []
        return true
    }

    /// A photo went through: the others that failed before it failed on their own account. Answers those with their reasons.
    mutating func settle(after asset: String) -> [String: String] {
        photos[asset] = nil
        defer { clear() }
        return photos
    }

    mutating func clear() {
        photos = [:]
        row = []
    }
}
