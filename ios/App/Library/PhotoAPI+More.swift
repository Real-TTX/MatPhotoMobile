import Foundation
import MatKit

// The parts of MatPhoto's API for apps the iOS app added (MatPhoto docs/APP-API.md, "MatPhoto for iOS"): explore, people, the import. A MatPhoto without them
// answers 404; the app then says it needs an update. Everything the app does not need is left out; what may be missing is optional.

/// A photo named by its library and id (what explore, people and lists answer).
struct MediaRef: Codable, Hashable, Sendable {
    let library: String
    let id: String

    var key: String { "\(library)/\(id)" }
}

/// A person whose face MatPhoto found (named, or not yet: "who is this?").
struct Person: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let name: String?
    let photoCount: Int
    let coverFaceId: String?
    let hidden: Bool?

    var title: String { name ?? String(localized: "Who is this?") }
}

/// A face on a photo, its box relative to the photo (0…1, top left).
struct PhotoFace: Codable, Identifiable, Hashable, Sendable {
    let faceId: String
    let personId: String?
    let name: String?
    let x: Double
    let y: Double
    let width: Double
    let height: Double

    var id: String { faceId }
}

/// A card of explore: a place, a country, a type, a camera, a year.
struct ExploreCard: Codable, Identifiable, Hashable, Sendable {
    let scope: String
    let title: String
    let subtitle: String?
    let count: Int
    let icon: String?
    let cover: MediaRef?

    var id: String { scope }
}

struct ExploreModel: Codable, Sendable {
    let places: [ExploreCard]
    let countries: [ExploreCard]
    let types: [ExploreCard]
    let cameras: [ExploreCard]
    let years: [ExploreCard]
    let people: [Person]
}

// MARK: - the import

struct ImportSources: Codable, Sendable {
    struct Source: Codable, Identifiable, Hashable, Sendable {
        let id: String
        let name: String
        let canMove: Bool
    }

    struct Target: Codable, Identifiable, Hashable, Sendable {
        let id: String
        let name: String
    }

    let sources: [Source]
    let targets: [Target]
}

struct ImportFolder: Codable, Hashable, Sendable {
    let name: String
    let path: String
}

struct ImportItem: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let fileName: String
    let kind: String?
    let takenDate: String?
    let city: String?
    let duplicate: Bool?
    let state: String?
    let error: String?
    /// Its own fate (`import`, `reject`, `discard`, `skip`) or nil: as its group (MatPhoto `docs/INBOX-RULES.md`, step 3; nil from an older MatPhoto).
    /// `skip`: not imported, it stays waiting in the import folder.
    var fate: String?
    /// The import rule that fits it: the file is in "Clean up" unless dismissed.
    var rule: ImportRule?
    /// Whether MatPhoto has a thumbnail of it (nil from an older MatPhoto: ask for it).
    var hasThumb: Bool? = nil
    /// A Live Photo: its video is not listed, whatever becomes of the photo becomes of it (nil from an older MatPhoto, which lists both files).
    var live: Bool? = nil

    var isCleanup: Bool { rule.map { !$0.dismissed } ?? false }

    /// Its fate is the one its rule gave (a rule that rejects or discards, the file not taken out of "Clean up") – MatPhoto's `ImportService.RuleGave`:
    /// in a skipped album such a file waits with the album, a fate the person gave it does not.
    var ruleGave: Bool {
        guard let fate, let rule, !rule.dismissed else { return false }
        return (rule.then == "reject" && fate == "reject") || (rule.then == "discard" && fate == "discard")
    }
}

/// Why a file is in "Clean up": the words of the rule, what it does (`suggest`, `reject`, `discard`), whether the person took it back out.
struct ImportRule: Codable, Hashable, Sendable {
    let reason: String
    let then: String
    var dismissed: Bool
}

struct ImportAlbumRef: Codable, Hashable, Sendable {
    /// Empty: named by its place (`library`, `path`), chosen among all albums – MatPhoto answers with its id.
    let id: String
    let library: String?
    let path: String?

    /// It is this album, named either way.
    func isSame(_ id: String, library: String?, path: String?) -> Bool {
        self.id.isEmpty || id.isEmpty ? self.library == library && self.path == path : self.id == id
    }
}

