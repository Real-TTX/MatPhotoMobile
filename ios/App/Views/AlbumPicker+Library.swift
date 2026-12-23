import SwiftUI

/// The choice of an album with what the library of the app knows.
extension AlbumPicker {
    init(albums: [AlbumEntry], title: String = String(localized: "Move to"), purpose: Purpose = .photos, present: String? = nil, recent: [String] = [],
         fitting: [String] = [], days: [String] = [], dateFormat: String? = nil, cover: ((AlbumOption) -> AnyView)? = nil, choose: @escaping (String) -> Void) {
        // (photos go into an album, not into a folder that only holds some and not to the top of the library)
        self.init(choices: albums.filter { !$0.isTop && ($0.isAlbum || purpose == .place) }.map { AlbumOption(path: $0.path, photoCount: $0.photoCount) },
                  title: title, purpose: purpose, present: present, recent: recent, fitting: fitting, days: days, dateFormat: dateFormat, cover: cover, choose: choose)
    }

    /// For photos of one library.
    init(moving items: [PhotoItem], in id: String, of library: PhotoLibrary, choose: @escaping (String) -> Void) {
        let present = Set(items.map(\.media.albumPath)), days = Set(items.map(\.media.day))
        self.init(albums: library.albums(of: id), present: present.count == 1 ? present.first : nil, recent: library.recentAlbums(of: id),
                  fitting: AlbumFit.albums(for: days, of: id, in: library.index.sections, except: present), days: Array(days),
                  dateFormat: library.dateFormat(of: id), cover: Self.covers(of: library, in: id), choose: choose)
    }

    /// For an album that goes into another one, or to the top: not into itself, nor into one that lies in it.
    init(placing album: AlbumEntry, of library: PhotoLibrary, choose: @escaping (String) -> Void) {
        self.init(albums: library.albums(of: album.library).filter { $0.path != album.path && !$0.path.hasPrefix(album.path + "/") },
                  purpose: .place, present: album.parent, cover: Self.covers(of: library, in: album.library), choose: choose)
    }

    /// For an album whose photos all go into another one.
    init(merging album: AlbumEntry, of library: PhotoLibrary, choose: @escaping (String) -> Void) {
        let days = Set(library.items(inAlbum: album).map(\.media.day))
        self.init(albums: library.albums(of: album.library).filter { $0.path != album.path }, title: String(localized: "Merge with"), purpose: .existing,
                  recent: library.recentAlbums(of: album.library),
                  fitting: AlbumFit.albums(for: days, of: album.library, in: library.index.sections, except: [album.path]),
                  cover: Self.covers(of: library, in: album.library), choose: choose)
    }

    /// The picture of an album beside its name.
    static func covers(of library: PhotoLibrary, in id: String) -> (AlbumOption) -> AnyView {
        { choice in
            let album = AlbumEntry(library: id, path: choice.path, photoCount: choice.photoCount)
            if let cover = library.cover(of: album) {
                return AnyView(RemoteImage(item: cover, kind: .thumb, api: library.api))
            }

            return AnyView(Image(systemName: "folder").foregroundStyle(.secondary))
        }
    }
}
