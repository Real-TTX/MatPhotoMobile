import Foundation
import MatKit

/// What the person sets for this iPhone in a MatPhoto. MatPhoto is asked before the app keeps it.
@MainActor
enum BackupSetup {
    enum Outcome: Equatable {
        case kept
        /// MatPhoto does not take it, with the reason: nothing changed.
        case refused(String)
        /// The person did not wait for the answer.
        case cancelled
    }

    /// Registers this iPhone with the library of a target and keeps the target when MatPhoto agrees. A library may have no import folder, or be closed to this
    /// account: a target kept all the same would stop before its first photo. Out of reach MatPhoto says neither, and the target is kept – the backup asks
    /// again by itself. `knew`: MatPhoto has this iPhone as a device already (`BackupRefusal`).
    static func keep(_ target: BackupTarget, knew: Bool, api: PhotoAPI, save: @MainActor (BackupTarget) -> Void) async -> Outcome {
        do {
            _ = try await api.registerDevice(target.deviceBody(albumNames: target.albumNames()))
        } catch {
            if case .stop(let reason) = BackupRefusal.of(error, knew: knew) {
                return .refused(reason)
            }
        }

        guard !Task.isCancelled else { return .cancelled }
        save(target)
        return .kept
    }

    /// Whether MatPhoto sorts the new photos of this iPhone by itself. Nil: it does as asked now, else what to say.
    static func setAutoSort(_ on: Bool, api: PhotoAPI) async -> String? {
        do {
            _ = try await api.setAutoSort(on)
            return nil
        } catch {
            return ErrorText.of(error)
        }
    }
}
