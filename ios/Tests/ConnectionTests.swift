import XCTest
@testable import MatPhoto

/// The connections as the app keeps them (its app group and the keychain of the simulator): what a page does with one that is gone, what an older version
/// left, and the links of the widgets.
@MainActor
final class ConnectionTests: XCTestCase {
    private func nas(_ name: String) -> Connection {
        let connection = Connection(id: UUID().uuidString.lowercased(), kind: .nas, name: name, host: "nas.test", share: "Fotos", folder: "iPhone", user: "")
        addTeardownBlock { Connections.remove(connection.id) }
        return connection
    }

    private func kept(_ connection: Connection) -> Connection? {
        Connections.all().first { $0.id == connection.id }
    }

    /// The page of a connection keeps the name typed when it goes – also when it goes because the connection was removed on it: it came back then, without its
    /// token.
    func testAConnectionRemovedOnItsPageStaysAway() {
        let model = AppModel()
        let connection = nas("NAS")
        model.saved(connection)
        model.rename(connection.id, to: " Keller ")
        XCTAssertEqual(kept(connection)?.name, "Keller")
        XCTAssertEqual(model.nases.first { $0.id == connection.id }?.name, "Keller")
        model.rename(connection.id, to: "  ")
        XCTAssertEqual(kept(connection)?.name, "Keller", "no name is no change")

        model.remove(connection)
        model.rename(connection.id, to: "Dachboden")
        XCTAssertNil(kept(connection))
        XCTAssertFalse(model.connections.contains { $0.id == connection.id })
    }

    /// A page that still holds the connection as it was when it was opened changes nothing but the name.
    func testANewNameKeepsWhatElseWasChangedMeanwhile() {
        let model = AppModel()
        var connection = nas("NAS")
        model.saved(connection)
        connection.folder = "Fotos/iPhone"
        model.saved(connection)
        model.rename(connection.id, to: "Keller")
        XCTAssertEqual(kept(connection)?.folder, "Fotos/iPhone")
    }

    /// Signed in again, the address typed with other capitals: the connection stays the one it was, with the new token, and with it the targets of the backup.
    func testSigningInAgainMakesNoSecondConnection() throws {
        let current = Connections.currentID
        let model = AppModel()
        var made: [Connection] = []
        func connected(_ address: String, _ account: String, _ token: String) throws -> Connection {
            let connection = model.connected(server: try XCTUnwrap(URL(string: address)), token: token, accountName: account)
            made.append(connection)
            return connection
        }
        defer {
            for connection in made { model.remove(connection) }
            Connections.currentID = current
        }

        let first = try connected("https://Photo.Neu.test", "anna@example.com", "eins")
        let again = try connected("https://photo.neu.test/", "anna@example.com", "zwei")
        XCTAssertEqual(again.id, first.id)
        XCTAssertEqual(Connections.token(for: first.id), "zwei")
        XCTAssertEqual(kept(first)?.server, "https://Photo.Neu.test", "its address stays as it is")

        // another account there, another port, another MatPhoto
        for (address, account) in [("https://photo.neu.test", "ben@example.com"), ("https://photo.neu.test:8443", "anna@example.com"),
                                   ("https://photo.alt.test", "anna@example.com")] {
            XCTAssertNotEqual(try connected(address, account, "drei").id, first.id, address)
        }
        XCTAssertEqual(Connections.token(for: first.id), "zwei")
    }

    /// iOS starts the app for the backup, nobody sees it: nothing of the library is read or asked for (its `PhotoLibrary` does both as soon as there is one)
    /// until the app comes to the front.
    func testAStartInTheBackgroundReadsNoPhotos() throws {
        let current = Connections.currentID
        let connection = Connection(id: UUID().uuidString.lowercased(), kind: .matphoto, name: "Neu", server: "https://photo.neu.test", accountName: "anna")
        defer {
            Connections.remove(connection.id)
            Connections.currentID = current
        }
        Connections.setToken("eins", for: connection.id)
        Connections.put(connection)
        Connections.currentID = connection.id

        let model = AppModel()
        XCTAssertTrue(model.matphotos.contains { $0.id == connection.id }, "the backup goes there")
        XCTAssertNil(model.library)
        model.reload()
        XCTAssertNil(model.library)

        model.showPhotos()
        XCTAssertEqual(model.current?.id, connection.id)
        let library = try XCTUnwrap(model.library)
        model.showPhotos()
        XCTAssertTrue(model.library === library, "read once")
        library.stop(saving: false)
    }

