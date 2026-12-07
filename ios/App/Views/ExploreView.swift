import MatKit
import SwiftUI

/// Explore, as in MatPhoto's web: the favourites, the people, places and countries, types (videos, screenshots, selfies …), cameras and years – each a card
/// that opens its photos.
struct ExploreView: View {
    let library: PhotoLibrary
    let api: PhotoAPI
    @Environment(AppModel.self) private var model
    @State private var explore: ExploreModel?
    @State private var failure: String?
    @State private var tooOld = false
    @State private var loading = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    if library.hasFavorites {
                        NavigationLink {
                            PhotosOf(title: String(localized: "Favorites"), library: library, api: api) { library.favorites }
                        } label: {
                            FavoritesCard(library: library, api: api)
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal)
                        .accessibilityIdentifier("favorites")
                    }

                    if let explore {
                        if !explore.people.isEmpty {
                            PeopleRow(people: explore.people, library: library, api: api)
                        }

                        CardRow(title: String(localized: "Places"), cards: explore.places, library: library, api: api)
                        CardRow(title: String(localized: "Countries"), cards: explore.countries, library: library, api: api)
                        CardRow(title: String(localized: "Types"), cards: explore.types, library: library, api: api)
                        CardRow(title: String(localized: "Cameras"), cards: explore.cameras, library: library, api: api)
                        CardRow(title: String(localized: "Years"), cards: explore.years, library: library, api: api)
                    } else if tooOld {
                        ContentUnavailableView("Explore needs a newer MatPhoto", systemImage: "arrow.up.circle",
                                               description: Text("Update your MatPhoto: then the places, people and types of your photos show here too."))
                    } else if let failure {
                        ContentUnavailableView {
                            Label("Not reachable", systemImage: "wifi.exclamationmark")
                        } description: {
                            Text(failure)
                        } actions: {
                            Button("Try again") { Task { await load() } }
                        }
                    } else {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .padding(.top, 80)
                    }
                }
                .padding(.vertical)
            }
            .navigationTitle("Explore")
            .refreshable {
                await library.sync()
                await load()
            }
            .task(id: model.current?.id) { await load() }
        }
    }

    private func load() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        do {
            explore = try await api.explore()
            failure = nil
        } catch let error as MatAPIError where error.status == 404 {
            tooOld = true
        } catch {
            failure = error.localizedDescription
        }
    }
}

/// The favourites: the newest four as a mosaic, and how many there are.
struct FavoritesCard: View {
    let library: PhotoLibrary
    let api: PhotoAPI

    var body: some View {
        let favorites = library.favorites
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 12)
                    .fill(MatTheme.orchid.opacity(0.15))
                if let first = favorites.first {
                    RemoteImage(item: first, kind: .thumb, api: api)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                } else {
                    Image(systemName: "heart.fill")
                        .font(.title)
                        .foregroundStyle(MatTheme.orchid)
                }
            }
            .frame(width: 72, height: 72)
            .overlay(alignment: .bottomTrailing) {
                Image(systemName: "heart.fill")
                    .font(.caption)
                    .foregroundStyle(.white)
                    .padding(5)
                    .shadow(radius: 2)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("Favorites")
                    .font(.headline)
                Text(favorites.isEmpty ? String(localized: "Tap the heart of a photo.") : String(localized: "\(favorites.count) photos"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: "chevron.right")
                .foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
    }
}

/// The people as round faces in a row; "All" opens all of them.
struct PeopleRow: View {
    let people: [Person]
    let library: PhotoLibrary
    let api: PhotoAPI

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("People")
                    .font(.title3.weight(.semibold))
                Spacer()
                NavigationLink("All") {
                    PeopleView(library: library, api: api)
                }
                .accessibilityIdentifier("allPeople")
            }
            .padding(.horizontal)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 14) {
                    ForEach(people) { person in
                        NavigationLink {
                            PersonView(person: person, library: library, api: api)
                        } label: {
                            VStack(spacing: 6) {
                                FaceImage(faceId: person.coverFaceId, api: api, size: 76)
                                Text(person.title)
                                    .font(.caption)
                                    .foregroundStyle(person.name == nil ? .secondary : .primary)
                                    .lineLimit(1)
                                    .frame(width: 80)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("person")
                    }
                }
                .padding(.horizontal)
            }
        }
    }
}

/// A row of cards (places, types …) that scrolls sideways.
struct CardRow: View {
    let title: String
    let cards: [ExploreCard]
    let library: PhotoLibrary
    let api: PhotoAPI

    var body: some View {
        if !cards.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text(title)
                    .font(.title3.weight(.semibold))
                    .padding(.horizontal)

                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(cards) { card in
                            NavigationLink {
                                ScopeView(card: card, library: library, api: api)
                            } label: {
                                ExploreCardView(card: card, library: library, api: api)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("exploreCard")
                        }
                    }
                    .padding(.horizontal)
                }
            }
        }
    }
}

struct ExploreCardView: View {
    let card: ExploreCard
    let library: PhotoLibrary
    let api: PhotoAPI

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Color.clear
                .frame(width: 140, height: 140)
                .overlay {
                    if let cover = card.cover.flatMap({ library.items([$0]).first }) {
                        RemoteImage(item: cover, kind: .thumb, api: api)
                    } else {
                        Rectangle()
                            .fill(Color(.secondarySystemFill))
                            .overlay { Image(systemName: Self.symbol(card.icon)).font(.largeTitle).foregroundStyle(.secondary) }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(alignment: .topLeading) {
                    Image(systemName: Self.symbol(card.icon))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(6)
                        .background(.black.opacity(0.35), in: Circle())
                        .padding(6)
                }
            Text(card.title)
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
            Text([card.subtitle, String(localized: "\(card.count) photos")].compactMap { $0 }.joined(separator: " · "))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(width: 140)
    }

    /// The icons of MatPhoto's sprite as SF Symbols.
    static func symbol(_ icon: String?) -> String {
        switch icon {
        case "map-pin": "mappin.and.ellipse"
        case "globe": "globe.europe.africa"
        case "camera": "camera"
        case "calendar": "calendar"
        case "video": "video"
        case "screenshot": "camera.viewfinder"
        case "selfie": "person.crop.square"
        case "panorama": "pano"
        case "live": "livephoto"
        case "animated": "square.stack.3d.forward.dottedline"
        case "aperture": "camera.aperture"
        default: "photo"
        }
    }
}

/// The photos of a card of explore.
struct ScopeView: View {
    let card: ExploreCard
    let library: PhotoLibrary
    let api: PhotoAPI
    @State private var refs: [MediaRef]?
    @State private var failure: String?

