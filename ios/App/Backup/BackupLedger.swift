import Foundation

/// What was backed up already to one target: an append-only list (one line per file and per finished photo, cheap to write after every upload), the photos
/// that would not go with the reason, and the numbers.
final class BackupLedger: @unchecked Sendable {
    struct Numbers: Codable {
        var uploaded = 0
        var duplicates = 0
        var bytes: Int64 = 0
        var lastSuccess: Date?
        /// MatPhoto: when it took the last new file, by its own clock (`isRolledBack`).
        var lastUpload: Date?
        /// MatPhoto: how many files of this iPhone it has at least – what it said last, and every new one it took since (nil: it was not asked yet). Photos taken
        /// after MatPhoto was set back to a backup of its own move `lastUpload` past the gap; the files missing in this number they do not bring back.
        var expected: Int?
    }

    /// A NAS: the place the photos done went to (`NASPlace`).
    struct Place: Codable, Equatable {
        /// What the hidden file there says; nil: nobody looked for it yet, or the NAS keeps none.
        var id: String?
        /// When the NAS was asked last.
        var looked: Date?
        /// What was backed up is not there any more: nothing goes there until the person has said how to go on.
        var isLost = false
        /// What the file said before the person went on without the photos of then (`acceptPlace`): found again, they are there after all.
        var before: String?

        /// Once a day somebody looks, also when nothing is left to do.
        func isDue(now: Date = Date()) -> Bool {
            guard let looked, looked <= now else { return true }
            return now.timeIntervalSince(looked) >= 24 * 60 * 60
        }
    }

    /// A photo of which files counted as done that are not there: which of its files are, and which are not.
    struct Reopened: Equatable {
        let asset: String
        var there: [String] = []
        var missing: [String] = []
    }

    /// Whether a photo that is not done has its turn.
    enum Standing: Equatable {
        case due
        /// It failed a moment ago: its next turn, and why it failed.
        case resting(until: Date, reason: String)
        /// Left out for now, with the reason.
        case givenUp(String)
    }

    /// A photo that would not go on its own account. It is given up on only after several tries spread over more than an hour, and never for good: a week
    /// later, or with another version of the app, it has its turn again.
    struct Trouble: Codable, Equatable {
        var reason: String
        var tries = 0
        var last = Date.distantPast
        /// MatPhoto does not take the file: the same answer would come again soon.
        var refused = false
        /// The version of the app that tried last.
        var build: String?

        static let waits: [TimeInterval] = [10 * 60, 60 * 60]
        static let givenUpFor: TimeInterval = 7 * 24 * 60 * 60
        static let refusedFor: TimeInterval = 30 * 24 * 60 * 60

        func standing(now: Date, build current: String?) -> Standing {
            // (a try "in the future": the clock was set back since)
            guard last <= now else { return .due }
            let passed = now.timeIntervalSince(last)
            if refused {
                return passed < Self.refusedFor ? .givenUp(reason) : .due
            }

            if tries > Self.waits.count {
                return passed < Self.givenUpFor && build == current ? .givenUp(reason) : .due
            }

            let wait = Self.waits[max(tries, 1) - 1]
            return passed < wait ? .resting(until: last.addingTimeInterval(wait), reason: reason) : .due
        }
    }

    let folder: URL
    private let build: String?
    private let lock = NSLock()
    private var units: Set<String> = []
    private var assets: Set<String> = []
    /// A NAS: the number the files of a photo under way have in their names (`number(of:)`).
    private var suffixes: [String: Int] = [:]
    private var troubles: [String: Trouble] = [:]
    /// Photos that would not go, whatever the reason was, and did not go since.
    private var behind: Set<String> = []
    private var ground = Place()
    private var counted = Numbers()
    /// Lines the list did not take (the file was locked, the iPhone full): they go with the next one.
    private var unsaved = Data()
    /// Files that are there but did not open (the iPhone was not unlocked yet): they are never written over with what is known without them.
    private var unread: Set<URL> = []
    private var closed = false

    private var log: URL { folder.appendingPathComponent("done.log") }
    private var troublesFile: URL { folder.appendingPathComponent("skipped.json") }
    private var numbersFile: URL { folder.appendingPathComponent("numbers.json") }
    private var behindFile: URL { folder.appendingPathComponent("stumbled.json") }
    private var placeFile: URL { folder.appendingPathComponent("place.json") }
    private var deviceFile: URL { folder.appendingPathComponent("device") }

    static func folder(of target: String) -> URL {
        AppGroup.container.appendingPathComponent("Backup").appendingPathComponent(target)
    }

