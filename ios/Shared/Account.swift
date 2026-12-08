import Foundation
import MatKit

/// What the app and its share extension keep together: the app group (settings, the outbox) and the keychain group (tokens, passwords).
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

/// A place the app works with: a **MatPhoto** (its photos, albums and lists, and a target of the backup) or a folder on a **NAS** over SMB – "Light", no server:
/// the backup writes the photos there in album folders, which MatPhoto or ThixPhoto can open as a library later. The secrets (the token of the device sign-in,
/// the password of the NAS) are in the keychain, never in this record.
struct Connection: Codable, Identifiable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable {
        case matphoto
        case nas
    }

    let id: String
    var kind: Kind
    /// What the person calls it ("MatPhoto zu Hause", "NAS im Keller").
    var name: String

    // MatPhoto
    var server: String?
    var accountName: String?

    // NAS
    /// The name or address of the NAS, optionally with a port (`nas.local`, `192.168.1.5:4450`).
    var host: String?
    var share: String?
    /// The folder in the share the photos go to (`Fotos/iPhone`; empty = the top of the share).
    var folder: String?
    var user: String?

    var serverURL: URL? { server.flatMap(URL.init(string:)) }

    /// What the lists say below the name: the address of the MatPhoto, `smb://nas/Share/Folder` of a NAS.
    var detail: String {
        switch kind {
        case .matphoto:
            return serverURL.map(MatServer.display) ?? ""
        case .nas:
            let path = [share ?? "", folder ?? ""].filter { !$0.isEmpty }.joined(separator: "/")
            return "smb://\(host ?? "")/\(path)"
        }
    }
}

/// The connections of the app, kept in the app group (the share extension reads them too).
enum Connections {
    private static let key = "connections"
    private static let currentKey = "connections.current"

    /// Every connection; the single MatPhoto of version 0.1 becomes the first one.
    static func all() -> [Connection] {
        #if DEBUG
        // tests of the first start: as if nothing were connected (what is kept stays)
        if ProcessInfo.processInfo.environment["MATPHOTO_RESET"] == "1" {
            return []
        }
        #endif

        var list = stored()
        #if DEBUG
        list = withTestConnections(list)
        #endif
        return list
    }

    private static func stored() -> [Connection] {
        migrate()
        guard let data = AppGroup.defaults.data(forKey: key), let list = try? JSONDecoder().decode([Connection].self, from: data) else {
            return []
        }

        return list
    }

    static func save(_ list: [Connection]) {
        if let data = try? JSONEncoder().encode(list) {
            AppGroup.defaults.set(data, forKey: key)
        }
    }

    /// Adds a connection or replaces the one with its id.
    static func put(_ connection: Connection) {
        var list = stored()
        if let index = list.firstIndex(where: { $0.id == connection.id }) {
            list[index] = connection
        } else {
            list.append(connection)
        }

        save(list)
    }

    /// Removes a connection and its secrets.
    static func remove(_ id: String) {
        save(stored().filter { $0.id != id })
        AppGroup.keychain.delete(tokenKey(id))
        AppGroup.keychain.delete(passwordKey(id))
        if currentID == id {
            currentID = nil
        }
    }

    /// The MatPhoto the photos, albums and lists show.
    static var currentID: String? {
        get { AppGroup.defaults.string(forKey: currentKey) }
        set { AppGroup.defaults.set(newValue, forKey: currentKey) }
    }

    // MARK: - secrets

    private static func tokenKey(_ id: String) -> String { "token.\(id)" }
    private static func passwordKey(_ id: String) -> String { "password.\(id)" }

    static func setToken(_ token: String, for id: String) {
        AppGroup.keychain.write(token, account: tokenKey(id))
    }

    static func token(for id: String) -> String? {
        #if DEBUG
        if let test = testSecrets[tokenKey(id)] { return test }
        #endif
        return AppGroup.keychain.read(tokenKey(id))
    }

    static func setPassword(_ password: String, for id: String) {
        AppGroup.keychain.write(password, account: passwordKey(id))
    }

    static func password(for id: String) -> String? {
        #if DEBUG
        if let test = testSecrets[passwordKey(id)] { return test }
        #endif
        return AppGroup.keychain.read(passwordKey(id))
    }

    /// The MatPhoto of a connection with its token (nil: not a MatPhoto, or the token is gone).
    static func account(_ connection: Connection) -> Account? {
        guard connection.kind == .matphoto, let server = connection.serverURL, let token = token(for: connection.id) else {
            return nil
        }

        return Account(connectionID: connection.id, server: server, token: token, accountName: connection.accountName ?? "")
    }

    static func nas(_ connection: Connection) -> NASAccount? {
        guard connection.kind == .nas, let host = connection.host, !host.isEmpty, let share = connection.share, !share.isEmpty else {
            return nil
        }

        return NASAccount(connectionID: connection.id, host: host, share: share, folder: connection.folder ?? "", user: connection.user ?? "",
                          password: password(for: connection.id) ?? "")
    }

    /// A name for a new MatPhoto: its host (`photo.example.com`).
    static func suggestedName(for server: URL) -> String {
        server.host() ?? MatServer.display(server)
    }

    // MARK: - version 0.1: one MatPhoto

