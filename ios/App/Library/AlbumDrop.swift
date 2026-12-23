import Foundation
import UniformTypeIdentifiers

/// Photos dragged onto an album inside the app: only their ids travel, no other app sees them.
enum AlbumDrop {
    static let type = UTType(exportedAs: "info.schmoldt.matphoto.photos")

    static func register(_ ids: Set<String>, in provider: NSItemProvider) {
        provider.registerDataRepresentation(forTypeIdentifier: type.identifier, visibility: .ownProcess) { done in
            done(try? JSONEncoder().encode(ids.sorted()), nil)
            return nil
        }
    }

    static func ids(_ providers: [NSItemProvider]) async -> [String] {
        var ids: [String] = []
        for provider in providers where provider.hasItemConformingToTypeIdentifier(type.identifier) {
            let data = await withCheckedContinuation { (continuation: CheckedContinuation<Data?, Never>) in
                _ = provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, _ in continuation.resume(returning: data) }
            }
            ids += data.flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []
        }

        return ids
    }

    /// The photos that go into the album: those of its library that do not lie in it.
    static func photos(_ ids: [String], into album: AlbumEntry, of known: [String: PhotoItem]) -> [PhotoItem] {
        var taken: Set<String> = []
        return ids.compactMap { known[$0] }.filter { $0.library == album.library && $0.media.albumPath != album.path && taken.insert($0.id).inserted }
    }
}