    /// A backup of the iPhone brought the connection and not its key: no photos, no word of it, and nothing to connect it with again.
    func testAConnectionWithoutItsKeyIsSignedOut() throws {
        let connection = Connection(id: "verloren", kind: .matphoto, name: "Zuhause", server: "https://photo.weg.test", accountName: "anna")
        defer { AppGroup.keychain.delete("token.verloren") }
        XCTAssertTrue(Connections.lostToken(connection))
        XCTAssertEqual(ConnectionStop.of(connection, in: AppModel())?.help, .connect)
        Connections.setToken("x", for: connection.id)
        XCTAssertFalse(Connections.lostToken(connection))
        XCTAssertFalse(Connections.lostToken(Connection(id: "nas", kind: .nas, name: "NAS")), "a NAS may have no password")
    }

    /// Version 0.1 knew one MatPhoto: it becomes the first connection, with its token.
    func testTheMatPhotoOfTheFirstVersionIsAConnectionNow() throws {
        let defaults = AppGroup.defaults
        let before = defaults.data(forKey: "connections")
        let current = Connections.currentID
        addTeardownBlock {
            for connection in Connections.all() where connection.server == "https://alt.test" {
                Connections.remove(connection.id)
            }
            AppGroup.defaults.set(before, forKey: "connections")
            Connections.currentID = current
            AppGroup.keychain.delete("token")
        }

        defaults.removeObject(forKey: "connections")
        defaults.set("https://alt.test", forKey: "account.server")
        defaults.set("anna@example.com", forKey: "account.name")
        XCTAssertTrue(AppGroup.keychain.write("geheim", account: "token"))
        let connection = try XCTUnwrap(Connections.all().first { $0.server == "https://alt.test" })
        XCTAssertEqual(connection.accountName, "anna@example.com")
        XCTAssertEqual(Connections.account(connection)?.token, "geheim")
        XCTAssertEqual(Connections.currentID, connection.id)
        XCTAssertEqual(AppGroup.keychain.kept("token"), .nothing)
        XCTAssertNil(defaults.string(forKey: "account.server"))
        XCTAssertEqual(Connections.all().filter { $0.server == "https://alt.test" }.count, 1, "once")
    }

    /// A widget tapped while the import rules have changes nobody saved yet: following it would close them.
    func testALinkWaitsForChangesNobodySavedYet() {
        let model = AppModel()
        let rules = UUID()
        let rule = UUID()
        model.keep(rules, true)
        // the page of one of the rules opens over them, and closes again
        model.keep(rule, true)
        model.keep(rules, false)
        model.open(WidgetLink.backup.url)
        XCTAssertEqual(model.link, .backup)
        XCTAssertNil(model.nextLink)
        model.keep(rules, true)
        model.keep(rule, false)
        XCTAssertNil(model.nextLink)
        XCTAssertTrue(model.hasUnsavedChanges)
        model.keep(rules, false)
        XCTAssertEqual(model.nextLink, .backup)
        XCTAssertFalse(model.hasUnsavedChanges)
    }

    /// The sidebar of the iPad replaced the import rules at once, with all that was changed in them.
    func testTheSidebarAsksBeforeItDiscardsChanges() throws {
        let leaving = PageLeaving()
        var opened: [String] = []
        leaving.go(to: "photos", asks: false) { opened.append("photos") }
        XCTAssertEqual(opened, ["photos"])
        XCTAssertNil(leaving.next)

        leaving.go(to: "albums", asks: true) { opened.append("albums") }
        XCTAssertEqual(leaving.row, "albums")
        XCTAssertEqual(opened, ["photos"])
        leaving.stay()
        XCTAssertNil(leaving.next)
        XCTAssertNil(leaving.row, "the row of the page is the one chosen again")

        leaving.go(to: nil, asks: true) { opened.append("server") }
        let next = try XCTUnwrap(leaving.next)
        // (iOS may close the alert before it tells its button)
        leaving.stay()
        leaving.discard(next)
        XCTAssertEqual(opened, ["photos", "server"])
        XCTAssertNil(leaving.next)
    }

