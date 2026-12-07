import Foundation
import Darwin

/// This device as MatPhoto's device backup knows it: a stable id made once and kept in the keychain (it outlives a reinstall of the app, so MatPhoto
/// keeps the device and what it backed up), and a name the person may change ("iPhone", "iPad von Anna").
enum DeviceIdentity {
    private static let idKey = "device.id"
    private static let nameKey = "device.name"

    /// The header of MatPhoto's backup API that names the device.
    static let header = "X-Mat-Device"

    static var id: String {
        if let id = AppGroup.keychain.read(idKey), !id.isEmpty {
            return id
        }

        let id = UUID().uuidString.lowercased()
        AppGroup.keychain.write(id, account: idKey)
        return id
    }

    /// The name of the device in MatPhoto and in the folder of its backups (`Imports/Backup Matthias iPhone`).
    static var name: String {
        get {
            let name = AppGroup.defaults.string(forKey: nameKey)?.trimmingCharacters(in: .whitespaces) ?? ""
            return name.isEmpty ? defaultName : name
        }
        set {
            AppGroup.defaults.set(newValue.trimmingCharacters(in: .whitespaces), forKey: nameKey)
        }
    }

    /// A name as one folder of a NAS: no characters Windows or a NAS refuses (`/ \ : * ? " < > |`), no dots or spaces at the end, one space between words.
    static func folderName(_ text: String) -> String {
        let refused = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)
        let replaced = text.unicodeScalars.map { refused.contains($0) ? " " : String($0) }.joined()
        let words = replaced.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let trimmed = words.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return trimmed.isEmpty ? "Backup" : trimmed
    }

    /// "iPhone" or "iPad" (iOS gives apps no other name of the device); read from the model identifier ("iPad16,3"), which needs no main actor.
    static var defaultName: String {
        var machine = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] ?? ""
        if machine.isEmpty {
            var size = 0
            sysctlbyname("hw.machine", nil, &size, nil, 0)
            var bytes = [CChar](repeating: 0, count: max(size, 1))
            sysctlbyname("hw.machine", &bytes, &size, nil, 0)
            machine = String(cString: bytes)
        }
        return machine.hasPrefix("iPad") ? "iPad" : "iPhone"
    }
}
