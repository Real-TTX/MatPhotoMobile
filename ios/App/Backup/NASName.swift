import CryptoKit
import Foundation

/// The names of files and folders on a NAS: a photo may be called what no NAS takes ("Christmas 24/12.jpg" sent from a Mac), its name may be taken there,
/// and a file being written has a hidden one.
enum NASName {
    /// What Windows and a NAS refuse in a name.
    private static let refused = CharacterSet(charactersIn: "/\\:*?\"<>|")
        .union(CharacterSet(charactersIn: "\u{0}"..."\u{1F}")).union(CharacterSet(charactersIn: "\u{7F}"..."\u{9F}"))

    /// A NAS takes 255 bytes. What `numbered` (" (50)") and `part` (".1a2b3c4d." and ".part") add has to fit as well.
    private static let longestStem = 224
    private static let longestEnding = 15

    /// The name of a device as a folder. Also without every invisible character (`.controlCharacters` has them: the joiner of a family emoji is one), as ever:
    /// what was backed up so far lies in a folder of that name. May be empty.
    static func folder(_ text: String) -> String {
        clean(text, without: refused.union(.controlCharacters))
    }

    /// Without the characters a NAS refuses and without dots or spaces at the ends, one space between words. May be empty.
    private static func clean(_ text: String, without refused: CharacterSet = NASName.refused) -> String {
        let replaced = text.unicodeScalars.map { refused.contains($0) ? " " : String($0) }.joined()
        let words = replaced.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return words.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
    }

    /// The name of a file as a NAS takes it; one that is fine stays as it is. In composed form ("ü" as one character), the only one SMBClient writes: asked for
    /// in the other form, a file that is there would not be found.
    static func file(_ text: String) -> String {
        let name = text.precomposedStringWithCanonicalMapping
        let (stem, ending) = split(name)
        let isFine = !name.unicodeScalars.contains(where: refused.contains) && !stem.isEmpty && stem.utf8.count <= longestStem
            && !name.hasPrefix(".") && !name.hasSuffix(".") && !name.hasSuffix(" ")
        if isFine {
            return name
        }

        let cleaned = clean(shortened(clean(stem)))
        return joined(cleaned.isEmpty ? "Photo" : cleaned, clean(ending).replacingOccurrences(of: " ", with: ""))
    }

    /// `IMG_1.HEIC`, `IMG_1 (2).HEIC`, `IMG_1 (3).HEIC` …
    static func numbered(_ name: String, _ number: Int) -> String {
        guard number > 1 else { return name }
        let (stem, ending) = split(name)
        return joined("\(stem) (\(number))", ending)
    }

    /// What stands before the last dot and behind it. "Mr. Smith at the lake" has no ending.
    private static func split(_ name: String) -> (stem: String, ending: String) {
        guard let dot = name.lastIndex(of: ".") else { return (name, "") }
        let ending = name[name.index(after: dot)...]
        guard !ending.isEmpty, ending.utf8.count <= longestEnding, !ending.contains(where: \.isWhitespace) else { return (name, "") }
        return (String(name[..<dot]), String(ending))
    }

    private static func joined(_ stem: String, _ ending: String) -> String {
        ending.isEmpty ? stem : "\(stem).\(ending)"
    }

    /// Whole characters, as many as fit.
    private static func shortened(_ stem: String) -> String {
        var bytes = 0
        return String(stem.prefix { character in
            bytes += character.utf8.count
            return bytes <= longestStem
        })
    }

    /// How many numbers are tried.
    static let numbers = 50

    /// The number all files of a photo get: the first under which each of them finds its name free, or itself (a file of its size, and `isSame`). Numbered one
    /// by one, a photo and its video parted where another iPhone had a photo of that name: the video then belonged to the photo of the other one. A size not
    /// known (nil) needs a free name. `taken`: the size of the file of a name in the folder, nil when there is none; `isSame`: whether one of the right size is
    /// the file at that place of `files`.
    static func number(for files: [(name: String, size: UInt64?)], taken: (String) async throws -> UInt64?,
                       isSame: (String, Int) async throws -> Bool = { _, _ in true }) async throws -> Int? {
        for number in 1...numbers {
            var fits = true
            for (index, file) in files.enumerated() where fits {
                let name = numbered(file.name, number)
                if let there = try await taken(name) {
                    fits = there == file.size
                    if fits {
                        fits = try await isSame(name, index)
                    }
                }
            }

            if fits {
                return number
            }
        }

        return nil
    }

    /// The hidden name a file is written under until it is whole. `key` names the file on this iPhone: it is the same name at every try, so the next one
    /// replaces what the one before left there.
    static func part(_ name: String, key: String) -> String {
        let hash = SHA256.hash(data: Data(key.utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
        return ".\(hash).\(name).part"
    }

    /// Such a hidden name. Those of older versions, which took another one at every try, look the same.
    static func isPart(_ name: String) -> Bool {
        name.range(of: #"^\.[0-9A-Fa-f]{8}\..+\.part$"#, options: .regularExpression) != nil
    }

    /// The folder of a year or a month (`BackupTarget.nasPath`).
    static func isTime(_ name: String) -> Bool {
        name.range(of: #"^[0-9]{4}(\.[0-9]{2})?$"#, options: .regularExpression) != nil
    }
}
