import Foundation
import MatKit
import os

/// What the app and its extensions keep together: the app group (settings, the history of the backup, what the widgets show) and the keychain (tokens,
/// passwords).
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
/// the backup writes the photos there in album folders, which MatPhoto Desktop sorts into albums. The secrets (the token of the device sign-in,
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

    /// Whether this is an account of the MatPhoto at an address. The address may be typed with other capitals now: compared letter by letter, signing in again
    /// made a second connection, and the backup went on with the old one.
    func isMatPhoto(at address: URL, of account: String) -> Bool {
        guard kind == .matphoto, let serverURL else { return false }
        return MatServer.same(serverURL, address) && (accountName ?? "") == account
    }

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

    /// The key of a MatPhoto is gone while the connection is there: a backup of the iPhone that is not encrypted brings no keys. (Not while iOS lets nothing
    /// be read yet.)
    static func lostToken(_ connection: Connection) -> Bool {
        connection.kind == .matphoto && token(for: connection.id) == nil && AppGroup.keychain.kept(tokenKey(connection.id)) == .nothing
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
        switch AppGroup.keychain.kept("token") {
        case let .value(token):
            guard AppGroup.keychain.write(token, account: tokenKey(id)) else { return }
        case .nothing:
            break
        case .unreadable:
            // the iPhone was not unlocked since its start: everything stays as it is until then (the token would be gone)
            return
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
    private static let testSecrets = TestSecrets()

    /// Tests and screenshots start connected: `MATPHOTO_SERVER` + `MATPHOTO_TOKEN` (a MatPhoto), `MATPHOTO_NAS_HOST` + `_SHARE` + `_USER` + `_PASSWORD`
    /// (+ `_FOLDER`) a NAS. With `MATPHOTO_KEEP=1` (`build.sh run`) they are saved, so the app stays connected when started from the home screen.
    /// `MATPHOTO_CONNECTION_ID` adds the MatPhoto as a connection of its own beside the test MatPhoto (a real one, its token from a device sign-in the
    /// person allowed) and shows it. `MATPHOTO_SECOND=<address>` adds one more MatPhoto, which is not shown and need not exist.
    private static func withTestConnections(_ stored: [Connection]) -> [Connection] {
        let environment = ProcessInfo.processInfo.environment
        let keep = environment["MATPHOTO_KEEP"] == "1"
        var list = stored
        if let text = environment["MATPHOTO_SERVER"], !text.isEmpty, let server = MatServer.normalize(text), let token = environment["MATPHOTO_TOKEN"], !token.isEmpty {
            let id = environment["MATPHOTO_CONNECTION_ID"].flatMap { $0.isEmpty ? nil : $0 } ?? testMatPhotoID
            // (a name of its own for the pictures of the documentation: never the address of a server)
            let name = environment["MATPHOTO_NAME"].flatMap { $0.isEmpty ? nil : $0 } ?? suggestedName(for: server)
            let connection = Connection(id: id, kind: .matphoto, name: name, server: server.absoluteString,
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

        // (a second MatPhoto that need not exist: the pages with two servers)
        if let text = environment["MATPHOTO_SECOND"], !text.isEmpty, let server = MatServer.normalize(text) {
            let second = Connection(id: "test-second", kind: .matphoto, name: suggestedName(for: server), server: server.absoluteString, accountName: "anna@example.com")
            list.removeAll { $0.id == second.id }
            list.append(second)
            testSecrets[tokenKey(second.id)] = "none"
        }

        return list
    }
    #endif
}

#if DEBUG
/// The secrets the tests hand over. Every thread that asks for the connections writes them (the views and the backup at once): a bare dictionary ended the app.
final class TestSecrets: Sendable {
    private let secrets = OSAllocatedUnfairLock<[String: String]>(initialState: [:])

    subscript(account: String) -> String? {
        get { secrets.withLock { $0[account] } }
        set { secrets.withLock { $0[account] = newValue } }
    }
}
#endif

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
        let (host, port) = parts(of: text)
        return (host, port.flatMap(number) ?? 445)
    }

    /// Whether an address names a port there is, or none. SMBClient ends the app at any other number.
    static func portIsValid(_ text: String) -> Bool {
        guard let port = parts(of: text).port, !port.isEmpty else { return true }
        return number(port) != nil
    }

    /// The host of an address as typed, and what stands behind its colon (nil: no colon).
    private static func parts(of text: String) -> (host: String, port: String?) {
        // (a pasted address goes on with the share: smb://nas.local:4450/Photos)
        let trimmed = text.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: "smb://", with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            .prefix { $0 != "/" }
        // [v6]:port, name:port, name
        if trimmed.hasPrefix("["), let close = trimmed.firstIndex(of: "]") {
            let host = String(trimmed[trimmed.index(after: trimmed.startIndex)..<close])
            let rest = trimmed[trimmed.index(after: close)...]
            return (host, rest.hasPrefix(":") ? String(rest.dropFirst()) : nil)
        }

        // more than one colon without brackets is an IPv6 address, which has no place for a port
        guard let colon = trimmed.firstIndex(of: ":"), colon == trimmed.lastIndex(of: ":") else {
            return (String(trimmed), nil)
        }

        return (String(trimmed[..<colon]), String(trimmed[trimmed.index(after: colon)...]))
    }

    private static func number(_ port: String) -> Int? {
        Int(port).flatMap { (1...65_535).contains($0) ? $0 : nil }
    }
}