    private static func migrate() {
        let defaults = AppGroup.defaults
        guard defaults.data(forKey: key) == nil, let text = defaults.string(forKey: "account.server"), let server = URL(string: text) else {
            return
        }

        let id = UUID().uuidString.lowercased()
        let connection = Connection(id: id, kind: .matphoto, name: suggestedName(for: server), server: text, accountName: defaults.string(forKey: "account.name"))
        if let token = AppGroup.keychain.read("token") {
            setToken(token, for: id)
        }

        save([connection])
        currentID = id
        defaults.removeObject(forKey: "account.server")
        defaults.removeObject(forKey: "account.name")
        AppGroup.keychain.delete("token")
    }

    // MARK: - tests

    #if DEBUG
    static let testMatPhotoID = "test-matphoto"
    static let testNASID = "test-nas"

    /// Secrets the tests hand over in the environment (never written into the keychain unless `MATPHOTO_KEEP=1`).
    private nonisolated(unsafe) static var testSecrets: [String: String] = [:]

    /// Tests and screenshots start connected: `MATPHOTO_SERVER` + `MATPHOTO_TOKEN` (a MatPhoto), `MATPHOTO_NAS_HOST` + `_SHARE` + `_USER` + `_PASSWORD`
    /// (+ `_FOLDER`) a NAS. With `MATPHOTO_KEEP=1` (`build.sh run`) they are saved, so the app stays connected when started from the home screen.
    /// `MATPHOTO_CONNECTION_ID` adds the MatPhoto as a connection of its own beside the test MatPhoto (a real one, its token from a device sign-in the
    /// person allowed) and shows it.
    private static func withTestConnections(_ stored: [Connection]) -> [Connection] {
        let environment = ProcessInfo.processInfo.environment
        let keep = environment["MATPHOTO_KEEP"] == "1"
        var list = stored
        if let text = environment["MATPHOTO_SERVER"], !text.isEmpty, let server = MatServer.normalize(text), let token = environment["MATPHOTO_TOKEN"], !token.isEmpty {
            let id = environment["MATPHOTO_CONNECTION_ID"].flatMap { $0.isEmpty ? nil : $0 } ?? testMatPhotoID
            let connection = Connection(id: id, kind: .matphoto, name: suggestedName(for: server), server: server.absoluteString,
                                        accountName: environment["MATPHOTO_ACCOUNT"] ?? "admin@example.com")
            list.removeAll { $0.id == id }
            list.insert(connection, at: 0)
            testSecrets[tokenKey(id)] = token
            if keep {
                setToken(token, for: id)
                save(list)
                if currentID == nil || id != testMatPhotoID { currentID = id }
            }
        }

        if let host = environment["MATPHOTO_NAS_HOST"], !host.isEmpty, let share = environment["MATPHOTO_NAS_SHARE"], !share.isEmpty {
            let connection = Connection(id: testNASID, kind: .nas, name: environment["MATPHOTO_NAS_NAME"] ?? "NAS", host: host, share: share,
                                        folder: environment["MATPHOTO_NAS_FOLDER"] ?? "iPhone", user: environment["MATPHOTO_NAS_USER"] ?? "")
            list.removeAll { $0.id == testNASID }
            list.append(connection)
            testSecrets[passwordKey(testNASID)] = environment["MATPHOTO_NAS_PASSWORD"] ?? ""
            if keep {
                setPassword(environment["MATPHOTO_NAS_PASSWORD"] ?? "", for: testNASID)
                save(list)
            }
        }

        return list
    }
    #endif
}

/// The connection of this device to a MatPhoto: its address, the token of the device sign-in and the account that allowed it.
struct Account: Equatable, Sendable {
    let connectionID: String
    let server: URL
    let token: String
    let accountName: String

    static let client = "matphoto-ios"

    var api: PhotoAPI { PhotoAPI(client: MatClient(baseURL: Self.apiBase(server), token: token)) }

    /// `https://photo.example.com` → `https://photo.example.com/api/apps/v1`
    static func apiBase(_ server: URL) -> URL {
        server.appendingPathComponent("api").appendingPathComponent("apps").appendingPathComponent("v1")
    }
}

/// A folder on a NAS over SMB, with what it takes to sign in.
struct NASAccount: Equatable, Sendable {
    let connectionID: String
    let host: String
    let share: String
    let folder: String
    let user: String
    let password: String

    /// The host without a port, and the port (445 unless one is given: `nas:4450`).
    var address: (host: String, port: Int) {
        Self.split(host)
    }

    static func split(_ text: String) -> (host: String, port: Int) {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: "smb://", with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        // [v6]:port, name:port, name
        if trimmed.hasPrefix("["), let close = trimmed.firstIndex(of: "]") {
            let host = String(trimmed[trimmed.index(after: trimmed.startIndex)..<close])
            let rest = trimmed[trimmed.index(after: close)...]
            return (host, rest.hasPrefix(":") ? Int(rest.dropFirst()) ?? 445 : 445)
        }

        let parts = trimmed.split(separator: ":")
        if parts.count == 2, let port = Int(parts[1]) {
            return (String(parts[0]), port)
        }

        return (trimmed, 445)
    }
}
