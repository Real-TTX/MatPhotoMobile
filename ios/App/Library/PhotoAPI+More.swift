import Foundation
import MatKit

// The parts of MatPhoto's API for apps the iOS app added (MatPhoto docs/APP-API.md, "MatPhoto for iOS"): explore, people, the smart import. A MatPhoto without them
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

// MARK: - the smart import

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
    /// Its own fate (`import`, `reject`, `discard`) or nil: as its group (MatPhoto `docs/INBOX-RULES.md`, step 3; nil from an older MatPhoto).
    var fate: String?
    /// The rule of the inbox that fits it: the file is in "Tidy up?" unless dismissed.
    var rule: ImportRule?

    var isCleanup: Bool { rule.map { !$0.dismissed } ?? false }
}

/// Why a file is in "Tidy up?": the words of the rule, what it does (`suggest`, `reject`, `discard`), whether the person took it back out.
struct ImportRule: Codable, Hashable, Sendable {
    let reason: String
    let then: String
    var dismissed: Bool
}

struct ImportAlbumRef: Codable, Hashable, Sendable {
    let id: String
    let library: String?
    let path: String?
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
    /// What becomes of its files: `import`, `reject`, `discard` (nil from an older MatPhoto: import); `include` false = left out.
    var fate: String?

    /// What becomes of a file of this group: its own fate, else the group's; a file of a group left out only with a fate of its own `discard`.
    func fate(of item: ImportItem) -> String? {
        if item.fate == "discard" { return "discard" }
        guard include else { return nil }
        return item.fate ?? fate ?? "import"
    }
}

struct ImportAlbumChoice: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let library: String?
    let path: String?
    let name: String
    let startDate: String?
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
    /// The ids of the files of "Tidy up?"; the files the run rejected and discarded (nil from an older MatPhoto).
    let cleanup: [String]?
    let rejected: Int?
    let discarded: Int?

    var isWorking: Bool { state == "collecting" || state == "analyzing" || state == "importing" }
    var isFinished: Bool { state == "done" || state == "failed" || state == "cancelled" }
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

/// What the person decided on the review: the target and, per group, its name, whether it goes, into which album.
struct ImportDecision: Encodable, Sendable {
    struct Target: Encodable, Sendable {
        let library: String?
        let folder: String
    }

    struct Group: Encodable, Sendable {
        let id: String
        let name: String
        let include: Bool
        let existingAlbum: String?
        var fate: String?

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(id, forKey: .id)
            try container.encode(name, forKey: .name)
            try container.encode(include, forKey: .include)
            // null = a new folder (the key is sent: left out it would keep the album chosen before)
            try container.encode(existingAlbum, forKey: .existingAlbum)
            try container.encodeIfPresent(fate, forKey: .fate)
        }

        enum CodingKeys: String, CodingKey { case id, name, include, existingAlbum, fate }
    }

    /// The fate of one file: `fate` null = as its group (the key is sent), `dismissed` true = taken out of "Tidy up?".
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

    /// The decision of the review as the person left it: every group with its fate, every file with a fate of its own or a rule.
    static func of(groups: [ImportGroup], target: Target, start: Bool) -> ImportDecision {
        ImportDecision(target: target,
                       groups: groups.map { .init(id: $0.id, name: $0.name.trimmingCharacters(in: .whitespaces), include: $0.include, existingAlbum: $0.existingAlbum?.id,
                                                  fate: $0.fate) },
                       start: start,
                       items: groups.flatMap(\.items).filter { $0.fate != nil || $0.rule != nil }.map { .init(id: $0.id, fate: $0.fate, dismissed: $0.rule?.dismissed) })
    }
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

    func people() async throws -> [Person] {
        try await client.get("people")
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

    func decide(_ token: String, _ decision: ImportDecision) async throws -> ImportRun {
        try await client.post("import/\(token)/decide", body: decision)
    }

    func cancelImport(_ token: String) async throws {
        try await client.call("import/\(token)/cancel", method: "POST", body: [String: String]())
    }

    func importHistory() async throws -> [ImportHistoryRow] {
        try await client.get("import/history")
    }

    // MARK: the rules of the inbox (MatPhoto `docs/INBOX-RULES.md`, step 3)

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
