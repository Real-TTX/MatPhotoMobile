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

                        // MatPhoto's order; the countries only when there are two or more (as the web)
                        ForEach(ExploreSection.allCases) { section in
                            let cards = section.cards(of: explore)
                            if section != .countries || cards.count > 1 {
                                CardRow(section: section, cards: cards, library: library, api: api)
                            }
                        }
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

    /// Loads Explore. A load cancelled because the page went away (the split view of the iPad makes it anew when it is chosen) says nothing: the
    /// page that appears loads again.
    private func load() async {
        do {
            explore = try await api.explore()
            failure = nil
        } catch let error as MatAPIError where error.status == 404 {
            tooOld = true
        } catch {
            if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                return
            }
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
                        .foregroundStyle(MatTheme.orchidText)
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

/// The people as round faces in a row; the heading opens all of them.
struct PeopleRow: View {
    let people: [Person]
    let library: PhotoLibrary
    let api: PhotoAPI

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ExploreHeading(title: String(localized: "People")) {
                PeopleView(library: library, api: api)
            }
            .accessibilityIdentifier("allPeople")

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

/// A part of Explore with cards, in MatPhoto's order: places, countries, types, years, cameras.
enum ExploreSection: String, CaseIterable, Identifiable {
    case places, countries, types, years, cameras

    var id: String { rawValue }

    var title: String {
        switch self {
        case .places: String(localized: "Places")
        case .countries: String(localized: "Countries")
        case .types: String(localized: "Types")
        case .years: String(localized: "Years")
        case .cameras: String(localized: "Cameras")
        }
    }

    func cards(of explore: ExploreModel) -> [ExploreCard] {
        switch self {
        case .places: explore.places
        case .countries: explore.countries
        case .types: explore.types
        case .years: explore.years
        case .cameras: explore.cameras
        }
    }

    /// MatPhoto sends only the places, countries and cameras with the most photos; `explore?all=true` sends every one.
    var isShortened: Bool { self != .types && self != .years }
}

/// The heading of a part of Explore: its title with a chevron, the whole line a link to all of it (as in Photos of iOS).
struct ExploreHeading<Destination: View>: View {
    let title: String
    @ViewBuilder let destination: () -> Destination

    var body: some View {
        NavigationLink {
            destination()
        } label: {
            HStack(spacing: 5) {
                Text(title)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.primary)
                Image(systemName: "chevron.right")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(MatTheme.orchidText)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal)
        .accessibilityHint(Text("Shows all of them"))
    }
}

/// A row of cards (places, types …) that scrolls sideways; its heading opens all of them.
struct CardRow: View {
    let section: ExploreSection
    let cards: [ExploreCard]
    let library: PhotoLibrary
    let api: PhotoAPI

    var body: some View {
        if !cards.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                ExploreHeading(title: section.title) {
                    ExploreAllView(section: section, cards: cards, library: library, api: api)
                }
                .accessibilityIdentifier("exploreAll.\(section.rawValue)")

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

/// Every card of a part of Explore in a grid – all places, all cameras … –, with a search when there are many.
struct ExploreAllView: View {
    let section: ExploreSection
    let library: PhotoLibrary
    let api: PhotoAPI
    @State private var cards: [ExploreCard]
    @State private var search = ""

    init(section: ExploreSection, cards: [ExploreCard], library: PhotoLibrary, api: PhotoAPI) {
        self.section = section
        self.library = library
        self.api = api
        _cards = State(initialValue: cards)
    }

    private var shown: [ExploreCard] {
        let words = search.trimmingCharacters(in: .whitespaces)
        guard !words.isEmpty else { return cards }
        return cards.filter { $0.title.localizedStandardContains(words) || ($0.subtitle?.localizedStandardContains(words) ?? false) }
    }

    var body: some View {
        let shown = shown
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 104, maximum: 180), spacing: 12, alignment: .top)], alignment: .leading, spacing: 18) {
                ForEach(shown) { card in
                    NavigationLink {
                        ScopeView(card: card, library: library, api: api)
                    } label: {
                        ExploreCardView(card: card, library: library, api: api, width: nil)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("exploreCard")
                }
            }
            .padding()

            if shown.isEmpty && !search.isEmpty {
                ContentUnavailableView.search(text: search)
            }
        }
        .navigationTitle(section.title)
        .modifier(SearchWhenMany(many: cards.count > 12, text: $search))
        .task {
            // the row has only those with the most photos; a MatPhoto of before 8.12.2026 ignores all=true and answers them again
            guard section.isShortened, let all = try? await api.explore(all: true) else { return }
            cards = section.cards(of: all)
        }
    }
}