    /// Something was backed up to a target before.
    static func exists(for target: String) -> Bool {
        FileManager.default.fileExists(atPath: folder(of: target).appendingPathComponent("done.log").path)
    }

    convenience init(target: String) {
        self.init(folder: Self.folder(of: target))
    }

    init(folder: URL, build: String? = Bundle.main.infoDictionary?["CFBundleVersion"] as? String) {
        self.folder = folder
        self.build = build
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        load()
    }

    var numbers: Numbers { lock.withLock { counted } }
    var doneAssets: Int { lock.withLock { assets.count } }
    /// Something is at the target that this ledger counts as backed up.
    var hasBackups: Bool { lock.withLock { !assets.isEmpty || !units.isEmpty } }

    // MARK: - what is done

    func isDone(asset: String) -> Bool { lock.withLock { assets.contains(asset) } }
    func isDone(unit: String) -> Bool { lock.withLock { units.contains(unit) } }
    /// A file as MatPhoto names it.
    func isDone(_ name: BackupFiles.Name) -> Bool { BackupFiles.keys(of: name).contains(where: isDone(unit:)) }

    /// `taken`: MatPhoto took the file as a new one, at this moment of its clock.
    func markUnit(_ unit: String, duplicate: Bool, bytes: Int64 = 0, taken: Date? = nil) {
        lock.withLock {
            guard !units.contains(unit) else {
                return
            }

            units.insert(unit)
            append("u\t\(unit)\n")
            if duplicate {
                counted.duplicates += 1
            } else {
                counted.uploaded += 1
                counted.bytes += bytes
                counted.expected = counted.expected.map { $0 + 1 }
            }

            counted.lastSuccess = Date()
            if let taken {
                counted.lastUpload = max(counted.lastUpload ?? .distantPast, taken)
            }

            saveNumbers()
        }
    }

    func markAsset(_ asset: String) {
        lock.withLock {
            if troubles.removeValue(forKey: asset) != nil {
                saveTroubles()
            }

            if behind.remove(asset) != nil {
                saveBehind()
            }

            guard !assets.contains(asset) else {
                return
            }

            assets.insert(asset)
            suffixes[asset] = nil
            append("a\t\(asset)\n")
        }
    }

    /// The number the files of a photo have on the NAS, where another photo has their name already ("IMG_1 (2).HEIC"). Remembered before the first of them
    /// goes: broken off between a photo and its video, the video gets the same number later, and they stay a pair. Nil: none, or the photo is done.
    func number(of asset: String) -> Int? {
        lock.withLock { suffixes[asset] }
    }

    func setNumber(_ number: Int, of asset: String) {
        lock.withLock {
            guard suffixes[asset] != number, !assets.contains(asset) else { return }
            suffixes[asset] = number
            append("n\t\(number)\t\(asset)\n")
        }
    }

    /// A photo counted as done has another file to back up (its RAW, which older versions left out): it is open again, the files of it that went (`done`)
    /// stay done.
    func reopen(_ asset: String, done: [String]) {
        reopen([Reopened(asset: asset, there: done)])
    }

    /// Files that counted as done are not at the target: they go again, and a photo done as a whole is open again for them. Written in one go, the photo after
    /// its files: broken off in the middle it still counts as done, and whoever asked asks again.
    func reopen(_ photos: [Reopened]) {
        lock.withLock {
            var lines = ""
            for photo in photos {
                for unit in photo.missing where units.remove(unit) != nil {
                    lines += "x\t\(unit)\n"
                }

                // (of a photo not done as a whole nothing else is known)
                guard assets.remove(photo.asset) != nil else { continue }
                for unit in photo.there where units.insert(unit).inserted {
                    lines += "u\t\(unit)\n"
                }

                lines += "r\t\(photo.asset)\n"
            }

            if !lines.isEmpty {
                append(lines)
            }
        }
    }

    // MARK: - what would not go

    func standing(of asset: String, now: Date = Date()) -> Standing {
        lock.withLock { troubles[asset]?.standing(now: now, build: build) ?? .due }
    }

    /// The photos given up on now, with the reason.
    func givenUp(now: Date = Date()) -> [String: String] {
        lock.withLock {
            troubles.compactMapValues { trouble in
                guard case .givenUp(let reason) = trouble.standing(now: now, build: build) else { return nil }
                return reason
            }
        }
    }

    /// Of the photos given up on now, those MatPhoto does not take: it would say the same again.
    func refused(now: Date = Date()) -> Set<String> {
        lock.withLock {
            Set(troubles.filter { _, trouble in
                guard trouble.refused, case .givenUp = trouble.standing(now: now, build: build) else { return false }
                return true
            }.keys)
        }
    }

