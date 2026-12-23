import Foundation
import Network
import SMBClient

/// Errors of a NAS in words for people (the SMB library answers codes).
struct NASError: LocalizedError, Sendable {
    enum Kind: Sendable, Equatable {
        /// The name or the password is wrong, or the account may not use the share.
        case signIn
        /// The NAS cannot be reached (another network, switched off, the port closed), or it does not answer any more.
        case unreachable
        /// The NAS forgot the session (it restarted, the session expired) or the connection broke off: a new one may do.
        case sessionLost
        /// The share or the folder is not there.
        case notFound
        /// The account may not write there.
        case readOnly
        /// The NAS is full, or the space the account may use is.
        case full
        case other

        /// Room is made on the NAS, not in the app: whenever it is opened, and with every background task, it is tried once more. A password is not – some
        /// tries with a wrong one lock an account.
        var isTriedAgainWhenOpened: Bool { self == .full }
    }

    let kind: Kind
    /// What to say instead of the sentence of the kind.
    var message: String?

    var errorDescription: String? {
        if let message {
            return message
        }

        switch kind {
        case .signIn: return String(localized: "The NAS does not accept the name or the password.")
        case .unreachable: return String(localized: "The NAS cannot be reached. Is the iPhone in the same network?")
        case .sessionLost: return String(localized: "The connection to the NAS broke off.")
        case .notFound: return String(localized: "The share or the folder is not on the NAS.")
        case .readOnly: return String(localized: "This account may not write into the folder on the NAS.")
        case .full: return String(localized: "The NAS is full.")
        case .other: return String(localized: "The NAS reported an error. Please try again later.")
        }
    }

    /// Whether the backup should stop until the person changes something (sign-in, rights), rather than try again later.
    var stops: Bool { kind == .signIn || kind == .notFound || kind == .readOnly || kind == .full }

    /// What it stops with.
    var stop: BackupStop {
        // (room is made on the NAS; everything else the setup of the NAS has, and it looks whether it works now)
        BackupStop(reason: localizedDescription, help: kind == .full ? .tryAgain : .changeNAS, passes: kind.isTriedAgainWhenOpened)
    }

    /// What a file that failed means for the backup.
    enum Reaction: Equatable {
        /// The person has to change something.
        case stop
        /// The same file once more, over a new connection and with a new look at the folders.
        case again
        /// Not now: everything waits a little.
        case pause
        /// Maybe only this file: it rests, the next one goes.
        case next
    }

    /// `repeated`: the same file failed a moment ago and went again (`.again`).
    func reaction(repeated: Bool) -> Reaction {
        switch kind {
        case .signIn, .readOnly, .full: .stop
        case .notFound: repeated ? .stop : .again
        case .sessionLost: repeated ? .pause : .again
        case .unreachable: .pause
        case .other: .next
        }
    }

    /// iOS does not let the app into the local network.
    private static var localNetworkDenied: NASError {
        NASError(kind: .unreachable,
                 message: String(localized: "MatPhoto may not use the local network. Allow it in Settings › Privacy & Security › Local Network."))
    }

    /// Reads what the SMB library or the network threw. The NT status and the type say it; the English sentences of the library name only some of them.
    /// `localNetworkDenied`: the way to the NAS is closed by iOS (`LocalNetwork`). Of itself an error says so only for a name looked up over Bonjour.
    static func from(_ error: Error, localNetworkDenied: Bool = false) -> NASError {
        let problem = read(error)
        return localNetworkDenied && problem.kind == .unreachable ? Self.localNetworkDenied : problem
    }

    private static func read(_ error: Error) -> NASError {
        switch error {
        case let error as NASError:
            return error
        case let error as ErrorResponse:
            return NASError(kind: kind(status: error.header.status))
        case is TimeLimit.Passed, is URLError:
            return NASError(kind: .unreachable)
        case let error as ConnectionError:
            if case .disconnected = error { return NASError(kind: .sessionLost) }
            return NASError(kind: .unreachable)
        case let error as NWError:
            switch error {
            case .posix(let code) where [.ECONNRESET, .ECONNABORTED, .ENOTCONN, .EPIPE].contains(code):
                return NASError(kind: .sessionLost)
            case .dns(-65570): // kDNSServiceErr_PolicyDenied
                return localNetworkDenied
            default:
                return NASError(kind: .unreachable)
            }
        default:
            return NASError(kind: .other)
        }
    }

