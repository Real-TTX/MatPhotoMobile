import Foundation
@testable import MatPhoto

/// A MatPhoto in the memory, as far as the library of the app needs it: photos, albums, lists, the trash and the feed of changes. Its rules are those of
/// MatPhoto's API for apps: marks and lists are replaced as a whole, one photo that is gone refuses a move or the trash for all of them, a photo restored
/// is answered, an album stays without photos, and the feed names the albums made since, no others. A photo goes to the letter into the album it is told, a new
/// album is refused beside one of the same name in another spelling, and the list of somebody else keeps its name without a word. What another device does is
/// done on it directly (`change`, `delete`, `setLists`, `makeAlbum`, `dropAlbum`).
final class FakeMatPhoto: @unchecked Sendable {
    struct Photo {
        let id: String
        var album = "A"
        var file: String
        var taken = "2026-07-14T10:00:00"
        var marks: [String: Any] = [:]
        var favorite = false
        /// The development as the sidecar has it; every change of it is another picture (`pictureVersion`).
        var develop: [String: Any] = [:]
        var version = 1
        var revision = 0
    }

    struct List {
        let id: String
        var name: String
        var mediaIds: [String]
        /// Somebody else made it and shares it: its name is not to be changed, and it is not to be deleted.
        var isOfOthers = false
    }

    final class Shelf {
        let id: String
        var canWrite = true
        /// nil: a MatPhoto of before "Improve", which says nothing of it.
        var canDevelop: Bool?
        var photos: [String: Photo] = [:]
        var trash: [String: Photo] = [:]
        var lists: [List] = []
        /// Folders on the storage MatPhoto has no album of.
        var folders: [String] = []
        /// What the storage cannot delete: it stays in the trash that is emptied.
        var undeletable: Set<String> = []
        /// The albums by their path, with the number of the change that made them.
        fileprivate var albums: [String: Int] = [:]
        fileprivate var deleted: [String: Int] = [:]
        fileprivate var listsRevision = 0
        /// The number of the last change in this library.
        fileprivate var revision: Int

        init(id: String, revision: Int) {
            self.id = id
            self.revision = revision
        }

        /// The folder of a new album is there already, or one on the way to it under the same name in another spelling.
        fileprivate func isTaken(_ path: String) -> Bool {
            let there = (Array(albums.keys) + folders).map { $0.components(separatedBy: "/") }
            var way: [String] = []
            for part in path.components(separatedBy: "/") {
                let names = there.filter { $0.count > way.count && $0.starts(with: way) }.map { $0[way.count] }
                if !names.contains(part) && names.contains(where: { $0.lowercased() == part.lowercased() }) { return true }
                way.append(part)
            }

            return there.contains { $0.starts(with: way) }
        }
    }

    private let lock = NSRecursiveLock()
    private(set) var shelves: [Shelf]
    /// The number of the last change: all libraries count on from it.
    private(set) var revision: Int
    var pageSize = 1000
    /// Asked first: a request MatPhoto fails with, whatever it did before.
    var failing: ((StubServer.Request) -> StubServer.Answer?)?

    init(libraries: [String] = ["1"], revision: Int = 1) {
        shelves = libraries.map { Shelf(id: $0, revision: revision) }
        self.revision = revision
    }

    func shelf(_ library: String = "1") -> Shelf {
        shelves.first { $0.id == library }!
    }

    func photo(_ id: String, in library: String = "1") -> Photo? {
        lock.withLock { shelf(library).photos[id] }
    }

    /// Something changed in a library: the number of it.
    private func nextNumber(_ shelf: Shelf) -> Int {
        revision += 1
        shelf.revision = revision
        return revision
    }

    // MARK: - what others do

    func add(_ ids: [String], in library: String = "1", album: String = "A") {
        lock.withLock {
            let shelf = shelf(library)
            for id in ids {
                let number = nextNumber(shelf)
                shelf.photos[id] = Photo(id: id, album: album, file: "IMG_\(id).JPG", revision: number)
                shelf.albums[album] = shelf.albums[album] ?? number
            }
        }
    }

    func change(_ id: String, in library: String = "1", _ change: (inout Photo) -> Void) {
        lock.withLock {
            let shelf = shelf(library)
            guard var photo = shelf.photos[id] else { return }
            change(&photo)
            photo.revision = nextNumber(shelf)
            shelf.photos[id] = photo
            shelf.albums[photo.album] = shelf.albums[photo.album] ?? photo.revision
        }
    }

