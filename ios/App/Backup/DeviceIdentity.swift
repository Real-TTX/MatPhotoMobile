import Foundation
import MatKit
import Darwin

/// This device as MatPhoto's device backup knows it: a stable id made once and kept in the keychain (it outlives a reinstall of the app, so MatPhoto
/// keeps the device and what it backed up), and a name the person may change ("iPhone", "iPad von Anna"), kept there too: under another name a reinstalled
/// app would put everything into a second folder on the NAS.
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

    /// The longest name MatPhoto takes, in the units its server counts (UTF-16).
    static let maxName = 120

    /// The name of the device in MatPhoto and in the folder of its backups (`Imports/Backup Matthias iPhone`).
    static var name: String {
        get { clean(AppGroup.defaults.string(forKey: nameKey) ?? "") }
        set {
            AppGroup.defaults.set(newValue.trimmingCharacters(in: .whitespaces), forKey: nameKey)
            settleName()
        }
    }

    /// The name into the keychain when it is not there yet, or back out of it after the app was installed anew. Whenever the app is opened: while the iPhone was
    /// not unlocked since its start nothing is read, and nothing changed.
    static func settleName(defaults: UserDefaults = AppGroup.defaults, keychain: KeychainStore = AppGroup.keychain) {
        let kept = keychain.kept(nameKey)
        guard kept != .unreadable else { return }
        if let name = defaults.string(forKey: nameKey) {
            if kept != .value(name) {
                keychain.write(name, account: nameKey)
            }
        } else if case .value(let name) = kept {
            defaults.set(name, forKey: nameKey)
        }
    }

    /// A name as MatPhoto takes it – with one it refuses nothing would be backed up there: no control characters, not too long (a character is never cut in
    /// two), and with nothing left the name of the model.
    static func clean(_ text: String) -> String {
        let line = String(String.UnicodeScalarView(text.unicodeScalars.map { $0.properties.generalCategory == .control ? " " : $0 }))
        var name = ""
        for character in line.trimmingCharacters(in: .whitespacesAndNewlines) {
            guard name.utf16.count + character.utf16.count <= maxName else { break }
            name.append(character)
        }

        name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? defaultName : name
    }

    /// A name as one folder of a NAS (`NASName.folder`).
    static func folderName(_ text: String) -> String {
        let name = NASName.folder(text)
        return name.isEmpty ? "Backup" : name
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

    /// The symbol of this device.
    static var symbol: String { defaultName == "iPad" ? "ipad" : "iphone" }
}