    /// Photos failed on their own account, with the reason. The second file of a photo that failed a moment ago is the same try.
    func fail(_ photos: [String: String], now: Date = Date()) {
        lock.withLock {
            var changed = false
            for (asset, reason) in photos where !assets.contains(asset) {
                let trouble = troubles[asset] ?? Trouble(reason: reason)
                guard trouble.standing(now: now, build: build) == .due else { continue }
                troubles[asset] = Trouble(reason: reason, tries: trouble.tries + 1, last: now, refused: false, build: build)
                changed = true
            }

            if changed {
                saveTroubles()
            }
        }
    }

    func fail(_ asset: String, reason: String, now: Date = Date()) {
        fail([asset: reason], now: now)
    }

    /// It failed on its own account before, and did not go since.
    func hasFailed(_ asset: String) -> Bool {
        lock.withLock { (troubles[asset]?.tries ?? 0) > 0 }
    }

    /// MatPhoto does not take a file of the photo, and says why.
    func refuse(_ asset: String, reason: String, now: Date = Date()) {
        lock.withLock {
            troubles[asset] = Trouble(reason: reason, tries: (troubles[asset]?.tries ?? 0) + 1, last: now, refused: true, build: build)
            saveTroubles()
        }
    }

    /// Tries the photos given up on again now, as if they had never failed.
    func retrySkipped() {
        lock.withLock {
            troubles = [:]
            behind = []
            [troublesFile, behindFile].forEach(remove)
        }
    }

    /// A photo would not go. Whatever the reason was: the others go before it from now on (`BackupOrder`), also after a new start of the app.
    func stumble(_ asset: String) {
        lock.withLock {
            guard !assets.contains(asset), behind.insert(asset).inserted else { return }
            saveBehind()
        }
    }

    /// The photos that wait behind the others; those that failed on their own account too.
    var stumbled: Set<String> {
        lock.withLock { behind.union(troubles.keys) }
    }

    /// The photos that only wait for their next try have it now, but after the others; those given up on stay so.
    func retryResting(now: Date = Date()) {
        lock.withLock {
            let kept = troubles.filter { _, trouble in
                if case .givenUp = trouble.standing(now: now, build: build) { return true }
                return false
            }

            guard kept.count != troubles.count else { return }
            behind.formUnion(troubles.keys.filter { kept[$0] == nil })
            troubles = kept
            saveBehind()
            saveTroubles()
        }
    }

    /// What an older MatPhoto answered (400) when the body of an upload broke off halfway – nothing wrong with the file.
    static func brokeOff(_ message: String) -> Bool {
        message.contains("multipart/form-data")
    }

    // MARK: - the place

    /// MatPhoto was asked once what it has of the files of this iPhone (`backup/known`): a new installation of the app uploads nothing twice.
    var knownChecked: Bool {
        get { isMarked("known") }
        set { mark("known", newValue) }
    }

    /// MatPhoto was asked whether it has what counts as done here, and what it has not is open again. Once per ledger: older versions took the page of a
    /// hotspot for its answer, or the word of another MatPhoto. And again when it was set back to a backup of its own (`isRolledBack`).
    var proved: Bool {
        get { isMarked("proved") }
        set { mark("proved", newValue) }
    }

    /// MatPhoto said what it has of all photos, those to do and those done: before that nobody knows what is missing.
    var isChecked: Bool { knownChecked && proved }

    /// The photos done were looked through once for a RAW beside the JPEG, which older versions left out.
    var rawChecked: Bool {
        get { isMarked("raw") }
        set { mark("raw", newValue) }
    }

    /// A NAS: the halves of files that earlier versions left in the folders of this iPhone were removed once.
    var leftoversRemoved: Bool {
        get { isMarked("leftovers") }
        set { mark("leftovers", newValue) }
    }

    /// The NAS or the server was full when a file should go there last.
    var wasFull: Bool {
        get { isMarked("full") }
        set { mark("full", newValue) }
    }

    /// MatPhoto: the id of this iPhone there when it was asked last.
    var device: String? {
        get { (try? Data(contentsOf: deviceFile)).map { String(decoding: $0, as: UTF8.self) } }
        set {
            guard !lock.withLock({ closed }) else { return }
            if let newValue {
                try? Data(newValue.utf8).write(to: deviceFile, options: .atomic)
            } else {
                try? FileManager.default.removeItem(at: deviceFile)
            }
        }
    }

    /// MatPhoto: it said before that it has files of this iPhone.
    var hadFiles: Bool {
        get { isMarked("files") }
        set { mark("files", newValue) }
    }