    func delete(_ ids: [String], in library: String = "1") {
        lock.withLock {
            let shelf = shelf(library)
            for id in ids {
                shelf.trash[id] = shelf.photos.removeValue(forKey: id)
                shelf.deleted[id] = nextNumber(shelf)
            }
        }
    }

    /// An album without a photo.
    func makeAlbum(_ path: String, in library: String = "1") {
        lock.withLock {
            let shelf = shelf(library)
            shelf.albums[path] = nextNumber(shelf)
        }
    }

    /// An album that is deleted, or whose folder the scan no longer finds. The feed names it nowhere: only its number moves on.
    func dropAlbum(_ path: String, in library: String = "1") {
        lock.withLock {
            let shelf = shelf(library)
            shelf.albums[path] = nil
            _ = nextNumber(shelf)
        }
    }

    /// `isInFeed` false: the feed says nothing of it – a list no longer shared, photos put on one on the pages of MatPhoto.
    func setLists(_ lists: [List], in library: String = "1", isInFeed: Bool = true) {
        lock.withLock {
            let shelf = shelf(library)
            shelf.lists = lists
            if isInFeed {
                shelf.listsRevision = nextNumber(shelf)
            }
        }
    }

    // MARK: - the API

    func answer(_ request: StubServer.Request) -> StubServer.Answer? {
        lock.withLock {
            if let answer = failing?(request) { return answer }
            let parts = request.route.split(separator: " ")
            let path = parts[1].split(separator: "/").map(String.init)
            guard path.first == "libraries" else { return nil }
            if path.count == 1 {
                return .json(shelves.map { shelf in
                    var library: [String: Any] = ["id": shelf.id, "name": "Library \(shelf.id)", "photoCount": shelf.photos.count, "canWrite": shelf.canWrite]
                    library["canDevelop"] = shelf.canDevelop
                    return library
                })
            }

            guard let shelf = shelves.first(where: { $0.id == path[1] }) else { return .refused(404) }
            return answer(request, method: String(parts[0]), path: Array(path.dropFirst(2)), shelf)
        }
    }

