import Foundation
import MatKit

/// What the app and its share extension keep together: the app group (settings, the outbox) and the keychain group (the token).
enum AppGroup {
    static let identifier = "group.info.schmoldt.matphoto"
    static let keychainService = "info.schmoldt.matphoto"

    static var defaults: UserDefaults { UserDefaults(suiteName: identifier) ?? .standard }

    /// The folder of the group; the app's own Application Support where the group is not granted (a build signed to run locally).
    static var container: URL {
        if let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier) {
            return url
        }

        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        return support
    }

    static var keychain: KeychainStore { KeychainStore(service: keychainService, accessGroup: identifier) }
}

/// The connection of this device to a MatPhoto: its address, the token of the device sign-in and the account that allowed it.
struct Account: Equatable, Sendable {
    let server: URL
    let token: String
    let accountName: String

    static let client = "matphoto-ios"

    private static let serverKey = "account.server"
    private static let nameKey = "account.name"
    private static let tokenKey = "token"

    var api: PhotoAPI { PhotoAPI(client: MatClient(baseURL: Self.apiBase(server), token: token)) }

    /// `https://photo.example.com` → `https://photo.example.com/api/apps/v1`
    static func apiBase(_ server: URL) -> URL {
        server.appendingPathComponent("api").appendingPathComponent("apps").appendingPathComponent("v1")
    }

    static func load() -> Account? {
        #if DEBUG
        // tests and screenshots start signed in: MATPHOTO_SERVER + MATPHOTO_TOKEN
        let environment = ProcessInfo.processInfo.environment
        if let text = environment["MATPHOTO_SERVER"], let server = MatServer.normalize(text), let token = environment["MATPHOTO_TOKEN"], !token.isEmpty {
            let account = Account(server: server, token: token, accountName: environment["MATPHOTO_ACCOUNT"] ?? "admin@example.com")
            // `build.sh run`: kept, so the app stays connected when started again from the home screen and the share extension sees it
            if environment["MATPHOTO_KEEP"] == "1" {
                account.save()
            }
            return account
        }
        #endif

        let defaults = AppGroup.defaults
        guard let text = defaults.string(forKey: serverKey), let server = URL(string: text), let token = AppGroup.keychain.read(tokenKey) else {
            return nil
        }

        return Account(server: server, token: token, accountName: defaults.string(forKey: nameKey) ?? "")
    }

    func save() {
        AppGroup.keychain.write(token, account: Self.tokenKey)
        AppGroup.defaults.set(server.absoluteString, forKey: Self.serverKey)
        AppGroup.defaults.set(accountName, forKey: Self.nameKey)
    }

    static func clear() {
        AppGroup.keychain.delete(tokenKey)
        AppGroup.defaults.removeObject(forKey: serverKey)
        AppGroup.defaults.removeObject(forKey: nameKey)
    }
}
