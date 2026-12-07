import SwiftUI

/// The albums – the folders of the libraries – as cards, a folder opening the albums in it and its own photos.
struct AlbumsView: View {
    let library: PhotoLibrary
    let api: PhotoAPI

    var body: some View {
        NavigationStack {
            Group {
                if library.index.albums.isEmpty {
                    ContentUnavailableView("No albums", systemImage: "rectangle.stack",
                                           description: Text("Every folder with photos is an album in MatPhoto."))
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 24) {
                            ForEach(library.libraries) { lib in
                                let top = library.albums(in: lib.id, below: "")
                                if !top.isEmpty {
                                    VStack(alignment: .leading, spacing: 8) {
                                        if library.libraries.count > 1 {
                                            Text(lib.name)
                                                .font(.title3.weight(.semibold))
                                                .padding(.horizontal)
                                        }

                                        AlbumCards(albums: top, library: library, api: api)
                                    }
                                }
                            }
                        }
                        .padding(.vertical)
                    }
                }
            }
            .navigationTitle("Albums")
            .navigationDestination(for: AlbumEntry.self) { album in
                FolderView(album: album, library: library, api: api)
            }
            .refreshable { await library.sync() }
        }
    }
}

struct AlbumCards: View {
    let albums: [AlbumEntry]
    let library: PhotoLibrary
    let api: PhotoAPI

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 14)], spacing: 18) {
            ForEach(albums) { album in
                NavigationLink(value: album) {
                    VStack(alignment: .leading, spacing: 4) {
                        Color.clear
                            .aspectRatio(1, contentMode: .fit)
                            .overlay {
                                if let cover = cover(of: album) {
                                    RemoteImage(item: cover, kind: .thumb, api: api)
                                } else {
                                    Rectangle()
                                        .fill(Color(.secondarySystemFill))
                                        .overlay { Image(systemName: "folder").font(.largeTitle).foregroundStyle(.secondary) }
                                }
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                        Text(album.name)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text("\(album.photoCount) photos")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("album")
            }
        }
        .padding(.horizontal)
    }

    /// The newest photo of the album, else of the first album below it that has one.
    private func cover(of album: AlbumEntry) -> PhotoItem? {
        if let first = library.items(inAlbum: album).first {
            return first
        }

        let prefix = album.path + "/"
        return library.index.albums.lazy
            .filter { $0.library == album.library && $0.path.hasPrefix(prefix) }
            .compactMap { library.items(inAlbum: $0).first }
            .first
    }
}

/// A folder: the albums in it, then its own photos.
struct FolderView: View {
    let album: AlbumEntry
    let library: PhotoLibrary
    let api: PhotoAPI
    @AppStorage("timeline.columns") private var columns = 4
    @State private var opened: PhotoItem?

    var body: some View {
        let children = library.albums(in: album.library, below: album.path)
        let items = library.items(inAlbum: album)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if !children.isEmpty {
                    AlbumCards(albums: children, library: library, api: api)
                }

                if !items.isEmpty {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: columns), spacing: 2) {
                        ForEach(items) { item in
                            ThumbnailTile(item: item, api: api)
                                .onTapGesture { opened = item }
                        }
                    }
                }
            }
            .padding(.vertical, children.isEmpty ? 0 : 12)
        }
        .navigationTitle(album.name)
        .navigationBarTitleDisplayMode(.inline)
        .fullScreenCover(item: $opened) { item in
            ViewerView(items: items, start: item, api: api)
        }
    }
}
