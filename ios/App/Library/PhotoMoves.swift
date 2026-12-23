import Foundation
import Observation

/// Something done with many photos at once, and what it needs to be taken back: the photos as they were before (the album of each, by its id – never by the name
/// of its file, which may have become "IMG_1 (2)" on the way).
struct MoveJob: Identifiable {
    enum What: Equatable {
        /// Into an album of a library: the path as it was chosen.
        case album(String)
        /// All photos of an album into another one; the empty album goes.
        case merge(AlbumEntry, into: String)
        case trash
        case list(ListEntry)
        case newList(String)
        case reject(Bool)
        case favorite(Bool)
        /// An album into another folder ("" the top): its path there.
        case place(AlbumEntry, at: String)
    }

    enum State: Equatable {
        case waiting
        case running(WorkProgress)
        case done
        /// Some did not make it, and why.
        case left(String?)
        case undoing(WorkProgress)
        case undone
        /// Some did not come back, and why.
        case stuck(String?)
    }

    let id = UUID()
    let library: String
    /// (an album renamed meanwhile goes on under its new name: `follow`)
    var what: What
    /// The photos it is asked for.
    var items: [PhotoItem]
    var state = State.waiting
    /// Those it changes, as they were before the first try. Nil until it begins.
    var before: [String: PhotoItem]?
    /// The album as MatPhoto spells it, and whether it was made for these photos.
    var album: String?
    var isNewAlbum = false
    /// The list it made.
    var list: ListEntry?
    /// Albums that got another path since the photos were as in `before`.
    private var renamed: [(from: String, to: String)] = []

    init(library: String, what: What, items: [PhotoItem]) {
        self.library = library
        self.what = what
        self.items = items
    }

    /// The id of a new list: the same at every try, so that one whose answer was lost is not made twice.
    var listID: String { id.uuidString.lowercased() }

    /// The album a photo of it came from, under the path it has now.
    func home(of photo: PhotoItem) -> String {
        renamed.reduce(photo.media.albumPath) { Self.path($0, after: $1) }
    }

    /// An album has another path now. `isRenamed` false: its photos went into the other one, but those of this job still come from the old one.
    mutating func follow(from old: String, to new: String, isRenamed: Bool) {
        let step = (from: old, to: new)
        switch what {
        case .album(let path): what = .album(Self.path(path, after: step))
        case let .merge(from, into):
            let source = isRenamed ? AlbumEntry(library: from.library, path: Self.path(from.path, after: step), photoCount: from.photoCount) : from
            what = .merge(source, into: Self.path(into, after: step))
        default: break
        }

        album = album.map { Self.path($0, after: step) }
        // (what is not begun yet looks where its photos are by then)
        if isRenamed && before != nil { renamed.append(step) }
    }

    private static func path(_ path: String, after step: (from: String, to: String)) -> String {
        if path == step.from { return step.to }
        return path.hasPrefix(step.from + "/") ? step.to + path.dropFirst(step.from.count) : path
    }

    /// Those it changes, as they were before, in the order they were chosen: they go piece by piece.
    var photos: [PhotoItem] {
        guard var before else { return [] }
        return items.compactMap { before.removeValue(forKey: $0.id) }
    }

    var isRunning: Bool {
        switch state {
        case .running, .undoing: true
        default: false
        }
    }
}

/// What the library does with many photos, one after the other. It belongs to the library and not to a page: the page may be left, the move goes on, and every page
/// says how far it is (`MoveBar`).
@MainActor
@Observable
final class PhotoMoves {
    var jobs: [MoveJob] = []
    /// The album somebody asked to see (the page Albums opens it).
    var opening: AlbumEntry?
    /// Photos are being chosen on the page shown: its other buttons are away, and the bar keeps clear of the actions.
    var choosing = false
    /// The page shown has buttons at the bottom, where else the tab bar is (the trash): the bar stands above them.
    var hasBottomBar = false
    /// Where an album went that was renamed, moved or merged ("library/path" both).
    @ObservationIgnored var went: [String: String] = [:]
    /// How many files lie in the trash of each library, as far as it was asked for.
    var trashCounts: [String: Int] = [:]
    /// How long what is done is shown. UI tests (DEBUG): `-MoveBarLinger 60` – XCUITest takes longer than a finger.
    @ObservationIgnored var shows: Duration = {
        #if DEBUG
        let seconds = UserDefaults.standard.double(forKey: "MoveBarLinger")
        if seconds > 0 { return .seconds(seconds) }
        #endif
        return .seconds(8)
    }()
    @ObservationIgnored fileprivate(set) var last: Task<Void, Never>?

    /// The one to show: what is running, else the newest. One that failed stays below those after it.
    var shown: MoveJob? { jobs.last(where: \.isRunning) ?? jobs.last }

    func job(_ id: MoveJob.ID) -> MoveJob? { jobs.first { $0.id == id } }

    func change(_ id: MoveJob.ID, _ change: (inout MoveJob) -> Void) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        change(&jobs[index])
    }

    func dismiss(_ id: MoveJob.ID) {
        jobs.removeAll { $0.id == id && !$0.isRunning }
    }

    /// Something else changed the albums: what was done before can no longer be taken back as it was.
    func forgetDone() {
        jobs.removeAll { $0.state == .done || $0.state == .undone }
    }

    /// An album has another path now: what is not over yet goes on there.
    func follow(from old: String, to new: String, of library: String, isRenamed: Bool) {
        for index in jobs.indices where jobs[index].library == library {
            jobs[index].follow(from: old, to: new, isRenamed: isRenamed)
        }
    }

    /// Something else with the albums, once all that was begun before is over: an album renamed while photos were on their way into it became two.
    func afterOthers(_ work: @escaping @MainActor () async throws -> Void) async throws {
        let before = last
        let task = Task { @MainActor in
            await before?.value
            try await work()
        }
        last = Task { @MainActor in _ = await task.result }
        try await task.value
    }

    /// One after the other: the photos of the second may be those the first is still moving.
    func inLine(_ work: @escaping @MainActor () async -> Void) {
        let before = last
        last = Task { @MainActor in
            await before?.value
            await work()
        }
    }
}

/// A photo put into the trash, found there again: MatPhoto gives it a number of its own there, and says only where it was.
enum TrashMatch {
    /// The numbers in the trash of these photos. Of several files that lay at the same place the one put there last.
    static func ids(of photos: [PhotoItem], in trash: [TrashItem]) -> [String: String] {
        let places = Dictionary(grouping: trash, by: \.originalPath)
        var ids: [String: String] = [:]
        for photo in photos {
            let place = AlbumChoices.path(photo.media.fileName, in: photo.media.albumPath)
            let here = (places[place] ?? []).filter { photo.media.size == nil || photo.media.size == $0.size }
            ids[photo.id] = here.max { (TrashRow.date($0.deletedDate) ?? .distantPast) < (TrashRow.date($1.deletedDate) ?? .distantPast) }?.id
        }

        return ids
    }
}
