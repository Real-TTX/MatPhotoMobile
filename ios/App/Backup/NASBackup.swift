import Foundation
import SMBClient

/// Errors of a NAS in words for people (the SMB library answers codes).
struct NASError: LocalizedError, Sendable {
    enum Kind: Sendable {
        /// The name or the password is wrong, or the account may not use the share.
        case signIn
        /// The NAS cannot be reached (another network, switched off, the port closed).
        case unreachable
        /// The share or the folder is not there.
        case notFound
        /// The account may not write there.
        case readOnly
        /// The NAS is full.
        case full
        case other
    }

    let kind: Kind
    let detail: String

    var errorDescription: String? {
        switch kind {
        case .signIn: String(localized: "The NAS does not accept the name or the password.")
        case .unreachable: String(localized: "The NAS cannot be reached. Is the iPhone in the same network?")
        case .notFound: String(localized: "The share or the folder is not on the NAS.")
        case .readOnly: String(localized: "This account may not write into the folder on the NAS.")
        case .full: String(localized: "The NAS is full.")
        case .other: detail
        }
    }

    /// Whether the backup should stop until the person changes something (sign-in, rights), rather than try again later.
    var stops: Bool { kind == .signIn || kind == .notFound || kind == .readOnly || kind == .full }

    /// Reads what the SMB library or the network threw.
    static func from(_ error: Error) -> NASError {
        if let error = error as? NASError {
            return error
        }

        // SMBClient says the NT status in English sentences ("The attempted logon is invalid. …")
        let text = String(describing: error)
        let lower = text.lowercased()
        if lower.contains("logon") || lower.contains("logon_failure") || lower.contains("account restriction") || lower.contains("password") {
            return NASError(kind: .signIn, detail: text)
        }

        if lower.contains("share name cannot be found") || lower.contains("bad_network_name") || lower.contains("object name is not found")
            || lower.contains("path to the directory specified was not found") || lower.contains("not_found") {
            return NASError(kind: .notFound, detail: text)
        }

        if lower.contains("required permission") || lower.contains("access_denied") || lower.contains("write protect") || lower.contains("read-only") {
            return NASError(kind: .readOnly, detail: text)
        }

        if lower.contains("disk is full") || lower.contains("disk_full") || lower.contains("not enough space") || lower.contains("quota") {
            return NASError(kind: .full, detail: text)
        }

        if error is URLError || lower.contains("posix") || lower.contains("connection") || lower.contains("timed out") || lower.contains("network")
            || lower.contains("refused") || lower.contains("unreachable") {
            return NASError(kind: .unreachable, detail: text)
        }

        return NASError(kind: .other, detail: text)
    }
}

/// One connection to a share of a NAS: signs in once, makes the folders it needs (and remembers them), puts files there. Not thread safe: one task uses it.
final class NASSession {
    let account: NASAccount
    private let client: SMBClient
    private var connected = false
    private var folders: Set<String> = []

    init(account: NASAccount) {
        self.account = account
        let address = account.address
        client = SMBClient(host: address.host, port: address.port)
    }

    func open() async throws {
        guard !connected else { return }
        do {
            try await client.login(username: account.user.isEmpty ? "guest" : account.user, password: account.password)
            try await client.connectShare(account.share)
            connected = true
        } catch {
            throw NASError.from(error)
        }
    }

    func close() async {
        guard connected else { return }
        connected = false
        _ = try? await client.disconnectShare()
        _ = try? await client.logoff()
    }

    /// `folder/a/b` inside the share, with the folder of the connection in front.
    func path(_ relative: String) -> String {
        [account.folder, relative].map { AlbumPath.clean($0) }.filter { !$0.isEmpty }.joined(separator: "/")
    }

    /// Makes a folder and the folders above it (inside the share) where they are missing.
    func ensureFolder(_ path: String) async throws {
        var current = ""
        for part in path.split(separator: "/") {
            current = current.isEmpty ? String(part) : "\(current)/\(part)"
            guard !folders.contains(current) else { continue }
            do {
                if try await !client.existDirectory(path: current) {
                    try await client.createDirectory(path: current)
                }
            } catch {
                // made meanwhile by another device: fine
                if (try? await client.existDirectory(path: current)) != true {
                    throw NASError.from(error)
                }
            }

            folders.insert(current)
        }
    }

    /// The size of a file, nil when there is none.
    func size(of path: String) async -> UInt64? {
        guard (try? await client.existFile(path: path)) == true else { return nil }
        return try? await client.fileStat(path: path).size
    }