    /// The NT status codes a server of files answers with ([MS-ERREF] 2.3.1); `0x0005…`/`0x005B…` are the old SMB ones for a share and an account unknown.
    static func kind(status: UInt32) -> Kind {
        switch status {
        case 0xC000_007F, 0xC000_0044: // DISK_FULL, QUOTA_EXCEEDED
            .full
        case 0xC000_0022, 0xC000_00A2, 0xC000_00CA: // ACCESS_DENIED, MEDIA_WRITE_PROTECTED, NETWORK_ACCESS_DENIED
            .readOnly
        case 0xC000_006D, 0xC000_006A, 0xC000_0064, 0xC000_006E, // LOGON_FAILURE, WRONG_PASSWORD, NO_SUCH_USER, ACCOUNT_RESTRICTION
             0xC000_006F, 0xC000_0070, 0xC000_0071, 0xC000_0072, // INVALID_LOGON_HOURS, INVALID_WORKSTATION, PASSWORD_EXPIRED, ACCOUNT_DISABLED
             0xC000_015B, 0xC000_0193, 0xC000_0224, 0xC000_0234: // LOGON_TYPE_NOT_GRANTED, ACCOUNT_EXPIRED, PASSWORD_MUST_CHANGE, ACCOUNT_LOCKED_OUT
            .signIn
        case 0xC000_00CC, 0xC000_0034, 0xC000_003A: // BAD_NETWORK_NAME, OBJECT_NAME_NOT_FOUND, OBJECT_PATH_NOT_FOUND
            .notFound
        case 0xC000_0203, 0xC000_035C, 0xC000_0128, // USER_SESSION_DELETED, NETWORK_SESSION_EXPIRED, FILE_CLOSED
             0xC000_00C9, 0xC000_020C, 0xC000_020D, 0xC000_00B5, // NETWORK_NAME_DELETED, CONNECTION_DISCONNECTED, CONNECTION_RESET, IO_TIMEOUT
             0x0005_0002, 0x005B_0002: // SMB_BAD_TID, SMB_BAD_UID
            .sessionLost
        case 0xC000_0236, 0xC000_00BE, 0xC000_005E: // CONNECTION_REFUSED, BAD_NETWORK_PATH, NO_LOGON_SERVERS
            .unreachable
        default:
            .other
        }
    }
}

/// One connection to a share of a NAS: signs in once, makes the folders it needs (and remembers them), puts files there. Not thread safe: one task uses it.
final class NASSession {
    let account: NASAccount
    private var client: SMBClient
    private var connected = false
    private var folders: Set<String> = []
    /// The halves of files in the folders used over this connection (`leftovers`); nil: the NAS did not say.
    private var halves: [String: Set<String>?] = [:]

    /// How long a question may go unanswered (the disks of a NAS that slept take some seconds), and how long a file may stand still: SMBClient writes pieces
    /// of up to 8 MB, over a slow line one takes a while.
    private static let answer = 30
    private static let standstill = 240

    init(account: NASAccount) {
        self.account = account
        client = Self.makeClient(account)
    }

    private static func makeClient(_ account: NASAccount) -> SMBClient {
        let address = account.address
        return SMBClient(host: address.host, port: address.port)
    }

    /// One step with the NAS: what it throws as a `NASError`, and never waiting for ever – a connection that says nothing for `seconds` is given up.
    private func step<T>(within seconds: Int = NASSession.answer,
                         _ work: @escaping (_ client: SMBClient, _ pulse: @escaping () -> Void) async throws -> T) async throws -> T {
        let client = client
        do {
            return try await TimeLimit.run(quiet: .seconds(seconds), stop: { client.session.disconnect() }) { pulse in try await work(client, pulse) }
        } catch {
            throw NASError.from(error)
        }
    }

    func open() async throws {
        guard !connected else { return }
        let account = account
        do {
            try await step { client, pulse in
                try await client.login(username: account.user.isEmpty ? "guest" : account.user, password: account.password)
                pulse()
                try await client.connectShare(account.share)
            }
        } catch {
            throw await LocalNetwork.problem(error, at: account.address)
        }
        connected = true
    }

