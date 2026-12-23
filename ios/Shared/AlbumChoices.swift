import Foundation

/// An album of a library as something to choose: its path (the app and the share sheet know albums by it) and how many photos lie in it.
struct AlbumOption: Identifiable, Hashable, Sendable {
    let path: String
    var photoCount = 0

    var id: String { path }
    var name: String { path.split(separator: "/").last.map(String.init) ?? path }
    var parent: String {
        guard let slash = path.lastIndex(of: "/") else { return "" }
        return String(path[..<slash])
    }
}

/// The date the name of an album begins with, as MatPhoto reads it (`AlbumNames.Parse` of the server): `2026.12.24 Christmas`, `2026-12-24`, `20261224`, also only
/// a month (`2026.12`) or a year (`2026 Trips`). What the name does not say is 0.
struct AlbumDate: Hashable, Comparable, Sendable {
    let year: Int
    let month: Int
    let day: Int

    init?(of name: String) {
        let text = Array(name.utf8)
        func number(_ start: Int, _ length: Int) -> Int? {
            guard start + length <= text.count else { return nil }
            var value = 0
            for byte in text[start..<start + length] {
                guard (48...57).contains(byte) else { return nil }
                value = value * 10 + Int(byte - 48)
            }
            return value
        }
        /// Where the next number begins; `loose`: a space between them, or nothing, counts as well.
        func after(_ end: Int, loose: Bool) -> Int? {
            guard end < text.count else { return nil }
            if [UInt8(ascii: "."), UInt8(ascii: "-"), UInt8(ascii: "_")].contains(text[end]) || (loose && text[end] == UInt8(ascii: " ")) { return end + 1 }
            return loose ? end : nil
        }
        func isEnd(_ end: Int) -> Bool { end >= text.count || !(48...57).contains(text[end]) }

        guard let year = number(0, 4), (1900...2099).contains(year) else { return nil }
        if let start = after(4, loose: true), let month = number(start, 2), (1...12).contains(month),
           let next = after(start + 2, loose: true), let day = number(next, 2), (1...31).contains(day), isEnd(next + 2) {
            (self.year, self.month, self.day) = (year, month, day)
        } else if let start = after(4, loose: false), let month = number(start, 2), (1...12).contains(month), isEnd(start + 2) {
            (self.year, self.month, self.day) = (year, month, 0)
        } else if isEnd(4) {
            (self.year, self.month, self.day) = (year, 0, 0)
        } else {
            return nil
        }
    }

    static func < (a: AlbumDate, b: AlbumDate) -> Bool {
        (a.year, a.month, a.day) < (b.year, b.month, b.day)
    }
}

/// The order of albums on every page and in every choice: folder by folder, names that begin with a date first and the newest of them at the top, the others as
/// people sort. An album stands before those in it.
enum AlbumOrder {
    private struct Part {
        let name: String
        let date: AlbumDate?
    }

    static func sorted<Album>(_ albums: [Album], path: (Album) -> String) -> [Album] {
        // (each name is read once, not at every comparison)
        albums.map { album in (album, path(album).split(separator: "/").map { Part(name: String($0), date: AlbumDate(of: String($0))) }) }
            .sorted { comesFirst($0.1, $1.1) }
            .map(\.0)
    }

    private static func comesFirst(_ a: [Part], _ b: [Part]) -> Bool {
        for (a, b) in zip(a, b) where !AlbumPath.isSame(a.name, b.name) {
            switch (a.date, b.date) {
            case let (first?, second?) where first != second: return first > second
            case (.some, nil): return true
            case (nil, .some): return false
            default:
                let order = a.name.localizedStandardCompare(b.name)
                return order == .orderedSame ? a.name.utf8.lexicographicallyPrecedes(b.name.utf8) : order == .orderedAscending
            }
        }

        return a.count < b.count
    }
}

/// What a choice of an album offers (`AlbumPicker` in the app and in the share sheet): pure, the view only shows it.
enum AlbumChoices {
    /// The albums in one folder.
    struct Group: Identifiable, Hashable, Sendable {
        /// Empty: the albums in no folder.
        let folder: String
        let albums: [AlbumOption]

