import Foundation

/// The development of a photo in MatPhoto (its XMP sidecar): every value by its name on the wire. The app knows the few of "Improve" and keeps the others as they
/// came, so it never takes away what MatPhoto Desktop or Lightroom set.
struct Development: Codable, Hashable, Sendable {
    private(set) var values: [String: JSONValue]

    /// The turn and the crop: no look and no "Reset" touches them.
    static let geometry: Set<String> = ["rotation", "flipHorizontal", "angle", "cropLeft", "cropTop", "cropRight", "cropBottom"]

    init(_ values: [String: JSONValue] = [:]) {
        self.values = values
    }

    init(from decoder: Decoder) throws {
        values = try decoder.singleValueContainer().decode([String: JSONValue].self)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(values)
    }

    /// The value of a slider (0 when there is none).
    subscript(_ field: String) -> Double {
        get {
            if case .number(let value) = values[field] { value } else { 0 }
        }
        set { values[field] = .number(newValue) }
    }

    /// The tone without the turn and the crop: only what does something.
    var tone: [String: JSONValue] {
        values.filter { !Self.geometry.contains($0.key) && !Self.isIdle($0.key, $0.value) }
    }

    /// Lightroom writes a colour noise reduction of 25 beside every RAW: up to there it draws nothing and is no tone.
    private static func isIdle(_ field: String, _ value: JSONValue?) -> Bool {
        switch value {
        case .number(let number): number == 0 || (field == "colorNoiseReduction" && number <= 25)
        case .bool(let on): !on
        case .string, .array, .object, .null, nil: true
        }
    }

    /// Puts a look on: it replaces the tone as a whole, the turn and the crop stay.
    mutating func wear(_ look: Development) {
        for field in Set(values.keys).union(look.values.keys) where !Self.geometry.contains(field) {
            let (value, other) = (values[field], look.values[field])
            if Self.isIdle(field, value) && Self.isIdle(field, other) { continue }
            if case .bool = value {
                values[field] = other ?? .bool(false)
            } else {
                values[field] = other ?? .number(0)
            }
        }
    }

    /// What is another value than in the development it began with: only that is saved.
    func changes(since other: Development) -> [String: JSONValue] {
        values.filter { other.values[$0.key] != $0.value }
    }

    /// The tone as the address of a draft names it; nil: none.
    var toneText: String? {
        let tone = tone
        guard !tone.isEmpty else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(tone)).flatMap { String(data: $0, encoding: .utf8) }
    }
}

/// A look of MatPhoto: a name for a set of values.
struct PhotoLook: Decodable, Identifiable, Hashable, Sendable {
    let key: String
    let name: String
    let develop: Development

    var id: String { key }

    /// The photo without a tone.
    static let original = PhotoLook(key: "original", name: "Original", develop: Development())

    /// In the language of this iPhone; the name of the server for one the app does not know.
    var title: String {
        switch key {
        case "original": String(localized: "Original")
        case "auto": String(localized: "Auto")
        case "crisp": String(localized: "Crisp and vivid")
        case "dramatic-sky": String(localized: "Dramatic sky")
        case "golden-hour": String(localized: "Golden hour")
        case "clear-view": String(localized: "Clear view")
        case "cinema": String(localized: "Cinema")
        case "bw-classic": String(localized: "Classic")
        default: name
        }
    }
}

/// What "Improve" starts with.
struct PhotoTone: Decodable, Sendable {
    let develop: Development
    let looks: [PhotoLook]
}

/// A slider of "Improve", in the order of MatPhoto and MatPhoto Desktop.
struct ToneSlider: Identifiable, Sendable {
    let field: String
    let title: String
    let range: ClosedRange<Double>
    /// The first of a group: a line above it.
    var startsGroup = false

    var id: String { field }

    private var isExposure: Bool { field == "exposure" }

    static var all: [ToneSlider] {
        [
            ToneSlider(field: "enhance", title: String(localized: "Enhance"), range: 0...100),
            ToneSlider(field: "sky", title: String(localized: "Sky"), range: 0...100, startsGroup: true),
            ToneSlider(field: "goldenHour", title: String(localized: "Golden hour"), range: 0...100),
            ToneSlider(field: "dehaze", title: String(localized: "Dehaze"), range: -100...100),
            ToneSlider(field: "foliage", title: String(localized: "Foliage"), range: 0...100),
            ToneSlider(field: "exposure", title: String(localized: "Exposure"), range: -5...5, startsGroup: true),
            ToneSlider(field: "vignette", title: String(localized: "Vignette"), range: -100...100),
        ]
    }

    /// The value where a finger left the slider: whole numbers, the exposure in steps of 0.05.
    func rounded(_ value: Double) -> Double {
        let steps = isExposure ? 20.0 : 1
        let rounded = (min(max(value, range.lowerBound), range.upperBound) * steps).rounded() / steps
        return rounded == 0 ? 0 : rounded
    }

    /// "70", "+12", "+0,35".
    func text(_ value: Double) -> String {
        let number = value.formatted(.number.precision(.fractionLength(isExposure ? 2 : 0)).grouping(.never))
        return value > 0 && range.lowerBound < 0 ? "+" + number : number
    }
}

extension PhotoAPI {
    /// The development of a photo and the looks (an Editor of a library with `canDevelop`).
    func tone(_ library: String, _ media: String) async throws -> PhotoTone {
        try await client.get("libraries/\(library)/media/\(media)/develop")
    }

    /// The photo with a tone somebody tries, at most `edge` pixels: MatPhoto makes it from its preview and stores nothing.
    func draft(_ library: String, _ media: String, _ develop: Development, edge: Int) -> URLRequest {
        var query = [URLQueryItem(name: "edge", value: String(edge))]
        if let tone = develop.toneText {
            query.append(URLQueryItem(name: "s", value: tone))
        }

        var request = client.request("libraries/\(library)/media/\(media)/draft", query: query)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        return request
    }

    /// Changes values of the development; every other one stays. Answered when MatPhoto has the pictures of the new one.
    func develop(_ library: String, _ media: String, _ changes: [String: JSONValue]) async throws -> Media {
        try await client.put("libraries/\(library)/media/\(media)/develop", body: changes)
    }
}