    /// Puts a local file at `folder/name`. A file of the same name and size there is the same photo (nothing is written: `duplicate`); one of another
    /// size gets " (2)" and on. The file is written under a hidden name and renamed when it is whole, so a scan never reads half a photo.
    func put(_ file: URL, folder: String, name: String, progress: @escaping (Double) -> Void) async throws -> (duplicate: Bool, path: String) {
        let fileSize = UInt64((try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value ?? 0)
        try await ensureFolder(folder)
        var target = ""
        for attempt in 1...50 {
            let candidate = "\(folder)/\(Self.numbered(name, attempt))"
            guard let existing = await size(of: candidate) else {
                target = candidate
                break
            }

            if existing == fileSize {
                return (true, candidate)
            }
        }

        guard !target.isEmpty else {
            throw NASError(kind: .other, detail: String(localized: "Too many files of this name in the folder."))
        }

        let part = "\(folder)/.\(UUID().uuidString.prefix(8)).\(name).part"
        do {
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            try await client.upload(fileHandle: handle, path: part, progressHandler: progress)
            try await client.rename(from: part, to: target)
        } catch {
            _ = try? await client.deleteFile(path: part)
            throw NASError.from(error)
        }

        if let date = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date {
            await setTimes(target, date)
        }

        return (false, target)
    }

    /// The time the photo was taken as the times of the file (MatPhoto and ThixPhoto take it for a photo without EXIF; a file manager sorts by it).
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
        let smbPath = path.split(separator: "/").joined(separator: "\\").precomposedStringWithCanonicalMapping
        _ = try? await client.session.setInfo(path: smbPath, FileBasicInformation(data: data))
    }

    /// The times of a file on the share (created, written), nil when there is none – what a file manager and MatPhoto's scan see.
    func times(of path: String) async -> (created: Date, written: Date)? {
        guard let stat = try? await client.fileStat(path: path) else { return nil }
        return (stat.creationTime, stat.lastWriteTime)
    }

    /// Removes a file (the live test cleans up after itself).
    func remove(_ path: String) async {
        _ = try? await client.deleteFile(path: path)
    }

    /// `IMG_1.HEIC`, `IMG_1 (2).HEIC`, `IMG_1 (3).HEIC` …
    static func numbered(_ name: String, _ attempt: Int) -> String {
        guard attempt > 1 else { return name }
        let ext = (name as NSString).pathExtension
        let stem = (name as NSString).deletingPathExtension
        return ext.isEmpty ? "\(stem) (\(attempt))" : "\(stem) (\(attempt)).\(ext)"
    }

    /// The folders right inside a folder of the share (hidden ones left out).
    func folders(in path: String) async throws -> [String] {
        do {
            return try await client.listDirectory(path: path)
                .filter { $0.isDirectory && !$0.isHidden && $0.name != "." && $0.name != ".." && !$0.name.hasPrefix(".") }
                .map(\.name)
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        } catch {
            throw NASError.from(error)
        }
    }

    /// Writes and removes a small file in the folder of the connection: it is there and the account may write.
    func check() async throws {
        let folder = path("")
        if !folder.isEmpty {
            try await ensureFolder(folder)
        }

        let probe = (folder.isEmpty ? "" : folder + "/") + ".matphoto-check-\(UUID().uuidString.prefix(6))"
        do {
            try await client.upload(content: Data("MatPhoto".utf8), path: probe)
            try await client.deleteFile(path: probe)
        } catch {
            throw NASError.from(error)
        }
    }

    func freeSpace() async -> UInt64? {
        try? await client.availableSpace()
    }
}

/// What the setup of a NAS asks before there is a connection: the shares of the NAS.
enum NASProbe {
    static func shares(host: String, user: String, password: String) async throws -> [String] {
        let address = NASAccount.split(host)
        let client = SMBClient(host: address.host, port: address.port)
        do {
            try await client.login(username: user.isEmpty ? "guest" : user, password: password)
            let shares = try await client.listShares()
            _ = try? await client.logoff()
            // folders only: a disk share has no type bit set (printers, devices, IPC$ and the hidden admin shares have)
            return shares
                .filter { !$0.type.contains(.printQueue) && !$0.type.contains(.device) && !$0.type.contains(.ipc) && !$0.type.contains(.special) && !$0.name.hasSuffix("$") }
                .map(\.name)
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        } catch {
            throw NASError.from(error)
        }
    }
}