        var id: String { folder }
    }

    /// The albums folder by folder, the folder with the newest first. (A folder is a heading: photos go into an album.)
    static func groups(_ albums: [AlbumOption]) -> [Group] {
        var order: [String] = []
        var inFolder: [String: [AlbumOption]] = [:]
        for album in AlbumOrder.sorted(albums, path: \.path) {
            if inFolder[album.parent] == nil { order.append(album.parent) }
            inFolder[album.parent, default: []].append(album)
        }

        return order.map { Group(folder: $0, albums: inFolder[$0] ?? []) }
    }

    /// The albums of these paths that are there, in the order of the paths.
    static func named(_ paths: [String], among albums: [AlbumOption]) -> [AlbumOption] {
        let known = Dictionary(albums.map { ($0.path, $0) }) { first, _ in first }
        return paths.compactMap { known[$0] }
    }

    // MARK: - the search

    /// The words of a search, ready to be compared: without case and accents, "Strasse" is "Straße".
    static func words(_ text: String) -> [String] {
        plain(text).split { $0.isWhitespace || $0 == "/" }.map(String.init)
    }

    static func plain(_ text: String) -> String {
        text.replacingOccurrences(of: "ß", with: "ss").folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// The albums that have every word somewhere in their path: "christmas 2026" finds "2026/2026.12.24 Christmas".
    static func search(_ text: String, among albums: [AlbumOption]) -> [AlbumOption] {
        let words = words(text)
        guard !words.isEmpty else { return albums }
        return AlbumOrder.sorted(albums.filter { album in
            let path = plain(album.path)
            return words.allSatisfy(path.contains)
        }, path: \.path)
    }

    /// The new album a search offers: its path. Nil when an album has that name already (it is among the hits), or nothing is left of the name.
    static func made(of text: String, days: [String], format: String?, among albums: [AlbumOption]) -> String? {
        let typed = name(text)
        guard !typed.isEmpty else { return nil }
        let dated = AlbumDate(of: typed) == nil ? name("\(date(of: days, format: format)) \(typed)") : typed
        let taken = Set([typed, dated].map(plain))
        guard !albums.contains(where: { taken.contains(plain($0.name)) }) else { return nil }
        return path(dated, in: folder(for: days, among: albums))
    }

    // MARK: - a new album

    /// One name, never a path: a `/` in it is a space.
    static func name(_ typed: String) -> String {
        AlbumPath.named(typed.replacingOccurrences(of: "/", with: " "))
    }

    static func path(_ name: String, in folder: String) -> String {
        folder.isEmpty ? name : "\(folder)/\(name)"
    }

    /// The date a new album for photos of these days begins with, in the pattern of MatPhoto: that of the first photo, as the import names its albums. Empty
    /// for photos of more than a month, or when nobody knows their days.
    static func date(of days: [String], format: String?) -> String {
        guard let first = days.min(), let last = days.max(), let from = CameraTime.day(first), let to = CameraTime.day(last),
              to.timeIntervalSince(from) <= 31 * 24 * 3600 else { return "" }
        return AlbumDateFormat.text(first, format)
    }

    /// The folder a new album goes into: the one most albums of that year lie in. A year without albums gets a folder of its own where the last year with some
    /// has one ("2025/2025.08.03 …" → "2026"). Empty: the top of the library.
    static func folder(for days: [String], among albums: [AlbumOption], today: Date = Date()) -> String {
        let year = days.min().flatMap { Int($0.prefix(4)) } ?? Calendar.folders.component(.year, from: today)
        let dated = albums.compactMap { album in AlbumDate(of: album.name).map { (year: $0.year, parent: album.parent) } }
        func most(of year: Int) -> String? {
            let counts = Dictionary(dated.filter { $0.year == year }.map { ($0.parent, 1) }, uniquingKeysWith: +)
            return counts.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key
        }

        if let folder = most(of: year) { return folder }
        guard let nearest = dated.map(\.year).filter({ $0 < year }).max() ?? dated.map(\.year).min(), let folder = most(of: nearest) else {
            // no album with a date in its name, but a folder of the year
            return albums.contains { $0.parent == String(year) } ? String(year) : ""
        }

        var parts = folder.split(separator: "/").map(String.init)
        guard parts.last == String(nearest) else { return folder }
        parts[parts.count - 1] = String(year)
        return parts.joined(separator: "/")
    }

    /// The folders a new album may go into: those that hold albums, the year of the photos and the top of the library ("").
    static func folders(_ albums: [AlbumOption], and suggested: String) -> [String] {
        var folders = Set([suggested])
        for album in albums {
            var folder = album.parent
            while !folder.isEmpty {
                folders.insert(folder)
                folder = AlbumOption(path: folder).parent
            }
        }

        folders.remove("")
        return [""] + AlbumOrder.sorted(Array(folders)) { $0 }
    }
}

/// The pattern MatPhoto writes the date of an album in (`albumDateFormat` of a library, as .NET has it: `yyyy.MM.dd`).
enum AlbumDateFormat {
    static let usual = "yyyy.MM.dd"