    /// After a look at what MatPhoto has the last upload is the one it knows of: it also answers a file sent twice, without a new date.
    func setLastUpload(_ date: Date?) {
        lock.withLock {
            guard counted.lastUpload != date else { return }
            counted.lastUpload = date
            saveNumbers()
        }
    }

    /// MatPhoto said how many files of this iPhone it has. `isChecked`: it was asked for each of them, and the number says all there is; else one that took a
    /// file since it was asked has more. (Both are the least it has: a file on its way meanwhile may stand in its number or not.)
    func setReported(_ files: Int, isChecked: Bool = false) {
        lock.withLock {
            let expected = isChecked ? files : max(files, counted.expected ?? 0)
            guard counted.expected != expected else { return }
            counted.expected = expected
            saveNumbers()
        }
    }

    var place: Place { lock.withLock { ground } }

    /// The NAS was asked for the hidden file (`NASPlace`).
    func setPlace(_ id: String?, isLost: Bool, now: Date = Date()) {
        lock.withLock {
            ground = Place(id: id, looked: now, isLost: isLost)
            save(ground, to: placeFile)
        }
    }

    /// The person goes on with the place as it is: what counts as done does not go again, though it is not there (`isPartial`).
    func acceptPlace() {
        if hasBackups {
            isPartial = true
        }

        lock.withLock {
            ground = Place(before: ground.id ?? ground.before)
            // (gone first: one that did not open is not written over)
            remove(placeFile)
            save(ground, to: placeFile)
        }
    }

    /// A NAS: older photos count as done here though they are not there. Nobody may say that everything is backed up until all of it went once more (`reset`).
    var isPartial: Bool {
        get { isMarked("partial") }
        set { mark("partial", newValue) }
    }

    /// The photos go to another place from now on (another NAS or folder, a MatPhoto set up anew): nothing is there yet.
    func reset() {
        lock.withLock {
            units = []
            assets = []
            suffixes = [:]
            troubles = [:]
            behind = []
            ground = Place()
            counted = Numbers()
            unsaved = Data()
            let marks = ["known", "proved", "raw", "files", "leftovers", "full", "partial"].map { folder.appendingPathComponent($0) }
            ([log, troublesFile, behindFile, numbersFile, deviceFile, placeFile] + marks).forEach(remove)
        }
    }

    /// A connection now leads to another place on a NAS: what was backed up before is not there. Another name changes nothing, nor does another account –
    /// unless the share is the personal one: "home" (Synology, QNAP) or the one called like the account is another folder for each of them.
    static func isAnotherPlace(_ old: Connection, _ new: Connection) -> Bool {
        guard old.kind == .nas, new.kind == .nas else { return false }
        /// (with the domain some NAS want in front: "HOME\\anna")
        func user(_ connection: Connection) -> String {
            (connection.user ?? "").split(separator: "\\").last.map { $0.lowercased() } ?? ""
        }

        let users = [user(old), user(new)]
        func place(_ connection: Connection) -> [String] {
            let address = NASAccount.split(connection.host ?? "")
            let share = (connection.share ?? "").lowercased()
            let isPersonal = !share.isEmpty && (["home"] + users).contains(share)
            return [address.host.lowercased(), String(address.port), share, AlbumPath.clean(connection.folder ?? "").lowercased(),
                    isPersonal ? user(connection) : ""]
        }

        return place(old) != place(new)
    }

    /// What the hidden file on a NAS says about the place.
    enum PlaceMatch: Equatable {
        /// The one the photos went to.
        case same
        /// Nobody knows it yet: it is remembered from now on.
        case remember
        /// Another NAS, a folder emptied or made anew: what was backed up is not there.
        case another
    }

    /// `remembered`: what the file said when photos went there; `found`: what it says now (nil: there is none; empty: it is there without a word, which no
    /// other place would have either).
    static func place(remembered: String?, found: String?) -> PlaceMatch {
        guard let remembered, found != "" else { return .remember }
        return remembered == found ? .same : .another
    }

    /// MatPhoto was set back to a backup of its own: its last file of this iPhone is older than the last one it took (some minutes apart they are the same one:
    /// the date it answers with is that of the end of the upload), or it has fewer files of it than it had. (So it has after some were discarded there, too:
    /// then it is asked for all of them once and says that they need not go again.) `asked`: the numbers of before it was asked.
    static func isRolledBack(_ asked: Numbers, device: BackupDevice) -> Bool {
        if let expected = asked.expected, device.counts.backedUp < expected {
            return true
        }

        return isRolledBack(lastUpload: asked.lastUpload, lastBackup: device.lastBackupDate)
    }

