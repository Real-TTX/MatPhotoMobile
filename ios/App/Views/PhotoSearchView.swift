import MatKit
import SwiftUI

/// What a search or the filter of Photos finds: above the grid the albums, people and places of that name.
struct PhotoSearchView: View {
    let library: PhotoLibrary
    let api: PhotoAPI
    let text: String
    let filter: PhotoFilter

    @State private var search = PhotoSearch()
    /// Nil until the first answer.
    @State private var sections: [DaySection]?
    /// The places, countries and people MatPhoto knows (nothing from an older one, or without a connection).
    @State private var places: [ExploreCard] = []
    @State private var people: [Person] = []
    @Environment(\.dynamicTypeSize) private var typeSize
    /// How wide the words below a hit are: with large letters the date of an album was broken in two.
    @ScaledMetric(relativeTo: .caption) private var words: CGFloat = 84

    private struct Question: Equatable {
        let text: String
        let filter: PhotoFilter
        let items: [PhotoItem]
    }

    var body: some View {
        let words = AlbumChoices.words(text)
        let albums = words.isEmpty ? [] : Array(library.albums(matching: text).prefix(20))
        let faces = people.filter { PhotoSearch.matches(words, $0.name ?? "") }
        let spots = places.filter { PhotoSearch.matches(words, $0.title) }
        Group {
            if let sections {
                if sections.isEmpty && albums.isEmpty && faces.isEmpty && spots.isEmpty {
                    if words.isEmpty {
                        ContentUnavailableView("No photos", systemImage: "photo.on.rectangle", description: Text("Nothing here matches the filter."))
                    } else {
                        ContentUnavailableView.search(text: text)
                    }
                } else {
                    PhotoBrowser(library: library, api: api, sections: sections) {
                        header(albums, faces, spots)
                    }
                }
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: Question(text: text, filter: filter, items: library.index.items)) {
            // (not for every letter of a word typed fast)
            if sections != nil { try? await Task.sleep(for: .milliseconds(120)) }
            guard !Task.isCancelled else { return }
            let found = await search.find(text, filter, in: library.index.items)
            if !Task.isCancelled { sections = found }
        }
        .task {
            guard let explore = try? await api.explore(all: true) else { return }
            places = explore.places + explore.countries
            people = (try? await api.people()) ?? explore.people
        }
    }

    @ViewBuilder
    private func header(_ albums: [AlbumEntry], _ people: [Person], _ places: [ExploreCard]) -> some View {
        if !albums.isEmpty || !people.isEmpty || !places.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(albums) { album in
                        hit(album.name, String(localized: "Album"), "foundAlbum") {
                            FolderView(album: album, library: library, api: api)
                        } picture: {
                            if let cover = library.cover(of: album) {
                                RemoteImage(item: cover, kind: .thumb, api: api)
                            } else {
                                Image(systemName: "folder").font(.title2).foregroundStyle(.secondary)
                            }
                        }
                        .albumDrop(album, library)
                    }
                    ForEach(people) { person in
                        hit(person.title, String(localized: "Person"), "foundPerson") {
                            PersonView(person: person, library: library, api: api)
                        } picture: {
                            FaceImage(faceId: person.coverFaceId, api: api, size: 84)
                        }
                    }
                    ForEach(places) { place in
                        hit(place.title, String(localized: "Place"), "foundPlace") {
                            ScopeView(card: place, library: library, api: api)
                        } picture: {
                            if let cover = place.cover.flatMap({ library.index.byID["\($0.library)/\($0.id)"] }) {
                                RemoteImage(item: cover, kind: .thumb, api: api)
                            } else {
                                Image(systemName: "mappin.and.ellipse").font(.title2).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            }
        }
    }

    private func hit(_ name: String, _ kind: String, _ id: String, @ViewBuilder page: @escaping () -> some View, @ViewBuilder picture: () -> some View) -> some View {
        NavigationLink {
            page()
                // (right after the search the keyboard was up)
                .matPushedPage(ground: nil)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                picture()
                    .frame(width: 84, height: 84)
                    .background(Color(.secondarySystemFill))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                Text(name)
                    .font(.caption.weight(.medium))
                    .lineLimit(typeSize.isAccessibilitySize ? 3 : 2)
                Text(kind)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.leading)
            .frame(width: min(150, max(84, words)), alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(id)
    }
}

extension View {
    /// The search field of Photos. The buttons of the page stay beside it: the hits can be chosen too.
    @ViewBuilder
    func photoSearch(_ text: Binding<String>) -> some View {
        let page = pageSearch(text, prompt: Text("Name, album, place, person …"), largeTitle: true)
        if #available(iOS 17.1, *) {
            page.searchPresentationToolbarBehavior(.avoidHidingContent)
        } else {
            page
        }
    }
}