    /// A day (`2026-12-24`) in the pattern. One with names of months or days in it is not ours to write: the usual one then.
    static func text(_ day: String, _ format: String?) -> String {
        let parts = day.split(separator: "-").map(String.init)
        guard parts.count == 3 else { return "" }
        return written(parts, format ?? usual) ?? written(parts, usual) ?? ""
    }

    private static func written(_ parts: [String], _ format: String) -> String? {
        var text = ""
        var rest = format[...]
        while let first = rest.first {
            let run = rest.prefix { $0 == first }
            rest = rest.dropFirst(run.count)
            switch (first, run.count) {
            case ("y", 4): text += parts[0]
            case ("y", 2): text += parts[0].suffix(2)
            case ("M", 2): text += parts[1]
            case ("M", 1): text += parts[1].drop { $0 == "0" }
            case ("d", 2): text += parts[2]
            case ("d", 1): text += parts[2].drop { $0 == "0" }
            case ("'", _): continue
            default:
                if first.isLetter { return nil }
                text += run
            }
        }

        return text.isEmpty ? nil : text
    }
}

/// The albums photos went into last, for each library by itself: kept in the app group, the share sheet knows them too.
enum RecentAlbums {
    private static let prefix = "albums.recent."
    static let most = 5

    private static func key(_ library: String, _ connection: String) -> String { "\(prefix)\(connection).\(library)" }

    /// The last one first. (One that was deleted or renamed elsewhere is still among them: `AlbumChoices.named` leaves it out.)
    static func of(_ library: String, in connection: String, defaults: UserDefaults = AppGroup.defaults) -> [String] {
        defaults.stringArray(forKey: key(library, connection)) ?? []
    }

    static func remember(_ path: String, of library: String, in connection: String, defaults: UserDefaults = AppGroup.defaults) {
        guard !path.isEmpty else { return }
        let others = of(library, in: connection, defaults: defaults).filter { $0 != path }
        defaults.set(Array(([path] + others).prefix(most)), forKey: key(library, connection))
    }

    /// An album has another path now, and with it those in it.
    static func moved(_ path: String, to new: String, of library: String, in connection: String, defaults: UserDefaults = AppGroup.defaults) {
        let before = of(library, in: connection, defaults: defaults)
        let after = before.map { $0 == path ? new : $0.hasPrefix(path + "/") ? new + $0.dropFirst(path.count) : $0 }
        if after != before { defaults.set(after, forKey: key(library, connection)) }
    }

    /// Forgets those of any other MatPhoto than these.
    static func cleanUp(keeping connections: [String], defaults: UserDefaults = AppGroup.defaults) {
        for key in defaults.dictionaryRepresentation().keys
        where key.hasPrefix(prefix) && !connections.contains(where: { key.hasPrefix("\(prefix)\($0).") }) {
            defaults.removeObject(forKey: key)
        }
    }
}
