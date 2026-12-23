import Foundation

/// What takes a look at every photo to know – the photos of the smart lists, those with the heart – worked out with the index, off the main thread: a page asked for
/// them with every row it drew. A heart or a star changes them where they stand (`replace`).
struct LibraryChoices: Sendable {
    /// The photos of the smart lists, newest first. By the list as it is: one with another filter is another one, never shown with the photos of before.
    private(set) var smart: [ListEntry: [PhotoItem]] = [:]
    /// The photos with the heart of the account in every library, also one that is not shown, newest first; not the rejected ones.
    private(set) var favorites: [PhotoItem] = []

    init() {}

    /// `items`: the photos of the libraries shown, sorted; `elsewhere`: the other libraries.
    init(items: [PhotoItem], lists: [ListEntry], elsewhere: [(library: String, snapshot: LibrarySnapshot)]) {
        smart = Self.photos(of: lists, in: items)
        favorites = items.filter { Self.isFavorite($0.media) }
        var others: [PhotoItem] = []
        for (library, snapshot) in elsewhere {
            others += snapshot.media.values.lazy.filter(Self.isFavorite).map { PhotoItem(library: library, media: $0) }
        }

        if !others.isEmpty {
            favorites += others
            LibraryIndex.sort(&favorites)
        }
    }

    static func isFavorite(_ media: Media) -> Bool { media.favorite == true && !media.isRejected }

    static func photos(of entry: ListEntry, in items: [PhotoItem]) -> [PhotoItem] {
        guard let filter = entry.list.smartFilter else { return [] }
        return items.filter { $0.library == entry.library && filter.matches($0.media) }
    }

    static func photos(of lists: [ListEntry], in items: [PhotoItem]) -> [ListEntry: [PhotoItem]] {
        var found: [ListEntry: [PhotoItem]] = [:]
        for entry in lists where entry.list.isSmart {
            found[entry] = photos(of: entry, in: items)
        }

        return found
    }

    /// The lists changed: those that are as they were keep their photos. Answers the smart ones whose photos are not known yet.
    mutating func keep(_ lists: [ListEntry]) -> [ListEntry] {
        let wanted = Set(lists.filter(\.list.isSmart))
        smart = smart.filter { wanted.contains($0.key) }
        return wanted.filter { smart[$0] == nil }
    }

    mutating func add(_ found: [ListEntry: [PhotoItem]]) {
        smart.merge(found) { _, new in new }
    }

    /// A photo of a library that is not shown changed; it may stand somewhere else now (moved, it got another name).
    mutating func replaceElsewhere(_ item: PhotoItem) {
        favorites.removeAll { $0.id == item.id }
        Self.set(item, Self.isFavorite(item.media), in: &favorites)
    }

    /// A photo changed that stays where it stands among the others (`LibraryIndex.replace`).
    mutating func replace(_ item: PhotoItem) {
        Self.set(item, Self.isFavorite(item.media), in: &favorites)
        // (a list of its own: the keys hold on to the photos, and every one of the lists would be copied for one star)
        for entry in Array(smart.keys) where entry.library == item.library {
            Self.set(item, entry.list.smartFilter?.matches(item.media) == true, in: &smart[entry, default: []])
        }
    }

    private static func set(_ item: PhotoItem, _ belongs: Bool, in items: inout [PhotoItem]) {
        let place = LibraryIndex.lowerBound(of: item, in: items)
        let isThere = place < items.count && items[place].id == item.id
        switch (isThere, belongs) {
        case (true, true): items[place] = item
        case (true, false): items.remove(at: place)
        case (false, true): items.insert(item, at: place)
        case (false, false): break
        }
    }
}
