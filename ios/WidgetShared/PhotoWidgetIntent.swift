import AppIntents
import Foundation

// The configuration of the photo widget – compiled into the widgets and into the app (the app reads which albums the widgets on the home screen show and
// prepares their pictures: `WidgetCenter.currentConfigurations`).

/// What the photo widget shows.
enum PhotoSource: String, AppEnum {
    case random
    case favorites
    case album

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Photos"
    static let caseDisplayRepresentations: [PhotoSource: DisplayRepresentation] = [
        .random: DisplayRepresentation(title: "By chance", image: .init(systemName: "shuffle")),
        .favorites: DisplayRepresentation(title: "Favorites", image: .init(systemName: "heart")),
        .album: DisplayRepresentation(title: "An album", image: .init(systemName: "rectangle.stack")),
    ]
}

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
        return identifiers.map { id in
            albums.first { $0.id == id } ?? AlbumEntity(id: id, name: id.split(separator: "/").last.map(String.init) ?? id, detail: "")
        }
    }

    func entities(matching string: String) async throws -> [AlbumEntity] {
        albums.filter { $0.name.localizedCaseInsensitiveContains(string) || $0.detail.localizedCaseInsensitiveContains(string) }
    }

    func suggestedEntities() async throws -> [AlbumEntity] {
        albums
    }
}

struct PhotoWidgetIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Photo"
    static let description = IntentDescription("A photo of your MatPhoto: by chance, one of your favorites or of an album.")

    @Parameter(title: "Show", default: .random)
    var source: PhotoSource

    @Parameter(title: "Album")
    var album: AlbumEntity?

    init() {}

    init(source: PhotoSource, album: AlbumEntity? = nil) {
        self.source = source
        self.album = album
    }

    static var parameterSummary: some ParameterSummary {
        When(\.$source, .equalTo, .album) {
            Summary {
                \.$source
                \.$album
            }
        } otherwise: {
            Summary {
                \.$source
            }
        }
    }
}