    func close() async {
        guard connected else { return }
        connected = false
        _ = try? await step(within: 10) { client, _ in
            _ = try? await client.disconnectShare()
            _ = try? await client.logoff()
        }
    }

    /// Signs in anew over a new connection: the NAS forgot the session or closed the connection. The folders are looked at again too.
    func reopen() async throws {
        disconnect()
        client = Self.makeClient(account)
        connected = false
        folders = []
        halves = [:]
        try await open()
    }

    /// Ends the connection without a word to the NAS, as when the network goes.
    func disconnect() {
        client.session.disconnect()
    }

    /// `folder/a/b` inside the share, with the folder of the connection in front. In composed form, as every name (`NASName.file`).
    func path(_ relative: String) -> String {
        [account.folder, relative].map { AlbumPath.clean($0) }.filter { !$0.isEmpty }.joined(separator: "/").precomposedStringWithCanonicalMapping
    }

    /// Makes a folder and the folders above it (inside the share) where they are missing.
    func ensureFolder(_ path: String) async throws {
        var made = ""
        for part in path.split(separator: "/") {
            let current = made.isEmpty ? String(part) : "\(made)/\(part)"
            made = current
            guard !folders.contains(current) else { continue }
            do {
                try await step { client, _ in
                    if try await !client.existDirectory(path: current) {
                        try await client.createDirectory(path: current)
                    }
                }
            } catch {
                // made meanwhile by another device: fine
                if (try? await step { client, _ in try await client.existDirectory(path: current) }) != true {
                    throw error
                }
            }

            folders.insert(current)
        }
    }

    /// The size of a file, nil when there is none. (A NAS that did not answer has not said that there is none.)
    func size(of path: String) async throws -> UInt64? {
        do {
            return try await step { client, _ in try await client.fileStat(path: path).size }
        } catch let error as NASError where error.kind == .notFound {
            return nil
        }
    }

    /// A part of a file, at most `length` bytes from `offset` on.
    func read(_ path: String, offset: UInt64, length: UInt32) async throws -> Data {
        try await step { client, _ in
            let reader = client.fileReader(path: path)
            do {
                let data = try await reader.read(offset: offset, length: length)
                try? await reader.close()
                return data
            } catch {
                try? await reader.close()
                throw error
            }
        }
    }

    /// The number all files of a photo get in a folder (`NASName.number`). `files`: with the file on this iPhone where it was read.
    func number(for files: [(name: String, size: UInt64?, file: URL?)], in folder: String) async throws -> Int {
        try await ensureFolder(folder)
        let number = try await NASName.number(for: files.map { ($0.name, $0.size) }, taken: { try await self.size(of: "\(folder)/\($0)") }) { name, index in
            guard let file = files[index].file, let size = files[index].size else { return false }
            return try await self.isSame("\(folder)/\(name)", as: file, size: size)
        }
        guard let number else {
            throw Self.tooMany
        }

        return number
    }

    private static var tooMany: NASError {
        NASError(kind: .other, message: String(localized: "Too many files of this name in the folder."))
    }