/// A search field only where there is enough to search.
private struct SearchWhenMany: ViewModifier {
    let many: Bool
    @Binding var text: String

    func body(content: Content) -> some View {
        if many {
            content.searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: Text("Search"))
        } else {
            content
        }
    }
}

struct ExploreCardView: View {
    let card: ExploreCard
    let library: PhotoLibrary
    let api: PhotoAPI
    /// The width of the card in a row; nil in a grid, as wide as its column.
    var width: CGFloat? = 140

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .frame(width: width)
                .overlay {
                    // a MatPhoto of before the inbox rules may still give a rejected photo as the cover
                    if let cover = card.cover.flatMap({ LibraryIndex.memories(library.items([$0])).first }) {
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
        .frame(width: width, alignment: .leading)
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
                // MatPhoto leaves the rejected photos out (an older one does not; one rejected here meanwhile goes at once)
                let items = LibraryIndex.memories(library.items(refs))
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

/// Every person MatPhoto found, named first, then the ones without a name ("who is this?") – a grid of cards like all places, with a search when
/// there are many.
struct PeopleView: View {
    let library: PhotoLibrary
    let api: PhotoAPI
    @State private var people: [Person] = []
    @State private var loaded = false
    @State private var failure: String?
    @State private var search = ""

    private var shown: [Person] {
        let words = search.trimmingCharacters(in: .whitespaces)
        guard !words.isEmpty else { return people }
        return people.filter { $0.title.localizedStandardContains(words) }
    }

    var body: some View {
        let shown = shown
        ScrollView {
            // MatPhoto: columns of at least 96 points on a phone (`.md-people`)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 12, alignment: .top)], spacing: 20) {
                ForEach(shown) { person in
                    NavigationLink {
                        PersonView(person: person, library: library, api: api)
                    } label: {
                        PersonCard(person: person, api: api)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("personCard")
                }
            }
            .padding()

            if shown.isEmpty && !search.isEmpty {
                ContentUnavailableView.search(text: search)
            }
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
        .modifier(SearchWhenMany(many: people.count > 12, text: $search))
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

/// A person in the grid of the people, as MatPhoto's page People shows one (`.md-person`): the face in a circle of up to 112 points, the name
/// centred under it – "who is this?" grey and in italics – and the number of photos.
struct PersonCard: View {
    let person: Person
    let api: PhotoAPI

    var body: some View {
        VStack(spacing: 4) {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .frame(maxWidth: 112)
                .overlay {
                    if let faceId = person.coverFaceId {
                        AuthImage(request: api.facePicture(faceId), key: "face/\(faceId)", maxPixel: 192)
                    } else {
                        Circle()
                            .fill(Color(.secondarySystemFill))
                            .overlay { Image(systemName: "person.fill").font(.largeTitle).foregroundStyle(.secondary) }
                    }
                }
                .clipShape(Circle())
                .padding(.bottom, 2)
            Text(person.title)
                .font(.subheadline.weight(person.name == nil ? .medium : .semibold))
                .italic(person.name == nil)
                .foregroundStyle(person.name == nil ? .secondary : .primary)
                .lineLimit(1)
            Text("\(person.photoCount) photos")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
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
                // MatPhoto leaves the rejected photos out (an older one does not; one rejected here meanwhile goes at once)
                let items = LibraryIndex.memories(library.items(refs))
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
