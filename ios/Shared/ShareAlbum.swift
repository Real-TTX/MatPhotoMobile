import Foundation

/// The album "Save to MatPhoto" of the share sheet puts photos into: the one typed there, kept for the next time.
enum ShareAlbum {
    private static let key = "share.album"

    /// The album typed last. Nil when it names none (an earlier version also kept a field left empty).
    static func last(in defaults: UserDefaults = AppGroup.defaults) -> String? {
        defaults.string(forKey: key).flatMap { AlbumPath.named($0).isEmpty ? nil : $0 }
    }

    static func remember(_ typed: String, in defaults: UserDefaults = AppGroup.defaults) {
        if AlbumPath.named(typed).isEmpty {
            defaults.removeObject(forKey: key)
        } else {
            defaults.set(typed, forKey: key)
        }
    }

    /// Where the photos go in a library: a name MatPhoto takes (it refuses "Christmas 24.12." only after the whole file has arrived), spelt like the album that
    /// is there (an upload goes to the letter where it is told, and made "summer" beside "Summer"), or `other` when nothing was typed.
    static func path(_ typed: String, or other: String, in library: String, of api: PhotoAPI) async throws -> String {
        let albums = try await api.albums(library)
        return AlbumPath.spelled(AlbumPath.named(typed, or: other), like: albums.map(\.path))
    }
}