struct ImportGroup: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let position: Int?
    var name: String
    let startDate: String?
    let endDate: String?
    let place: String?
    let reason: String?
    let reasonText: String?
    var include: Bool
    var existingAlbum: ImportAlbumRef?
    let itemCount: Int
    var items: [ImportItem]
    /// What becomes of its files: `import`, `reject`, `discard` (nil from an older MatPhoto: import); `include` false = skipped (the fate is kept).
    var fate: String?

    /// What becomes of a file of this group: its own fate, else the group's. In a skipped group a file waits with it unless the person gave it a fate of
    /// its own – Import or Reject imports it out of the skipped album, Discard discards it –; a Reject its rule gave waits too (MatPhoto's
    /// `ImportService.Imports` and `Discards`).
    func fate(of item: ImportItem) -> String {
        guard include else {
            switch item.fate {
            case "discard": return "discard"
            case "import", "reject": return item.ruleGave ? "skip" : item.fate ?? "skip"
            default: return "skip"
            }
        }

        return item.fate ?? fate ?? "import"
    }

    /// Whether the run does something with a file of this group (imports, rejects or discards it) – MatPhoto refuses a start where nothing does.
    func acts(on item: ImportItem) -> Bool {
        fate(of: item) != "skip"
    }

    /// The action of the group as the review shows it: its fate, or `skip`.
    var action: String { include ? (fate ?? "import") : "skip" }
}

struct ImportAlbumChoice: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let library: String?
    let path: String?
    let name: String
    let startDate: String?
    /// One of the albums used last, not one near the dates of the import (nil from an older MatPhoto).
    var recent: Bool? = nil

    /// How the choices name it, as the pages of MatPhoto do (`ImportService.AlbumLabels`): by its name – by where it lies when another one is called like it.
    func label(among choices: [ImportAlbumChoice], libraries: [ImportSources.Target]) -> String {
        choices.contains { $0.id != id && $0.isCalled(name) } ? place(among: choices, libraries: libraries) : name
    }

    /// Where it lies: its path, with its library in front when another library has an album of that name, too – photos in the wrong one are seen by other people.
    func place(among choices: [ImportAlbumChoice], libraries: [ImportSources.Target]) -> String {
        let path = path ?? name
        guard choices.contains(where: { $0.library != library && $0.isCalled(name) }), let mine = libraries.first(where: { $0.id == library }) else { return path }
        return "\(mine.name) / \(path)"
    }

    private func isCalled(_ name: String) -> Bool {
        self.name.compare(name, options: .caseInsensitive) == .orderedSame
    }
}

/// An import as the review page of MatPhoto shows it.
struct ImportRun: Codable, Sendable {
    struct Source: Codable, Sendable {
        let storage: String?
        let name: String?
        let path: String?
        let move: Bool?
    }

    struct Target: Codable, Sendable {
        let library: String?
        let folder: String?
        /// New albums go into a folder of their year (nil from an older MatPhoto).
        var yearFolders: Bool? = nil
    }

    /// An album a done import made or filled, `cover`: a file of the import to show for it.
    struct Album: Codable, Hashable, Sendable, Identifiable {
        let library: String
        let path: String
        let name: String
        let count: Int
        let cover: String?

        var id: String { "\(library)/\(path)" }
    }

    let token: String
    let state: String
    let source: Source?
    let total: Int
    let done: Int
    let imported: Int
    let skipped: Int
    let failed: Int
    let message: String?
    let target: Target?
    var groups: [ImportGroup]
    let albumChoices: [ImportAlbumChoice]?
    let duplicates: [ImportItem]?
    let unreadable: [ImportItem]?
    /// The ids of the files of "Clean up"; the files the run rejected and discarded (nil from an older MatPhoto).
    let cleanup: [String]?
    let rejected: Int?
    let discarded: Int?
    /// The files lie in an import folder (a backup, an upload): what is skipped waits there (nil from an older MatPhoto).
    let inbox: Bool?
    /// False only for an upload into the data volume (a file not imported there is gone): the group action is "Don't import", no file is skipped.
    /// Nil from an older MatPhoto, which can neither skip a file nor move or merge.
    let canSkip: Bool?
    /// The files of a done import that were skipped and still wait in the import folder (nil from an older MatPhoto).
    let waiting: Int?
    /// They go into the library they lie in: MatPhoto moves them there, whatever `source.move` was asked for (nil from an older MatPhoto).
    var inPlace: Bool? = nil
    /// Another one after every change of the review: sent back with a decision, so nobody decides about what they do not see (nil from an older MatPhoto).
    var version: String? = nil
    /// Of a done import: the albums made or filled, and the files that could not be imported, with their reason (nil from an older MatPhoto).
    var albums: [Album]? = nil
    var failures: [ImportItem]? = nil

