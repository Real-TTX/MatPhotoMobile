import AppIntents
import Foundation

// The configuration of the photo widget – compiled into the widgets and into the app (the app reads what the widgets on the home screen show and
// prepares their photos: `WidgetCenter.getCurrentConfigurations`). What can be chosen comes from the feed the app writes (people, albums, keywords,
// lists of the MatPhoto shown).

/// What the photo widget shows.
enum PhotoSource: String, AppEnum {
    case random
    case favorites
    /// People, albums, keywords and lists – any of them, several at once.
    case chosen
    /// One album (the widgets of before 10.12.2026; "People, albums and more" takes several).
    case album

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Photos"
    static let caseDisplayRepresentations: [PhotoSource: DisplayRepresentation] = [
        .random: DisplayRepresentation(title: "By chance", image: .init(systemName: "shuffle")),
        .favorites: DisplayRepresentation(title: "Favorites", image: .init(systemName: "heart")),
        .chosen: DisplayRepresentation(title: "People, albums and more", image: .init(systemName: "person.2.crop.square.stack")),
        .album: DisplayRepresentation(title: "An album", image: .init(systemName: "rectangle.stack")),
    ]
}

/// Which of the photos chosen the widget turns through.
enum PhotoPick: String, AppEnum {
    case byChance
    case newest

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Which photos"
    static let caseDisplayRepresentations: [PhotoPick: DisplayRepresentation] = [
        .byChance: DisplayRepresentation(title: "Any of them"),
        .newest: DisplayRepresentation(title: "The newest"),
    ]

    var pick: PhotoSelection.Pick {
        switch self {
        case .byChance: .byChance
        case .newest: .newest
        }
    }
}

/// How often the widget shows another photo. WidgetKit draws a timeline of a few entries ahead (`PhotoTimeline.entries`); every quarter of an hour the
/// widget asks for a new timeline every hour and a half – some 16 times a day, within what WidgetKit allows a widget.
enum PhotoInterval: String, AppEnum {
    case quarterHour
    case halfHour
    case hour
    case threeHours
    case day

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "New photo"
    static let caseDisplayRepresentations: [PhotoInterval: DisplayRepresentation] = [
        .quarterHour: DisplayRepresentation(title: "Every 15 minutes"),
        .halfHour: DisplayRepresentation(title: "Every 30 minutes"),
        .hour: DisplayRepresentation(title: "Every hour"),
        .threeHours: DisplayRepresentation(title: "Every 3 hours"),
        .day: DisplayRepresentation(title: "Once a day"),
    ]

    var minutes: Int {
        switch self {
        case .quarterHour: 15
        case .halfHour: 30
        case .hour: 60
        case .threeHours: 180
        case .day: 1440
        }
    }
}

// MARK: - entities

/// An album of the MatPhoto the app shows (from the feed of the widgets).
struct AlbumEntity: AppEntity, Identifiable, Hashable {
    /// `<library>/<path>`
    let id: String
    let name: String
    let detail: String

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Album"
    static let defaultQuery = AlbumQuery()

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: detail.isEmpty ? nil : "\(detail)")
    }

    init(id: String, name: String, detail: String) {
        self.id = id
        self.name = name
        self.detail = detail
    }

    init(_ album: WidgetAlbum) {
        let parent = album.path.split(separator: "/").dropLast().joined(separator: " › ")
        let detail = [album.libraryName ?? "", parent].filter { !$0.isEmpty }.joined(separator: " · ")
        self.init(id: album.id, name: album.name, detail: detail)
    }
}

struct AlbumQuery: EntityStringQuery {
    private var albums: [AlbumEntity] {
        (WidgetStore.feed()?.albums ?? []).map(AlbumEntity.init)
    }

    func entities(for identifiers: [AlbumEntity.ID]) async throws -> [AlbumEntity] {
        let albums = albums
        // an album gone (renamed, deleted, another MatPhoto shown) keeps its name in the configuration: the widget says it is not there
        return identifiers.map { id in albums.first { $0.id == id } ?? AlbumEntity(id: id, name: Self.name(of: id), detail: "") }
    }

    /// The name of an album by its id, `<library>/<path>`. (Without a path, the photos at the top of a library, only the feed knows what it is called.)
    static func name(of id: String) -> String {
        let parts = id.split(separator: "/")
        return parts.count > 1 ? parts.last.map(String.init) ?? id : String(localized: "Album")
    }

    func entities(matching string: String) async throws -> [AlbumEntity] {
        albums.filter { $0.name.localizedCaseInsensitiveContains(string) || $0.detail.localizedCaseInsensitiveContains(string) }
    }

    func suggestedEntities() async throws -> [AlbumEntity] {
        albums
    }
}

/// A named person of the MatPhoto the app shows.
struct PersonEntity: AppEntity, Identifiable, Hashable {
    let id: String
    let name: String
    let count: Int

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Person"
    static let defaultQuery = PersonQuery()

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name.isEmpty ? String(localized: "A person") : name)", subtitle: count > 0 ? "\(count) photos" : nil,
                              image: .init(systemName: "person.crop.circle"))
    }
}

struct PersonQuery: EntityStringQuery {
    private var people: [PersonEntity] {
        (WidgetStore.feed()?.people ?? []).map { PersonEntity(id: $0.id, name: $0.name, count: $0.count) }
    }

    func entities(for identifiers: [PersonEntity.ID]) async throws -> [PersonEntity] {
        let people = people
        // one the feed has not (yet) – an older MatPhoto, the first start – stays chosen, without its name
        return identifiers.map { id in people.first { $0.id == id } ?? PersonEntity(id: id, name: "", count: 0) }
    }