    static func isRolledBack(lastUpload: Date?, lastBackup: Date?) -> Bool {
        guard let lastUpload else { return false }
        guard let lastBackup else { return true }
        return lastUpload.timeIntervalSince(lastBackup) > 5 * 60
    }

    /// MatPhoto answers for this iPhone as one it has just met: it was set up anew, or the device was removed there. The id alone does not tell – MatPhoto
    /// counts them from 1, and an older version of the app did not keep it (`remembered` nil) –, but a MatPhoto that had files of it (`hadFiles`) and now
    /// has none does.
    static func isAnotherPlace(remembered: String?, hadFiles: Bool, device: BackupDevice) -> Bool {
        if let remembered, remembered != device.id {
            return true
        }

        return hadFiles && !device.hasFiles
    }

    // MARK: - the files

    /// Its target was switched off, removed or starts anew: another ledger may have the files now, so work that comes back late writes nothing more.
    func close() {
        lock.withLock { closed = true }
    }

    private func isMarked(_ name: String) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path)
    }

    private func mark(_ name: String, _ on: Bool) {
        guard !lock.withLock({ closed }) else { return }
        let file = folder.appendingPathComponent(name)
        if on {
            try? Data().write(to: file)
        } else {
            try? FileManager.default.removeItem(at: file)
        }
    }

    private func load() {
        if let data = try? Data(contentsOf: log) {
            if let last = data.last, last != UInt8(ascii: "\n") {
                // (iOS ended the app, or the iPhone went off, in the middle of a line: the next one stays whole)
                unsaved = Data("\n".utf8)
            }

            for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
                let parts = line.split(separator: "\t", maxSplits: 1)
                guard parts.count == 2 else { continue }
                switch parts[0] {
                case "u":
                    units.insert(String(parts[1]))
                case "x":
                    units.remove(String(parts[1]))
                case "a":
                    assets.insert(String(parts[1]))
                    suffixes[String(parts[1])] = nil
                case "r":
                    assets.remove(String(parts[1]))
                case "n":
                    let named = parts[1].split(separator: "\t", maxSplits: 1)
                    if named.count == 2, let number = Int(named[0]) {
                        suffixes[String(named[1])] = number
                    }
                default:
                    break
                }
            }
        }

        troubles = read(troublesFile) ?? [:]
        counted = read(numbersFile) ?? Numbers()
        behind = read(behindFile) ?? []
        ground = read(placeFile) ?? Place()
    }

    private func read<Value: Decodable>(_ file: URL) -> Value? {
        guard let data = try? Data(contentsOf: file) else {
            if FileManager.default.fileExists(atPath: file.path) {
                unread.insert(file)
            }

            return nil
        }

        return try? JSONDecoder().decode(Value.self, from: data)
    }

    private func save<Value: Encodable>(_ value: Value, to file: URL) {
        guard !closed, !unread.contains(file), let data = try? JSONEncoder().encode(value) else { return }
        try? data.write(to: file, options: .atomic)
    }

    /// A file whose content is not wanted any more, also when it did not open: the next one is written again.
    private func remove(_ file: URL) {
        try? FileManager.default.removeItem(at: file)
        unread.remove(file)
    }

    /// Adds a line to the list, which is never started anew over one that is there but does not open.
    private func append(_ line: String) {
        guard !closed else { return }
        unsaved.append(contentsOf: line.utf8)
        if let handle = try? FileHandle(forWritingTo: log) {
            defer { try? handle.close() }
            do {
                try handle.seekToEnd()
                try handle.write(contentsOf: unsaved)
                unsaved = Data()
            } catch {
                // the next line takes them along
            }
        } else if !FileManager.default.fileExists(atPath: log.path), (try? unsaved.write(to: log)) != nil {
            unsaved = Data()
        }
    }

    private func saveNumbers() { save(counted, to: numbersFile) }
    private func saveTroubles() { save(troubles, to: troublesFile) }
    private func saveBehind() { save(behind, to: behindFile) }
}

extension BackupLedger.Trouble {
    /// Older versions kept only the reason, and gave a photo up for good after three tries at once – also when iCloud was not there: it has its turn now.
    init(from decoder: Decoder) throws {
        if let reason = try? decoder.singleValueContainer().decode(String.self) {
            self.init(reason: reason)
            return
        }

        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(reason: try container.decode(String.self, forKey: .reason), tries: try container.decodeIfPresent(Int.self, forKey: .tries) ?? 0,
                  last: try container.decodeIfPresent(Date.self, forKey: .last) ?? .distantPast,
                  refused: try container.decodeIfPresent(Bool.self, forKey: .refused) ?? false,
                  build: try container.decodeIfPresent(String.self, forKey: .build))
    }
}