    /// This MatPhoto takes any album by its place, not only the ones it offers. (It came together with the versions.)
    var takesAnyAlbum: Bool { !(version ?? "").isEmpty }

    var isWorking: Bool { state == "collecting" || state == "analyzing" || state == "importing" }
    var isFinished: Bool { state == "done" || state == "failed" || state == "cancelled" }
    /// This MatPhoto skips single files, moves and merges (`import/{token}/move|merge`, `items/{id}/preview`).
    var canSort: Bool { canSkip != nil }
    /// The name of the review: the folder of an import folder ("Backup Anna iPhone", as under "Waiting for you"), else the storage.
    var title: String? {
        if inbox == true, let path = source?.path, let folder = path.split(separator: "/").last, !folder.isEmpty {
            return String(folder)
        }

        return source?.name
    }
    /// What the result says still waits: only a done import that left files in the import folder (MatPhoto sends 0 for every other one).
    var stillWaiting: Int? { state == "done" ? waiting.flatMap { $0 > 0 ? $0 : nil } : nil }

    /// What becomes of the files when the import is cancelled in its review. Files uploaded in the web lie only with MatPhoto until they are imported: they go.
    var cancelText: String {
        if canSkip == false { return String(localized: "The uploaded files are deleted.") }
        if inbox == true { return String(localized: "The files stay under “Waiting for you”.") }
        // an older MatPhoto does not say where they lie
        return canSkip == nil ? String(localized: "Nothing has been imported yet.") : String(localized: "The files stay where they are.")
    }

    /// What becomes of the files where they lie now when they go into `library`, the one chosen in the review: a folder somebody still needs is empty after a
    /// move. Nil: there is nothing to say (files uploaded in the web), or only MatPhoto knows it.
    func whatHappens(into library: String?) -> String? {
        guard let storage = source?.storage else { return nil }
        if inbox == true { return String(localized: "The files are moved. What the library already has goes into the trash.") }
        let isSaved = library == nil || library == target?.library
        if isSaved ? inPlace ?? (storage == library) : storage == library {
            return String(localized: "The files are moved within the library. Empty folders go into the trash.")
        }

        // (as long as they stay in their library `move` says yes to everything: what it was asked for shows once the other one is saved)
        guard let move = source?.move, inPlace != true else { return nil }
        return move ? String(localized: "The files are moved.") : String(localized: "The files are copied.")
    }
}

struct ImportHistoryRow: Codable, Identifiable, Hashable, Sendable {
    let token: String
    let source: String?
    let state: String
    let total: Int
    let imported: Int
    let skipped: Int
    let failed: Int
    let createDate: String
    let finishedDate: String?

    var id: String { token }
}

/// What the person decided in the review: the target and, per group, its name, its action, into which album; the files with a fate of their own.
struct ImportDecision: Encodable, Sendable {
    struct Target: Encodable, Sendable {
        let library: String?
        let folder: String
        /// Nil: left out, it stays as it is (and an older MatPhoto knows no such thing).
        var yearFolders: Bool? = nil
    }

    struct Group: Encodable, Sendable {
        let id: String
        /// Nil: left out, MatPhoto keeps the name it has.
        let name: String?
        let include: Bool
        let existingAlbum: String?
        var fate: String?
        /// The album by its place, when only that is known.
        var place: Place? = nil

        struct Place: Encodable, Hashable, Sendable {
            let library: String
            let path: String
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(id, forKey: .id)
            try container.encodeIfPresent(name, forKey: .name)
            try container.encode(include, forKey: .include)
            // null = a new folder (the key is sent: left out it would keep the album chosen before)
            if let place {
                try container.encode(place, forKey: .existingAlbum)
            } else {
                try container.encode(existingAlbum, forKey: .existingAlbum)
            }
            try container.encodeIfPresent(fate, forKey: .fate)
        }

        enum CodingKeys: String, CodingKey { case id, name, include, existingAlbum, fate }
    }