    func entities(matching string: String) async throws -> [PersonEntity] {
        people.filter { $0.name.localizedCaseInsensitiveContains(string) }
    }

    func suggestedEntities() async throws -> [PersonEntity] {
        people
    }
}

/// A keyword of the photos (the marks).
struct KeywordEntity: AppEntity, Identifiable, Hashable {
    /// The keyword itself.
    let id: String
    let count: Int

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Keyword"
    static let defaultQuery = KeywordQuery()

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(id)", subtitle: count > 0 ? "\(count) photos" : nil, image: .init(systemName: "tag"))
    }
}

struct KeywordQuery: EntityStringQuery {
    private var keywords: [KeywordEntity] {
        (WidgetStore.feed()?.keywords ?? []).map { KeywordEntity(id: $0.name, count: $0.count) }
    }

    func entities(for identifiers: [KeywordEntity.ID]) async throws -> [KeywordEntity] {
        let keywords = keywords
        // a keyword no photo has any more stays chosen (it may come back)
        return identifiers.map { id in keywords.first { $0.id.lowercased() == id.lowercased() } ?? KeywordEntity(id: id, count: 0) }
    }

    func entities(matching string: String) async throws -> [KeywordEntity] {
        keywords.filter { $0.id.localizedCaseInsensitiveContains(string) }
    }

    func suggestedEntities() async throws -> [KeywordEntity] {
        keywords
    }
}

/// A list of MatPhoto (a plain one or a smart one – a filter of MatPhoto: stars, a label, a camera …).
struct PhotoListEntity: AppEntity, Identifiable, Hashable {
    /// `<library>/<list id>`
    let id: String
    let name: String
    let detail: String

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "List"
    static let defaultQuery = PhotoListQuery()

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: detail.isEmpty ? nil : "\(detail)", image: .init(systemName: "list.bullet.rectangle"))
    }

    init(id: String, name: String, detail: String) {
        self.id = id
        self.name = name
        self.detail = detail
    }

    init(_ list: WidgetList) {
        let kind = list.smart ? String(localized: "Smart list") : ""
        let detail = [list.libraryName ?? "", kind].filter { !$0.isEmpty }.joined(separator: " · ")
        self.init(id: list.id, name: list.name, detail: detail)
    }
}

struct PhotoListQuery: EntityStringQuery {
    private var lists: [PhotoListEntity] {
        (WidgetStore.feed()?.lists ?? []).map(PhotoListEntity.init)
    }

    func entities(for identifiers: [PhotoListEntity.ID]) async throws -> [PhotoListEntity] {
        let lists = lists
        return identifiers.map { id in lists.first { $0.id == id } ?? PhotoListEntity(id: id, name: "", detail: "") }
    }

    func entities(matching string: String) async throws -> [PhotoListEntity] {
        lists.filter { $0.name.localizedCaseInsensitiveContains(string) }
    }

    func suggestedEntities() async throws -> [PhotoListEntity] {
        lists
    }
}

// MARK: - the intent

struct PhotoWidgetIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Photo"
    static let description = IntentDescription("A photo from your library: by chance, your favorites, or of the people, albums, keywords and lists you choose.")

    @Parameter(title: "Show", default: .random)
    var source: PhotoSource

    @Parameter(title: "Album")
    var album: AlbumEntity?

    @Parameter(title: "People")
    var people: [PersonEntity]?

    @Parameter(title: "All of them on one photo", default: false)
    var peopleTogether: Bool

    @Parameter(title: "Albums")
    var albums: [AlbumEntity]?

    @Parameter(title: "Keywords")
    var keywords: [KeywordEntity]?

    @Parameter(title: "Lists")
    var lists: [PhotoListEntity]?

    @Parameter(title: "Only favorites", default: false)
    var favoritesOnly: Bool

    @Parameter(title: "Which photos", default: .byChance)
    var pick: PhotoPick

    @Parameter(title: "New photo", default: .hour)
    var interval: PhotoInterval

    init() {}

    init(source: PhotoSource, album: AlbumEntity? = nil, interval: PhotoInterval = .hour) {
        self.source = source
        self.album = album
        self.interval = interval
    }

    /// What a widget with "People, albums and more" shows – the app makes its photos, the widget finds them by it.
    var selection: PhotoSelection {
        PhotoSelection(people: (people ?? []).map(\.id), albums: (albums ?? []).map(\.id), keywords: (keywords ?? []).map(\.id),
                       lists: (lists ?? []).map(\.id), peopleTogether: peopleTogether, favoritesOnly: favoritesOnly, pick: pick.pick)
    }

    /// The names of what was chosen, for the caption of the photo (the people first).
    var chosenNames: [String] {
        var seen: Set<String> = []
        // one chosen twice (the dialog lets an entry be added again) is named once
        return ((people ?? []).map(\.name) + (albums ?? []).map(\.name) + (keywords ?? []).map(\.id) + (lists ?? []).map(\.name))
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    static var parameterSummary: some ParameterSummary {
        Switch(\.$source) {
            Case(.chosen) {
                Summary {
                    \.$source
                    \.$people
                    \.$peopleTogether
                    \.$albums
                    \.$keywords
                    \.$lists
                    \.$favoritesOnly
                    \.$pick
                    \.$interval
                }
            }
            Case(.album) {
                Summary {
                    \.$source
                    \.$album
                    \.$interval
                }
            }
            DefaultCase {
                Summary {
                    \.$source
                    \.$interval
                }
            }
        }
    }
}