    private func answer(_ request: StubServer.Request, method: String, path: [String], _ shelf: Shelf) -> StubServer.Answer? {
        let ids = request.json?["ids"] as? [String] ?? []
        switch (method, path.first ?? "", path.count) {
        case ("GET", "media", 1):
            // in the order of their numbers: the cursor is the last one of the page before, and after a full page there is another (which may be empty)
            let after = Int(request.query["cursor"] ?? "") ?? 0
            let left = shelf.photos.values.filter { Self.number($0) > after }.sorted { Self.number($0) < Self.number($1) }
            let page = left.prefix(pageSize)
            let next: Any = page.count == pageSize ? page.last?.id ?? "" : NSNull()
            return .json(["items": page.map(Self.json), "next": next, "revision": shelf.revision] as [String: Any])
        case ("GET", "media", 2):
            return shelf.photos[path[1]].map { .json(Self.json($0)) } ?? .refused(404, "There is no such photo.")
        case ("GET", "media", 3) where path[2] == "develop":
            guard let photo = shelf.photos[path[1]] else { return .refused(404, "There is no such photo.") }
            return .json(["develop": photo.develop, "looks": Self.looks] as [String: Any])
        case ("GET", "media", 3) where path[2] == "draft":
            guard shelf.photos[path[1]] != nil else { return .refused(404, "There is no such photo.") }
            return StubServer.Answer(headers: ["Content-Type": "image/png"], body: Self.picture)
        case ("PUT", "media", 3) where path[2] == "develop":
            guard shelf.photos[path[1]] != nil else { return .refused(404, "There is no such photo.") }
            change(path[1], in: shelf.id) { photo in
                photo.develop.merge(request.json ?? [:]) { $1 }
                photo.version += 1
            }
            return .json(Self.json(shelf.photos[path[1]]!))
        case ("PUT", "media", 3):
            guard shelf.photos[path[1]] != nil else { return .refused(404, "There is no such photo.") }
            change(path[1], in: shelf.id) { photo in
                if path[2] == "marks" {
                    photo.marks = request.json ?? [:]
                } else {
                    photo.favorite = request.json?["favorite"] as? Bool ?? false
                }
            }
            return .json(Self.json(shelf.photos[path[1]]!))
        case ("POST", "media", 2) where path[1] == "move":
            guard ids.allSatisfy({ shelf.photos[$0] != nil }) else { return .refused(404, "Some of the photos are gone.") }
            for id in ids {
                change(id, in: shelf.id) { $0.album = request.json?["albumPath"] as? String ?? "" }
            }
            return .json(ids.map { Self.json(shelf.photos[$0]!) })
        case ("POST", "media", 2) where path[1] == "trash":
            guard ids.allSatisfy({ shelf.photos[$0] != nil }) else { return .refused(404, "Some of the photos are gone.") }
            delete(ids, in: shelf.id)
            return .json([String: String]())
        case ("GET", "trash", 1):
            return .json(shelf.trash.values.map { photo in
                ["id": photo.id, "originalPath": photo.album, "fileName": photo.file, "size": 1, "deletedDate": photo.taken, "kind": "photo"] as [String: Any]
            })
        case ("POST", "trash", 2) where path[1] == "restore":
            var back: [[String: Any]] = []
            for id in ids {
                guard var photo = shelf.trash.removeValue(forKey: id) else { continue }
                photo.revision = nextNumber(shelf)
                shelf.photos[id] = photo
                shelf.deleted[id] = nil
                back.append(Self.json(photo))
            }
            return back.isEmpty ? .refused(404, "Nothing of it is in the trash.") : .json(back)
        case ("POST", "trash", 2) where path[1] == "empty":
            // (what the storage does not delete is in its log, not in the answer)
            shelf.trash = shelf.trash.filter { shelf.undeletable.contains($0.key) }
            return .json([String: String]())
        case ("GET", "albums", 1):
            let photos = Dictionary(grouping: shelf.photos.values, by: \.album)
            return .json(shelf.albums.keys.sorted().map { ["path": $0, "photoCount": photos[$0]?.count ?? 0] as [String: Any] })
        case ("POST", "albums", 1):
            let path = request.json?["path"] as? String ?? ""
            guard !shelf.isTaken(path) else { return .refused(409, Self.isThere) }
            makeAlbum(path, in: shelf.id)
            return .json(["path": path, "photoCount": 0] as [String: Any])
        case ("GET", "changes", 1):
            let since = Int(request.query["since"] ?? "") ?? 0
            let changed = shelf.photos.values.filter { $0.revision > since }
            return .json(["items": changed.map(Self.json), "deleted": shelf.deleted.filter { $0.value > since }.map(\.key),
                          "albums": shelf.albums.filter { $0.value > since }.map(\.key).sorted(), "revision": shelf.revision,
                          "collectionsChanged": shelf.listsRevision > since] as [String: Any])
        case ("GET", "collections", 1):
            return .json(shelf.lists.map(Self.json))
        case ("PUT", "collections", 2):
            var list = List(id: path[1], name: request.json?["name"] as? String ?? "", mediaIds: request.json?["mediaIds"] as? [String] ?? [])
            if let others = shelf.lists.first(where: { $0.id == list.id && $0.isOfOthers }) {
                list.name = others.name
                list.isOfOthers = true
            }
            setLists(shelf.lists.filter { $0.id != list.id } + [list], in: shelf.id)
            return .json(Self.json(list))
        case ("DELETE", "collections", 2):
            guard shelf.lists.contains(where: { $0.id == path[1] }) else { return .refused(404) }
            setLists(shelf.lists.filter { $0.id != path[1] }, in: shelf.id)
            return .json([String: String]())
        default:
            return nil
        }
    }

    /// The looks "Improve" gets.
    static let looks: [[String: Any]] = [
        ["key": "auto", "name": "Automatisch", "develop": ["enhance": 70, "sky": 0, "exposure": 0]],
        ["key": "dramatic-sky", "name": "Dramatischer Himmel", "develop": ["enhance": 35, "sky": 70, "exposure": 0]],
    ]

    /// A picture of one point.
    private static let picture = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")!

    /// The words with which it refuses a new album.
    static let isThere = "Einen Ordner mit diesem Namen gibt es schon."

    private static func number(_ photo: Photo) -> Int { Int(photo.id) ?? 0 }

    private static func json(_ photo: Photo) -> [String: Any] {
        ["id": photo.id, "albumPath": photo.album, "fileName": photo.file, "kind": "photo", "takenDate": photo.taken, "marks": photo.marks,
         "favorite": photo.favorite, "pictureVersion": "v\(photo.version)"]
    }

    private static func json(_ list: List) -> [String: Any] {
        ["id": list.id, "name": list.name, "mediaIds": list.mediaIds]
    }
}