    /// Puts a local file at `folder/name`. The same file there (its size, and its time or its ends: `isSame`) is a `duplicate`, nothing is written; where another
    /// one has the name, the file gets the next number, from `number` on. It is written under a hidden name (`NASName.part`, `key` names the file on this iPhone)
    /// and renamed when it is whole, so a scan never reads half a photo.
    func put(_ file: URL, folder: String, name: String, number: Int = 1, key: String, progress: @escaping (Double) -> Void) async throws
        -> (duplicate: Bool, path: String) {
        let fileSize = UInt64((try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value ?? 0)
        try await ensureFolder(folder)
        var free: String?
        for next in number..<number + NASName.numbers {
            let candidate = "\(folder)/\(NASName.numbered(name, next))"
            guard let existing = try await size(of: candidate) else {
                free = candidate
                break
            }

            if existing == fileSize, try await isSame(candidate, as: file, size: fileSize) {
                return (true, candidate)
            }
        }

        guard let target = free else {
            throw Self.tooMany
        }

        let part = "\(folder)/\(try await freePart(name, key: key, in: folder))"
        do {
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            try await step(within: Self.standstill) { client, pulse in
                try await client.upload(fileHandle: handle, path: part) { fraction in
                    pulse()
                    progress(fraction)
                }
            }
            try await step { client, _ in try await client.rename(from: part, to: target) }
        } catch {
            let problem = NASError.from(error)
            await takeBack(part, after: problem)
            throw problem
        }

        if let date = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date {
            await setTimes(target, date)
        }

        return (false, target)
    }

    // MARK: - the place

    /// Beside the photos the app leaves this one small file in the folder of the connection (`NASPlace`). MatPhoto and MatPhoto Desktop pass it over: its name
    /// begins with a dot and ends like no photo.
    static let markName = ".matphoto-backup"

    private var markPath: String {
        let folder = path("")
        return (folder.isEmpty ? "" : folder + "/") + Self.markName
    }

    /// What the file says; nil: there is none, nor maybe the folder. Empty: it is there without a word (the NAS went off while it was written).
    func mark() async throws -> String? {
        let path = markPath
        guard let size = try await size(of: path) else { return nil }
        guard size > 0 else { return "" }
        let data = try await step { client, _ in try await client.download(path: path) }
        return String(decoding: data.prefix(100), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Leaves it where there is none (or an empty one).
    func leaveMark(_ id: String) async throws {
        let folder = path("")
        if !folder.isEmpty {
            try await ensureFolder(folder)
        }

        let path = markPath
        if let size = try await size(of: path) {
            guard size == 0 else { return }
            // (SMBClient writes new files only)
            await remove(path)
        }

        try await step { client, _ in try await client.upload(content: Data(id.utf8), path: path) }
    }

    // MARK: - halves of files

    /// The hidden name for a file, free to be written: what a try before left under it goes first. Where the NAS still holds that open, another name.
    private func freePart(_ name: String, key: String, in folder: String) async throws -> String {
        let part = NASName.part(name, key: key)
        let halves = await leftovers(in: folder)
        if let halves, !halves.contains(part) {
            return part
        }

        if try await size(of: "\(folder)/\(part)") != nil, !(await remove("\(folder)/\(part)")) {
            return NASName.part(name, key: UUID().uuidString)
        }

        return part
    }

    /// An upload failed: what it wrote goes. The NAS holds the file open for the connection that wrote it, so that one has to end first. Where the file goes
    /// once more over a new connection anyway, or the NAS is out of reach, the next try finds it under the same name (`freePart`).
    private func takeBack(_ part: String, after problem: NASError) async {
        switch problem.reaction(repeated: false) {
        case .stop, .next:
            if (try? await reopen()) != nil {
                await remove(part)
            }
        case .again, .pause:
            break
        }
    }

    /// The halves in a folder, asked for once per connection (nil: the NAS did not say); those nobody writes any more go on the way.
    private func leftovers(in folder: String) async -> Set<String>? {
        if let known = halves[folder] {
            return known
        }

        let found = try? await clearLeftovers(in: folder)
        halves.updateValue(found, forKey: folder)
        return found
    }

    /// Removes the halves of files that lie in a folder for a day or longer: an upload that broke off in a video left gigabytes there, which nobody sees.
    /// Younger ones another device of this name may be writing. Answers the names that stay.
    @discardableResult
    private func clearLeftovers(in folder: String, now: Date = Date()) async throws -> Set<String> {
        let found: [File] = try await step { client, _ in
            do {
                return try await client.listDirectory(path: folder, pattern: "*.part")
            } catch let error as ErrorResponse where error.header.status == 0xC000_000F { // NO_SUCH_FILE: there is none
                return []
            }
        }

        var left: Set<String> = []
        for half in found where !half.isDirectory && NASName.isPart(half.name) {
            if now.timeIntervalSince(half.lastWriteTime) >= 24 * 60 * 60, await remove("\(folder)/\(half.name)") {
                continue
            }

            left.insert(half.name)
        }

        return left
    }

    /// The same in every folder of this iPhone, with those of the years and months: earlier versions of the app took another hidden name at every try and never
    /// came back for what a broken-off one had left.
    func clearLeftovers(below folder: String) async throws {
        try await clearLeftovers(in: folder)
        for name in try await folders(in: folder) where NASName.isTime(name) {
            try Task.checkCancellation()
            try await clearLeftovers(below: "\(folder)/\(name)")
        }
    }

    /// The names of all files in a folder, the hidden ones too (the live test).
    func files(in folder: String) async throws -> [String] {
        try await step { client, _ in try await client.listDirectory(path: folder) }.filter { !$0.isDirectory }.map(\.name).sorted()
    }

    // MARK: - what a scan sees

    /// The time the photo was taken as the times of the file (MatPhoto and MatPhoto Desktop take it for a photo without EXIF; a file manager sorts by it).
    /// SMBClient sets them after an upload too, but says nothing when that fails: here it happens once more on the file as it is named in the end.
    func setTimes(_ path: String, _ date: Date) async {
        // FILETIME: 100-ns steps since 1601-01-01
        let raw = UInt64(max(0, (date.timeIntervalSince1970 + 11_644_473_600) * 10_000_000))
        var data = Data()
        for value in [raw, raw, raw, UInt64(0)] {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }

        withUnsafeBytes(of: UInt32(0x20).littleEndian) { data.append(contentsOf: $0) } // FILE_ATTRIBUTE_ARCHIVE
        withUnsafeBytes(of: UInt32(0).littleEndian) { data.append(contentsOf: $0) }
        let times = data
        let smbPath = path.split(separator: "/").joined(separator: "\\").precomposedStringWithCanonicalMapping
        _ = try? await step { client, _ in _ = try await client.session.setInfo(path: smbPath, FileBasicInformation(data: times)) }
    }

    /// The times of a file on the share (created, written), nil when there is none – what a file manager and MatPhoto's scan see.
    func times(of path: String) async -> (created: Date, written: Date)? {
        let stat = try? await step { client, _ in try await client.fileStat(path: path) }
        return stat.map { ($0.creationTime, $0.lastWriteTime) }
    }

    /// Removes a file; false when the NAS did not do it.
    @discardableResult
    func remove(_ path: String) async -> Bool {
        (try? await step { client, _ in try await client.deleteFile(path: path) }) != nil
    }

    /// The folders right inside a folder of the share (hidden ones left out).
    func folders(in path: String) async throws -> [String] {
        try await step { client, _ in try await client.listDirectory(path: path) }
            .filter { $0.isDirectory && !$0.isHidden && $0.name != "." && $0.name != ".." && !$0.name.hasPrefix(".") }
            .map(\.name)
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// Writes and removes a small file in the folder of the connection: it is there and the account may write.
    func check() async throws {
        let folder = path("")
        if !folder.isEmpty {
            try await ensureFolder(folder)
        }

        let probe = (folder.isEmpty ? "" : folder + "/") + ".matphoto-check-\(UUID().uuidString.prefix(6))"
        try await step { client, pulse in
            try await client.upload(content: Data("MatPhoto".utf8), path: probe)
            pulse()
            try await client.deleteFile(path: probe)
        }
    }

    func freeSpace() async -> UInt64? {
        try? await step { client, _ in try await client.availableSpace() }
    }
}

/// What the setup of a NAS asks before there is a connection: the shares of the NAS.
enum NASProbe {
    static func shares(host: String, user: String, password: String) async throws -> [String] {
        let address = NASAccount.split(host)
        let client = SMBClient(host: address.host, port: address.port)
        do {
            let shares = try await TimeLimit.run(quiet: .seconds(30), stop: { client.session.disconnect() }) { pulse in
                try await client.login(username: user.isEmpty ? "guest" : user, password: password)
                pulse()
                let shares = try await client.listShares()
                pulse()
                _ = try? await client.logoff()
                return shares
            }
            // folders only: a disk share has no type bit set (printers, devices, IPC$ and the hidden admin shares have)
            return shares
                .filter { !$0.type.contains(.printQueue) && !$0.type.contains(.device) && !$0.type.contains(.ipc) && !$0.type.contains(.special) && !$0.name.hasSuffix("$") }
                .map(\.name)
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        } catch {
            throw await LocalNetwork.problem(error, at: address)
        }
    }
}