    /// Connected again while the browser is signed in with another account: a second connection was made without a word, and the first stayed signed out.
    func testConnectingAgainWithAnotherAccountIsSaid() throws {
        let server = try XCTUnwrap(URL(string: "https://photo.neu.test"))
        let connection = Connection(id: "a", kind: .matphoto, name: "Neu", server: "https://Photo.Neu.test/", accountName: "anna")
        XCTAssertNil(SignInProblem.other(server, account: "anna", than: connection))
        let account = try XCTUnwrap(SignInProblem.other(server, account: "ben", than: connection))
        XCTAssertTrue(account.contains("ben") && account.contains("anna"), account)
        let elsewhere = try XCTUnwrap(SignInProblem.other(try XCTUnwrap(URL(string: "https://photo.alt.test")), account: "anna", than: connection))
        XCTAssertTrue(elsewhere.lowercased().contains("photo.neu.test"), elsewhere)
        XCTAssertNil(SignInProblem.other(server, account: "ben", than: Connection(id: "b", kind: .matphoto, name: "Alt", server: "https://photo.neu.test")), "nobody knows whose it was")
    }

    /// The same address may be a MatPhoto set up anew: no face of before beside the people of now.
    func testConnectingAgainForgetsTheFaces() async throws {
        let current = Connections.currentID
        let model = AppModel()
        let server = try XCTUnwrap(URL(string: "https://photo.neu.test"))
        let connection = model.connected(server: server, token: "eins", accountName: "anna")
        defer {
            model.remove(connection)
            Connections.currentID = current
        }
        // (the start of the model removes the pictures of connections it does not know: not of this one, once it is through)
        try await Task.sleep(for: .milliseconds(500))
        let face = ImagePipeline.shared.file(of: connection.id + "/face/1")
        let photo = ImagePipeline.shared.file(of: connection.id + "/1/1/thumb/v")
        try FileManager.default.createDirectory(at: face.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: face)
        try Data("x".utf8).write(to: photo)
        model.connected(server: server, token: "zwei", accountName: "anna", shows: false)
        await eventually("it is gone") { !FileManager.default.fileExists(atPath: face.path) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: photo.path), "the key of a photo says which picture it is")
    }

    /// A server connected while a target is chosen: the photos shown stay those of before, or the pages were made anew and the choice was gone.
    func testAServerConnectedForTheBackupIsNotShown() throws {
        let current = Connections.currentID
        let model = AppModel()
        var made: [Connection] = []
        func connected(_ address: String, shows: Bool) throws -> Connection {
            let connection = model.connected(server: try XCTUnwrap(URL(string: address)), token: "x", accountName: "anna", shows: shows)
            made.append(connection)
            return connection
        }
        defer {
            for connection in made { model.remove(connection) }
            Connections.currentID = current
        }

        let first = try connected("https://photo.eins.test", shows: true)
        let library = try XCTUnwrap(model.library)
        let second = try connected("https://photo.zwei.test", shows: false)
        XCTAssertTrue(model.matphotos.contains { $0.id == second.id })
        XCTAssertEqual(model.current?.id, first.id)
        XCTAssertTrue(model.library === library, "nothing is read anew")

        // connected again: the one shown has another key now, the other one is still not shown
        _ = try connected("https://photo.zwei.test", shows: false)
        XCTAssertTrue(model.library === library)
        _ = try connected("https://photo.eins.test", shows: false)
        XCTAssertEqual(model.current?.id, first.id)
        XCTAssertFalse(model.library === library)
        XCTAssertNotNil(model.library)
    }

    /// There was only a NAS: the first server connected as a target shows its photos once the choice is closed.
    func testTheFirstServerIsShownAfterAll() throws {
        let current = Connections.currentID
        Connections.currentID = nil
        let model = AppModel()
        model.showPhotos()
        try XCTSkipIf(model.library != nil, "the simulator has a server connected")
        let connection = model.connected(server: try XCTUnwrap(URL(string: "https://photo.eins.test")), token: "x", accountName: "anna", shows: false)
        defer {
            model.remove(connection)
            Connections.currentID = current
        }
        XCTAssertNil(model.library)
        model.showOneAtLeast()
        XCTAssertEqual(model.current?.id, connection.id)
        XCTAssertNotNil(model.library)
    }
}