    /// The fate of one file: `fate` null = as its group (the key is sent), `dismissed` true = taken out of "Clean up".
    struct Item: Encodable, Sendable {
        let id: String
        let fate: String?
        let dismissed: Bool?

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(id, forKey: .id)
            try container.encode(fate, forKey: .fate)
            try container.encodeIfPresent(dismissed, forKey: .dismissed)
        }

        enum CodingKeys: String, CodingKey { case id, fate, dismissed }
    }

    let target: Target
    let groups: [Group]
    let start: Bool
    var items: [Item]? = nil
    /// That of the review decided about (`ImportRun.version`): one changed since is refused (409 on `version`).
    var version: String? = nil

    /// The decision of the review as the person left it: every group with its fate, every file with a fate of its own or a rule. A name emptied is left
    /// out of a save (MatPhoto keeps its name; an empty one would refuse the whole save, also the one when the review is left); the start sends it, so
    /// MatPhoto names the album that needs one.
    static func of(groups: [ImportGroup], target: Target, start: Bool, version: String? = nil) -> ImportDecision {
        ImportDecision(target: target,
                       groups: groups.map { group in
                           let name = group.name.trimmingCharacters(in: .whitespaces)
                           let album = group.existingAlbum
                           let place = album.flatMap { $0.id.isEmpty ? Group.Place(library: $0.library ?? "", path: $0.path ?? "") : nil }
                           return .init(id: group.id, name: name.isEmpty && !start ? nil : name, include: group.include, existingAlbum: place == nil ? album?.id : nil,
                                        fate: group.fate, place: place)
                       },
                       start: start,
                       items: groups.flatMap(\.items).filter { $0.fate != nil || $0.rule != nil }.map { .init(id: $0.id, fate: $0.fate, dismissed: $0.rule?.dismissed) },
                       version: version)
    }

    /// Whether a review is as this decision left it: the save arrived, only its answer was lost.
    func isKept(in run: ImportRun) -> Bool {
        guard run.state == "review", run.groups.count == groups.count, (run.target?.folder ?? "") == target.folder,
              target.library == nil || run.target?.library == target.library, target.yearFolders == nil || run.target?.yearFolders == target.yearFolders else { return false }
        let kept = Dictionary(run.groups.map { ($0.id, $0) }) { first, _ in first }
        let files = Dictionary(run.groups.flatMap(\.items).map { ($0.id, $0) }) { first, _ in first }
        return groups.allSatisfy { group in
            guard let there = kept[group.id], there.include == group.include, group.name == nil || group.name == there.name,
                  group.fate == nil || group.fate == there.fate else { return false }
            guard group.existingAlbum != nil || group.place != nil else { return there.existingAlbum == nil }
            return there.existingAlbum?.isSame(group.existingAlbum ?? "", library: group.place?.library, path: group.place?.path) == true
        } && (items ?? []).allSatisfy { item in
            files[item.id].map { $0.fate == item.fate && (item.dismissed == nil || $0.rule?.dismissed == item.dismissed) } ?? false
        }
    }
}

/// Files of a review into another group (`group`), or into a new group of their own (`group` null; `name` nil: MatPhoto's suggestion).
struct ImportMove: Encodable, Sendable {
    let items: [String]
    let group: String?
    let name: String?
    var version: String? = nil

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(items, forKey: .items)
        // null = a new group (the key is sent)
        try container.encode(group, forKey: .group)
        try container.encodeIfPresent(name, forKey: .name)
        try container.encodeIfPresent(version, forKey: .version)
    }

    enum CodingKeys: String, CodingKey { case items, group, name, version }
}

/// Every file of one group of a review into another; the group is gone then.
struct ImportMerge: Encodable, Sendable {
    let group: String
    let into: String
    var version: String? = nil
}

extension PhotoAPI {
    // MARK: explore

    /// Explore; `all`: every place, country and camera, not only the 48 or 24 with the most photos (a MatPhoto of before 8.12.2026 ignores it).
    func explore(all: Bool = false) async throws -> ExploreModel {
        try await client.get("explore", query: all ? [URLQueryItem(name: "all", value: "true")] : [])
    }

    func exploreMedia(_ scope: String) async throws -> [MediaRef] {
        try await client.get("explore/media", query: [URLQueryItem(name: "scope", value: scope)])
    }

    // MARK: people

    /// The people – `hidden`: also those somebody has hidden (`Person.hidden` says which).
    func people(hidden: Bool = false) async throws -> [Person] {
        try await client.get("people", query: hidden ? [URLQueryItem(name: "hidden", value: "true")] : [])
    }

