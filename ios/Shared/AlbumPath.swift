import Foundation

/// The paths of albums – the folders of a library: as people type them, as MatPhoto takes them for new ones, and as it spells those it has.
enum AlbumPath {
    /// `" 2026 / Christmas "` → `2026/Christmas`: no empty parts, no spaces around them. The names stay as they are – a folder that is there has the name it has.
    static func clean(_ text: String) -> String {
        text.split(separator: "/").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: "/")
    }

    // MARK: - new albums

    /// The path of a new album, every part a name MatPhoto takes for a folder (`AlbumNames.Clean` of the server): "Christmas 24.12." becomes "Christmas 24.12",
    /// "Grandma: 80" becomes "Grandma 80". The pages of MatPhoto do the same with what is typed there, its API only says that the folder is not valid.
    /// Empty when nothing is left of it.
    static func named(_ text: String) -> String {
        text.unicodeScalars.split(separator: "/").map(name).filter { !$0.isEmpty }.joined(separator: "/")
    }

    /// The album for what was typed, or another one when that names none (a field left empty).
    static func named(_ text: String, or other: String) -> String {
        let path = named(text)
        return path.isEmpty ? other : path
    }

    /// No file system of a NAS takes these in a name.
    private static let forbidden = Set("\\:*?\"<>|".unicodeScalars)
    /// The longest name, in UTF-16 units as MatPhoto counts them.
    private static let longest = 120

    private static func name(_ part: Substring.UnicodeScalarView) -> String {
        let allowed = String(String.UnicodeScalarView(part.map { $0.value < 0x20 || forbidden.contains($0) ? " " : $0 }))
        let words = allowed.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
        // (whole letters: half an emoji is no text)
        var units = 0
        return withoutEnd(withoutEnd(words.joined(separator: " ")).prefix {
            units += $0.utf16.count
            return units <= longest
        })
    }

    /// Without the dots and spaces at the end: Windows drops them, and then does not find the folder.
    private static func withoutEnd(_ text: some StringProtocol) -> String {
        var text = String(text)
        while let last = text.last, last == "." || last == " " {
            text.removeLast()
        }

        return text
    }

    // MARK: - albums that are there

    /// The path as MatPhoto spells it, as far as it has the album or a folder above it (`known`: the paths of its albums): "summer" is "Summer" when there is
    /// one, "travel/Rome" goes into "Travel". Sent as typed, MatPhoto made a second album beside the first – on a share of Windows out of the same folder.
    /// What is spelt like that comes first; what is not there yet stays as it is.
    static func spelled(_ path: String, like known: [String]) -> String {
        var folders = known.map { $0.split(separator: "/") }
        var spelled: [Substring] = []
        for part in path.split(separator: "/") {
            let depth = spelled.count
            let names = folders.compactMap { $0.count > depth && isAlike($0[depth], part) ? $0[depth] : nil }
            let name = names.first { isSame($0, part) } ?? names.min() ?? part
            spelled.append(name)
            folders = folders.filter { $0.count > depth && isSame($0[depth], name) }
        }

        return spelled.joined(separator: "/")
    }

    /// Whether one of the albums has this path, or lies in a folder of it.
    static func isThere(_ path: String, among known: [String]) -> Bool {
        known.contains { isSame($0, path) || $0.utf8.starts(with: (path + "/").utf8) }
    }

    /// Letter for letter: to Swift an "ü" and a "u" with two dots are the same, on a storage they can be two folders.
    static func isSame(_ a: some StringProtocol, _ b: some StringProtocol) -> Bool {
        a.utf8.elementsEqual(b.utf8)
    }

    /// The same name but for its case and the way its "ü" is written.
    private static func isAlike(_ a: Substring, _ b: Substring) -> Bool {
        a.lowercased() == b.lowercased()
    }
}