    var body: some View {
        Group {
            if let refs {
                let items = library.items(refs)
                if items.isEmpty {
                    ContentUnavailableView("No photos", systemImage: "photo.on.rectangle")
                } else {
                    PhotoBrowser(library: library, api: api, sections: LibraryIndex.sections(of: Self.newestFirst(items)))
                }
            } else if let failure {
                ContentUnavailableView("Not reachable", systemImage: "wifi.exclamationmark", description: Text(failure))
            } else {
                ProgressView()
            }
        }
        .navigationTitle(card.title)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            do {
                refs = try await api.exploreMedia(card.scope)
            } catch {
                failure = error.localizedDescription
            }
        }
    }

    static func newestFirst(_ items: [PhotoItem]) -> [PhotoItem] {
        var items = items
        LibraryIndex.sort(&items)
        return items
    }
}

/// Photos the app knows already (the favourites), with "Select".
struct PhotosOf: View {
    let title: String
    let library: PhotoLibrary
    let api: PhotoAPI
    let items: () -> [PhotoItem]

    var body: some View {
        let shown = items()
        Group {
            if shown.isEmpty {
                ContentUnavailableView("No favorites yet", systemImage: "heart", description: Text("Open a photo and tap the heart."))
            } else {
                PhotoBrowser(library: library, api: api, sections: LibraryIndex.sections(of: shown))
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Every person MatPhoto found: named first, then the ones without a name ("who is this?").
struct PeopleView: View {
    let library: PhotoLibrary
    let api: PhotoAPI
    @State private var people: [Person] = []
    @State private var loaded = false
    @State private var failure: String?

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 16)], spacing: 18) {
                ForEach(people) { person in
                    NavigationLink {
                        PersonView(person: person, library: library, api: api)
                    } label: {
                        VStack(spacing: 6) {
                            FaceImage(faceId: person.coverFaceId, api: api, size: 88)
                            Text(person.title)
                                .font(.subheadline)
                                .foregroundStyle(person.name == nil ? .secondary : .primary)
                                .lineLimit(1)
                            Text("\(person.photoCount) photos")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding()
        }
        .overlay {
            if loaded && people.isEmpty {
                ContentUnavailableView("No people yet", systemImage: "person.2",
                                       description: Text(failure ?? String(localized: "MatPhoto finds faces once an administrator switches the recognition on.")))
            } else if !loaded {
                ProgressView()
            }
        }
        .navigationTitle("People")
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        do {
            people = try await api.people()
            failure = nil
        } catch {
            failure = error.localizedDescription
        }

        loaded = true
    }
}

/// One person: their photos, a name (also joining two people of the same name), hidden.
struct PersonView: View {
    let person: Person
    let library: PhotoLibrary
    let api: PhotoAPI
    @State private var shown: Person?
    @State private var refs: [MediaRef]?
    @State private var naming = false
    @State private var name = ""
    @State private var failure: String?

    private var current: Person { shown ?? person }

    var body: some View {
        Group {
            if let refs {
                let items = library.items(refs)
                if items.isEmpty {
                    ContentUnavailableView("No photos", systemImage: "person.crop.square")
                } else {
                    PhotoBrowser(library: library, api: api, sections: LibraryIndex.sections(of: ScopeView.newestFirst(items))) {
                        HStack(spacing: 14) {
                            FaceImage(faceId: current.coverFaceId, api: api, size: 64)
                            VStack(alignment: .leading) {
                                Text(current.title)
                                    .font(.title3.weight(.semibold))
                                Text("\(items.count) photos")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                        .padding()
                    }
                }
            } else if let failure {
                ContentUnavailableView("Not reachable", systemImage: "wifi.exclamationmark", description: Text(failure))
            } else {
                ProgressView()
            }
        }
        .navigationTitle(current.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button(current.name == nil ? String(localized: "Name …") : String(localized: "Rename …"), systemImage: "pencil") {
                        name = current.name ?? ""
                        naming = true
                    }
                    Button((current.hidden ?? false) ? String(localized: "Show among the people") : String(localized: "Hide"), systemImage: "eye.slash") {
                        change(name: nil, hidden: !(current.hidden ?? false))
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityIdentifier("personMenu")
            }
        }
        .alert(current.name == nil ? String(localized: "Who is this?") : String(localized: "Rename"), isPresented: $naming) {
            TextField("Name", text: $name)
            Button("Save") { change(name: name.trimmingCharacters(in: .whitespaces), hidden: nil) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("A name another person has already joins the two.")
        }
        .alert("That did not work", isPresented: Binding(get: { failure != nil && refs != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
        .task { await load() }
    }

    private func load() async {
        do {
            refs = try await api.personMedia(current.id)
        } catch {
            failure = error.localizedDescription
        }
    }

    private func change(name: String?, hidden: Bool?) {
        Task {
            do {
                shown = try await api.renamePerson(current.id, name: name, hidden: hidden)
                await load()
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}