    func personMedia(_ id: String) async throws -> [MediaRef] {
        try await client.get("people/\(id)/media")
    }

    func renamePerson(_ id: String, name: String?, hidden: Bool? = nil) async throws -> Person {
        struct Body: Encodable { let name: String?; let hidden: Bool? }
        return try await client.put("people/\(id)", body: Body(name: name, hidden: hidden))
    }

    func facePicture(_ faceId: String) -> URLRequest {
        var request = URLRequest(url: client.url("faces/\(faceId)/picture"))
        client.authorize(&request)
        return request
    }

    func faces(_ library: String, _ media: String) async throws -> [PhotoFace] {
        try await client.get("libraries/\(library)/media/\(media)/people")
    }

    func nameFace(_ faceId: String, name: String) async throws -> [PhotoFace] {
        try await client.put("faces/\(faceId)/person", body: ["name": name])
    }

    func ignoreFace(_ faceId: String) async throws {
        try await client.call("faces/\(faceId)/ignore", method: "POST", body: [String: String]())
    }

    // MARK: import

    func importSources() async throws -> ImportSources {
        try await client.get("import/sources")
    }

    func importFolders(_ storage: String, path: String) async throws -> [ImportFolder] {
        try await client.get("import/sources/\(storage)/folders", query: [URLQueryItem(name: "path", value: path)])
    }

    func startImport(storage: String, path: String, move: Bool) async throws -> String {
        struct Body: Encodable { let storage: String; let path: String; let move: Bool }
        struct Answer: Decodable { let token: String }
        let answer: Answer = try await client.post("import", body: Body(storage: storage, path: path, move: move))
        return answer.token
    }

    func importRun(_ token: String) async throws -> ImportRun {
        try await client.get("import/\(token)")
    }

    func importThumb(_ token: String, _ item: String) -> URLRequest {
        var request = URLRequest(url: client.url("import/\(token)/items/\(item)/thumb"))
        client.authorize(&request)
        return request
    }

    /// The preview of a file of the review (404 when there is none, and from an older MatPhoto).
    func importPreview(_ token: String, _ item: String) -> URLRequest {
        var request = URLRequest(url: client.url("import/\(token)/items/\(item)/preview"))
        client.authorize(&request)
        return request
    }

    func decide(_ token: String, _ decision: ImportDecision) async throws -> ImportRun {
        try await client.post("import/\(token)/decide", body: decision)
    }

    /// Files into another group or a new one; the answer is the whole review (404 from an older MatPhoto).
    func moveImportItems(_ token: String, _ move: ImportMove) async throws -> ImportRun {
        try await client.post("import/\(token)/move", body: move)
    }

    /// A group into another; the answer is the whole review (404 from an older MatPhoto).
    func mergeImportGroups(_ token: String, _ merge: ImportMerge) async throws -> ImportRun {
        try await client.post("import/\(token)/merge", body: merge)
    }

    func cancelImport(_ token: String) async throws {
        try await client.call("import/\(token)/cancel", method: "POST", body: [String: String]())
    }

    func importHistory() async throws -> [ImportHistoryRow] {
        try await client.get("import/history")
    }

    // MARK: the import rules (MatPhoto `docs/INBOX-RULES.md`, step 3)

    func inboxRules(_ library: String) async throws -> InboxRuleSet {
        try await client.get("libraries/\(library)/inbox-rules")
    }

    /// Saves the rules of a library; nil = back to MatPhoto's default.
    /// Switches the image model of a library on or off (step 4; an Editor of it).
    func setImageModel(_ library: String, _ on: Bool) async throws -> InboxRuleSet {
        try await client.put("libraries/\(library)/inbox-rules", body: ["imageModel": on])
    }

    func saveInboxRules(_ library: String, _ rules: [InboxRule]?) async throws -> InboxRuleSet {
        struct Body: Encodable {
            let rules: [InboxRule]?

            func encode(to encoder: Encoder) throws {
                var container = encoder.container(keyedBy: CodingKeys.self)
                try container.encode(rules, forKey: .rules) // null is sent: the default
            }

            enum CodingKeys: String, CodingKey { case rules }
        }

        return try await client.put("libraries/\(library)/inbox-rules", body: Body(rules: rules))
    }
}
