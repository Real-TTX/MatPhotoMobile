import Foundation

/// The rules of the inbox of a library as MatPhoto answers them (`GET libraries/{id}/inbox-rules`, MatPhoto `docs/APP-API.md`): `custom` false = the
/// library has none of its own (MatPhoto's default is answered), `canChange`: this account may save them.
struct InboxRuleSet: Decodable, Sendable {
    let rules: [InboxRule]
    let custom: Bool
    let canChange: Bool
    /// The image model of the library (step 4; nil from an older MatPhoto).
    let imageModel: ImageModelState?
}

/// The image model of a library on the server: switched on, its files there, how many photos it has looked at.
struct ImageModelState: Decodable, Sendable, Equatable {
    let enabled: Bool
    let available: Bool
    let done: Int
    let total: Int
}

/// One rule of the inbox (MatPhoto `docs/INBOX-RULES.md`, step 3 – the same JSON as ThixPhoto's `.thixphoto/inbox-rules.json`): when every condition it names
/// fits (a list when one of its entries fits), `then` (`suggest`, `reject`, `discard`). The first enabled rule that fits a file wins.
struct InboxRule: Codable, Identifiable, Hashable, Sendable {
    struct When: Codable, Hashable, Sendable {
        var kinds: [String] = []
        var sources: [String] = []
        var cameras: [String] = []
        var aspects: [String] = []
        var from: String?
        var to: String?
        /// Step 4: words of what the picture shows, and "like the photos you rejected" (`loose`, `normal`, `strict`).
        var contents: [String] = []
        var similar: String?

        init() {}

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            kinds = try container.decodeIfPresent([String].self, forKey: .kinds) ?? []
            sources = try container.decodeIfPresent([String].self, forKey: .sources) ?? []
            cameras = try container.decodeIfPresent([String].self, forKey: .cameras) ?? []
            aspects = try container.decodeIfPresent([String].self, forKey: .aspects) ?? []
            from = try container.decodeIfPresent(String.self, forKey: .from)
            to = try container.decodeIfPresent(String.self, forKey: .to)
            contents = try container.decodeIfPresent([String].self, forKey: .contents) ?? []
            similar = try container.decodeIfPresent(String.self, forKey: .similar)
        }

        /// Only the conditions the rule has (as MatPhoto writes them).
        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            if !kinds.isEmpty { try container.encode(kinds, forKey: .kinds) }
            if !sources.isEmpty { try container.encode(sources, forKey: .sources) }
            if !cameras.isEmpty { try container.encode(cameras, forKey: .cameras) }
            if !aspects.isEmpty { try container.encode(aspects, forKey: .aspects) }
            try container.encodeIfPresent(from, forKey: .from)
            try container.encodeIfPresent(to, forKey: .to)
            if !contents.isEmpty { try container.encode(contents, forKey: .contents) }
            try container.encodeIfPresent(similar, forKey: .similar)
        }

        var isEmpty: Bool { kinds.isEmpty && sources.isEmpty && cameras.isEmpty && aspects.isEmpty && from == nil && to == nil && contents.isEmpty && similar == nil }

        /// The rule asks the image model of the library.
        var needsImageModel: Bool { similar != nil || !contents.isEmpty }

        enum CodingKeys: String, CodingKey { case kinds, sources, cameras, aspects, from, to, contents, similar }
    }

    /// Only on this device, for the lists of SwiftUI (never sent).
    var id = UUID()
    var name = ""
    var enabled = true
    var when = When()
    var then = "suggest"

    init(kinds: [String] = [], then: String = "suggest") {
        when.kinds = kinds
        self.then = then
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        when = try container.decodeIfPresent(When.self, forKey: .when) ?? When()
        then = try container.decodeIfPresent(String.self, forKey: .then) ?? "suggest"
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name.trimmingCharacters(in: .whitespaces), forKey: .name)
        try container.encode(enabled, forKey: .enabled)
        try container.encode(when, forKey: .when)
        try container.encode(then, forKey: .then)
    }

    enum CodingKeys: String, CodingKey { case name, enabled, when, then }

    /// MatPhoto's type kinds (those of Explore).
    static let kinds = ["videos", "screenshots", "selfies", "panoramas", "live", "animated", "raw", "nodate", "noplace"]

    static let aspects = ["square", "portrait", "landscape", "tall", "wide"]

    static let actions = ["suggest", "reject", "discard"]

    static let similarKinds = ["loose", "normal", "strict"]

    static func similarName(_ similar: String) -> String {
        switch similar {
        case "loose": String(localized: "Loose (roughly alike)")
        case "strict": String(localized: "Strict (almost the same)")
        default: String(localized: "Normal")
        }
    }

    static func kindName(_ kind: String) -> String {
        switch kind {
        case "videos": String(localized: "Videos")
        case "screenshots": String(localized: "Screenshots")
        case "selfies": String(localized: "Selfies")
        case "panoramas": String(localized: "Panoramas")
        case "live": String(localized: "Live Photos")
        case "animated": String(localized: "Animations")
        case "raw": String(localized: "RAW photos")
        case "nodate": String(localized: "Without a date")
        default: String(localized: "Without a place")
        }
    }

    static func aspectName(_ aspect: String) -> String {
        switch aspect {
        case "square": String(localized: "Square")
        case "portrait": String(localized: "Portrait")
        case "landscape": String(localized: "Landscape")
        case "tall": String(localized: "Very tall (1:2 and taller)")
        default: String(localized: "Very wide (2:1 and wider)")
        }
    }

    static func actionName(_ action: String) -> String {
        switch action {
        case "reject": String(localized: "Reject (imported, not in the memories)")
        case "discard": String(localized: "Discard (into the trash, never again)")
        default: String(localized: "Suggest (into “Tidy up?”)")
        }
    }

    /// The words of the rule in a list: its name, else its conditions.
    var summary: String {
        if !name.trimmingCharacters(in: .whitespaces).isEmpty { return name }
        var parts: [String] = []
        if !when.kinds.isEmpty { parts.append(when.kinds.map(Self.kindName).joined(separator: " / ")) }
        if !when.sources.isEmpty { parts.append(String(localized: "from “\(when.sources.joined(separator: " / "))”")) }
        if !when.cameras.isEmpty { parts.append(String(localized: "camera \(when.cameras.joined(separator: " / "))")) }
        if !when.aspects.isEmpty { parts.append(when.aspects.map(Self.aspectName).joined(separator: " / ")) }
        if when.similar != nil { parts.append(String(localized: "like rejected photos")) }
        if !when.contents.isEmpty { parts.append(when.contents.joined(separator: " / ")) }
        if when.from != nil || when.to != nil { parts.append([when.from, when.to].map { $0 ?? "…" }.joined(separator: " – ")) }
        return parts.isEmpty ? String(localized: "No condition") : parts.joined(separator: " · ")
    }

    /// Words separated by commas (the fields Source and Camera).
    static func words(_ text: String) -> [String] {
        var seen = Set<String>()
        return text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }
}
