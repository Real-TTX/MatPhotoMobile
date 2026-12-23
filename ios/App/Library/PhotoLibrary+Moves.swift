import MatKit
import UIKit

// Photos into albums, lists and the trash, in the background of every page: started here, shown by `MoveBar`, taken back by the album each photo came from.

extension PhotoLibrary {
    // MARK: - what the choice of an album knows

    func recentAlbums(of library: String) -> [String] {
        RecentAlbums.of(library, in: store.connection)
    }

    func dateFormat(of library: String) -> String? {
        libraries.first { $0.id == library }?.albumDateFormat
    }

    /// The newest photo of an album that is not rejected, else of the first album in it that has one.
    func cover(of album: AlbumEntry) -> PhotoItem? {
        if let first = items(inAlbum: album).first(where: { !$0.media.isRejected }) { return first }
        guard !album.isTop else { return nil }
        let below = album.path + "/"
        return index.albums.lazy
            .filter { $0.library == album.library && $0.path.hasPrefix(below) }
            .compactMap { self.items(inAlbum: $0).first { !$0.media.isRejected } }
            .first
    }

    /// The album of a path, with its number of photos.
    func album(_ path: String, of library: String) -> AlbumEntry? {
        albums(of: library).first { $0.path == path }
    }

    /// The albums of the libraries shown that have every word, folders that only hold albums among them.
    func albums(matching search: String) -> [AlbumEntry] {
        shownLibraries.flatMap { lib in
            let albums = albums(of: lib.id).filter { !$0.isTop }
            let known = Dictionary(albums.map { ($0.path, $0) }) { first, _ in first }
            return AlbumChoices.search(search, among: albums.map { AlbumOption(path: $0.path, photoCount: $0.photoCount) }).compactMap { known[$0.path] }
        }
    }

    /// The album as it is now, also when it was renamed, moved or merged since: by the way it went itself, or a folder it lies in. Nil: it is gone.
    func follow(_ album: AlbumEntry) -> AlbumEntry? {
        if album.isTop { return album }
        var path = album.path
        for _ in 0..<8 {
            if let now = self.album(path, of: album.library) { return now }
            var folder = path
            var next: String?
            while next == nil && !folder.isEmpty {
                if let there = moves.went["\(album.library)/\(folder)"] {
                    next = String(there.dropFirst(album.library.count + 1)) + path.dropFirst(folder.count)
                }
                folder = AlbumOption(path: folder).parent
            }
            guard let next else { return nil }
            path = next
        }

        return nil
    }

    // MARK: - to begin

    /// Photos of one library into an album of it, made when it is not there.
    func startMove(_ items: [PhotoItem], to album: String, in library: String) {
        start(MoveJob(library: library, what: .album(album), items: items.filter { $0.library == library }))
    }

    /// All photos of an album into another one of its library; the empty album goes.
    func startMerge(_ album: AlbumEntry, into other: String) {
        guard !album.isTop, album.path != other else { return }
        start(MoveJob(library: album.library, what: .merge(album, into: other), items: items(inAlbum: album)))
    }

    func startTrash(_ items: [PhotoItem]) {
        guard let library = items.first?.library else { return }
        start(MoveJob(library: library, what: .trash, items: items))
    }

    func startAdding(_ items: [PhotoItem], to list: ListEntry) {
        start(MoveJob(library: list.library, what: .list(list), items: items.filter { $0.library == list.library }))
    }

    func startList(_ name: String, with items: [PhotoItem], in library: String) {
        start(MoveJob(library: library, what: .newList(name), items: items.filter { $0.library == library }))
    }

    func startRejecting(_ items: [PhotoItem], _ rejected: Bool) {
        guard let library = items.first?.library else { return }
        start(MoveJob(library: library, what: .reject(rejected), items: items))
    }

    func startFavorites(_ items: [PhotoItem], _ favorite: Bool) {
        guard let library = items.first?.library else { return }
        start(MoveJob(library: library, what: .favorite(favorite), items: items))
    }

    /// An album with everything in it into another folder of its library ("" the top).
    func startPlacing(_ album: AlbumEntry, in folder: String) {
        // (MatPhoto puts it into the folder as that is spelt: "reisen" typed is "Reisen")
        let folder = AlbumPath.spelled(folder, like: albums(of: album.library).map(\.path))
        start(MoveJob(library: album.library, what: .place(album, at: AlbumChoices.path(album.name, in: folder)), items: []))
    }

    private func start(_ job: MoveJob) {
        if job.items.isEmpty {
            switch job.what {
            case .merge, .place: break
            default: return
            }
        }

        // (what was done before can no longer be taken back once its photos may have gone on)
        moves.forgetDone()
        letGo(for: job)
        moves.jobs.append(job)
        moves.inLine { [self] in await perform(job.id) }
    }

    /// Photos an earlier job left behind go somewhere else now: they are no longer its own, or its "Try again" would take them away from there.
    private func letGo(for job: MoveJob) {
        switch job.what {
        case .album, .merge, .trash: break
        default: return
        }

        let ids = Set(job.items.map(\.id))
        for earlier in moves.jobs {
            switch (earlier.state, earlier.what) {
            case (.left, .album), (.left, .merge), (.left, .trash):
                let left = Set(open(earlier).map(\.id)), taken = left.intersection(ids)
                if taken.isEmpty { continue }
                if taken.count == left.count {
                    moves.dismiss(earlier.id)
                } else {
                    moves.change(earlier.id) {
                        $0.items.removeAll { taken.contains($0.id) }
                        for id in taken { $0.before?[id] = nil }
                    }
                }
            case (.stuck, .album), (.stuck, .merge):
                if earlier.photos.contains(where: { ids.contains($0.id) }) { moves.dismiss(earlier.id) }
            default:
                break
            }
        }
    }

    /// The rest of one that did not get through, or came back only in part.
    func tryAgain(_ id: MoveJob.ID) {
        guard let job = moves.job(id) else { return }
        switch job.state {
        case .left:
            moves.change(id) { $0.state = .running(WorkProgress(done: 0, total: 0)) }
            moves.inLine { [self] in await perform(id) }
        case .stuck:
            undo(id)
        default:
            break
        }
    }

    /// Everything back to where it came from, as far as nobody moved it on meanwhile.
    func undo(_ id: MoveJob.ID) {
        guard let job = moves.job(id), !job.isRunning else { return }
        moves.change(id) { $0.state = .undoing(WorkProgress(done: 0, total: 0)) }
        moves.inLine { [self] in await takeBack(id) }
    }

    // MARK: - what is still open

    /// The photos of a job that are not yet where it brings them. A photo that is gone altogether is none of them.
    func open(_ job: MoveJob) -> [PhotoItem] {
        // (looked for once: a list may have thousands)
        let onList = if case .list(let list) = job.what { ids(on: list) } else { Set<String>() }
        let isMade = list(of: job) != nil
        return job.photos.compactMap { photo in
            guard let now = current(photo) else { return nil }
            let isThere = switch job.what {
            case .album, .merge: job.album.map { now.media.albumPath == $0 } ?? false
            case .trash: false
            case .list: onList.contains(photo.media.id)
            case .newList: isMade
            case .reject(let wanted): now.media.isRejected == wanted
            case .favorite(let wanted): (now.media.favorite ?? false) == wanted
            case .place: true
            }
            return isThere ? nil : now
        }
    }

    private func ids(on list: ListEntry) -> Set<String> {
        Set(lists(of: list.library).first { $0.id == list.id }?.list.mediaIds ?? [])
    }

    /// The list a job made – also when only the answer was lost, and a sync brought the list.
    private func list(of job: MoveJob) -> ListEntry? {
        guard case .newList = job.what else { return nil }
        return job.list ?? lists(of: job.library).first { $0.list.id == job.listID }
    }

    /// The photos a job has brought there and that are there still: what "Undo" takes back.
    func brought(_ job: MoveJob) -> [PhotoItem] {
        let left = Set(open(job).map(\.id))
        return job.photos.filter { photo in
            guard !left.contains(photo.id) else { return false }
            return job.what == .trash || current(photo) != nil
        }
    }

    /// The connection broke while MatPhoto went on moving, and a sync says so now: nothing is left of that job, or all of it is back.
    func settleMoves() {
        for job in moves.jobs {
            switch job.state {
            case .left where job.before != nil && isThrough(job): finish(job.id, .done)
            case .stuck where isBack(job): finish(job.id, .undone)
            default: break
            }
        }
    }

    private func isThrough(_ job: MoveJob) -> Bool {
        if case let .place(from, path) = job.what { return album(from.path, of: job.library) == nil && album(path, of: job.library) != nil }
        // (the album its photos left is still there: "Try again" takes it away)
        if case .merge(let from, _) = job.what, album(from.path, of: job.library) != nil { return false }
        return !job.items.isEmpty && open(job).isEmpty
    }

    private func isBack(_ job: MoveJob) -> Bool {
        let photos = job.photos
        guard !photos.isEmpty else { return false }
        switch job.what {
        case .album, .merge: return photos.allSatisfy { current($0)?.media.albumPath == job.home(of: $0) }
        case .trash: return photos.allSatisfy { current($0) != nil }
        default: return false
        }
    }

    private func finish(_ id: MoveJob.ID, _ state: MoveJob.State) {
        moves.change(id) { $0.state = state }
        if let text = moveNote?.text, moves.shown?.id == id {
            UIAccessibility.post(notification: .announcement, argument: text)
        }

        guard state == .done || state == .undone else { return }
        Task { @MainActor [moves] in
            try? await Task.sleep(for: state == .undone ? min(moves.shows, .seconds(3)) : moves.shows)
            // (VoiceOver needs its time to get there)
            while UIAccessibility.isVoiceOverRunning { try? await Task.sleep(for: .seconds(2)) }
            if moves.job(id)?.state == state { moves.dismiss(id) }
        }
    }

    // MARK: - to do it

    /// How many photos one request takes: few, so the number moves – and not so few that thousands of photos take thousands of requests.
    nonisolated static func pieceSize(of total: Int) -> Int { total <= 400 ? 20 : piece }

    /// iOS gives the app half a minute more once it is left: the piece on its way gets its answer, and what is left is done when the app is back.
    private func whileLeft(_ work: @MainActor () async -> Void) async {
        let task = Box(UIBackgroundTaskIdentifier.invalid)
        task.value = UIApplication.shared.beginBackgroundTask(withName: "photos") {
            UIApplication.shared.endBackgroundTask(task.value)
            task.value = .invalid
        }
        await work()
        if task.value != .invalid { UIApplication.shared.endBackgroundTask(task.value) }
    }

    private func perform(_ id: MoveJob.ID) async {
        await whileLeft {
            var isAsked = true
            if moves.job(id)?.before == nil { isAsked = await remember(id) }
            guard let job = moves.job(id) else { return }
            let photos = open(job), total = job.before?.count ?? 0
            guard isAsked, total > 0 || job.items.isEmpty else {
                // they are there already, or gone: nothing to do and nothing to say
                moves.change(id) { $0.state = .done }
                moves.dismiss(id)
                return
            }

            moves.change(id) { $0.state = .running(WorkProgress(done: total - photos.count, total: total)) }
            do {
                try await work(id, job, photos) { [moves] step in
                    moves.change(id) { $0.state = .running(WorkProgress(done: total - photos.count + step.done, total: total)) }
                }
                finish(id, .done)
            } catch {
                finish(id, .left(Self.reason(of: error)))
                settleMoves()
            }
        }
    }

    /// The photos as they are right before: where each of them goes back to. Those that are there already are none of its business. False: there is nothing to do.
    private func remember(_ id: MoveJob.ID) async -> Bool {
        guard let job = moves.job(id) else { return false }
        var items = job.items
        var album: String?
        if case let .merge(from, into) = job.what {
            // every photo of the album, also what came into it since the app looked last
            await syncAnew()
            // (chosen twice in a hurry: it went into another one already)
            guard self.album(from.path, of: from.library) != nil, from.path != into else { return false }
            items = self.items(inAlbum: from)
            album = into
        } else if case .album(let path) = job.what {
            album = self.album(AlbumPath.spelled(path, like: albums(of: job.library).map(\.path)), of: job.library)?.path
        }

        var before = Dictionary(items.compactMap { item in current(item).map { ($0.id, $0) } }) { first, _ in first }
        switch job.what {
        case .album, .merge: before = before.filter { $0.value.media.albumPath != album }
        case .list(let list):
            let on = ids(on: list)
            before = before.filter { !on.contains($0.value.media.id) }
        case .reject(let wanted): before = before.filter { $0.value.media.isRejected != wanted }
        case .favorite(let wanted): before = before.filter { ($0.value.media.favorite ?? false) != wanted }
        case .trash, .newList, .place: break
        }

        moves.change(id) {
            $0.items = items
            $0.before = before
        }
        return true
    }

    private func work(_ id: MoveJob.ID, _ job: MoveJob, _ photos: [PhotoItem], _ progress: @escaping (WorkProgress) -> Void) async throws {
        let size = Self.pieceSize(of: photos.count)
        switch job.what {
        case .album(let path):
            let album = try await readyAlbum(path, in: job.library)
            moves.change(id) {
                $0.album = album.path
                $0.isNewAlbum = $0.isNewAlbum || album.isNew
            }
            RecentAlbums.remember(album.path, of: job.library, in: store.connection)
            if album.isNew { await refreshAlbums(job.library) }
            try await move(photos, to: album.path, piece: size, progress: progress)
        case let .merge(from, into):
            moves.change(id) { $0.album = into }
            if !photos.isEmpty { try await move(photos, to: into, piece: size, progress: progress) }
            RecentAlbums.remember(into, of: job.library, in: store.connection)
            await dropMerged(from, into: into)
        case .trash:
            try await trash(photos, piece: size, progress: progress)
            moves.trashCounts = [:]
        case .list(let list):
            try await add(photos, to: list)
        case .newList(let name):
            let list = try await createList(name, with: photos, in: job.library, id: job.listID)
            moves.change(id) { $0.list = list }
        case .reject(let rejected):
            try await each(photos, progress) { [self] in try await setRejected($0, rejected) }
        case .favorite(let favorite):
            try await each(photos, progress) { [self] in try await setFavorite($0, favorite) }
        case let .place(album, path):
            // (tried again: it went through, only the answer was lost)
            if !isThrough(job) { try await placeAlbum(album, at: path) }
        }
    }

    /// The marks of many photos: MatPhoto takes one after the other. Four on their way at once, and one that fails keeps none of the others back.
    private func each(_ photos: [PhotoItem], _ progress: (WorkProgress) -> Void, _ change: @escaping @MainActor (PhotoItem) async throws -> Void) async throws {
        var left: Set<String> = []
        var reason: Error?
        for start in stride(from: 0, to: photos.count, by: 4) {
            let part = photos[start..<min(start + 4, photos.count)]
            // (signed out or without a connection the others would fare no better)
            if let reason, MatProblem(reason) == .unreachable || (reason as? MatAPIError)?.needsSignIn == true {
                left.formUnion(part.map(\.id))
                continue
            }

            let tasks = part.map { photo in (photo.id, Task { @MainActor in try await change(photo) }) }
            for (id, task) in tasks {
                do {
                    try await task.value
                } catch {
                    left.insert(id)
                    reason = error
                }
            }
            progress(WorkProgress(done: start + part.count - left.count, total: photos.count))
        }

        if !left.isEmpty { throw WorkLeft(photos: left, total: photos.count, reason: reason.flatMap(ErrorText.of)) }
    }

    /// The album whose photos went into another one goes: MatPhoto takes it away with what the app did not know of it. An older one cannot, there it goes into the
    /// trash – only when nothing lies in it any more.
    private func dropMerged(_ album: AlbumEntry, into other: String) async {
        moves.went["\(album.library)/\(album.path)"] = "\(album.library)/\(other)"
        do {
            try await api.mergeAlbum(album.library, from: album.path, into: other)
            await syncAnew()
            await refreshAlbums(album.library)
        } catch let failure as MatAPIError where failure.status == 404 || failure.status == 405 {
            await trashIfEmpty(album.path, of: album.library)
        } catch {
            // (the photos are where they should be; the empty album stays)
            await syncAnew()
            await refreshAlbums(album.library)
        }

        if self.album(album.path, of: album.library) == nil { moves.follow(from: album.path, to: other, of: album.library, isRenamed: false) }
    }

    /// Puts the folder of an album into the trash when MatPhoto itself says that no photo and no album is in it.
    private func trashIfEmpty(_ path: String, of library: String) async {
        guard !path.isEmpty, let albums = try? await api.albums(library), let album = albums.first(where: { $0.path == path }), album.photoCount == 0,
              !albums.contains(where: { $0.path.hasPrefix(path + "/") }) else {
            await refreshAlbums(library)
            return
        }

        try? await dropAlbum(AlbumEntry(library: library, path: path, photoCount: 0))
    }

    // MARK: - and back

    private func takeBack(_ id: MoveJob.ID) async {
        await whileLeft {
            guard let asked = moves.job(id) else { return }
            switch asked.what {
            // (another device may have moved one of them on: it stays where it is now)
            case .album, .merge: await syncAnew()
            default: break
            }

            guard let job = moves.job(id) else { return }
            let photos = brought(job), total = photos.count
            @MainActor func progress(_ done: Int) -> (WorkProgress) -> Void {
                { [moves] step in moves.change(id) { $0.state = .undoing(WorkProgress(done: done + step.done, total: total)) } }
            }

            progress(0)(WorkProgress(done: 0, total: total))
            do {
                switch job.what {
                case .album, .merge:
                    guard total > 0 else { throw Elsewhere() }
                    try await back(photos, of: job, progress)
                    if job.isNewAlbum, let album = job.album { await trashIfEmpty(album, of: job.library) }
                case .trash:
                    try await outOfTrash(photos, progress(0))
                case .list(let list):
                    try await remove(photos, from: list)
                case .newList:
                    if let list = self.list(of: job) { try await dropList(list) }
                case .reject(true):
                    try await each(photos, progress(0)) { [self] photo in
                        try await changeMarks(photo) { marks in
                            guard marks.isRejected else { return }
                            marks.setRejected(false)
                            // (one that was picked before is picked again)
                            if let flag = photo.media.marks?.flag, flag != "reject" { marks.flag = flag }
                        }
                    }
                case .reject(false):
                    try await each(photos, progress(0)) { [self] in try await setRejected($0, true) }
                case .favorite(let favorite):
                    try await each(photos, progress(0)) { [self] in try await setFavorite($0, !favorite) }
                case let .place(album, path):
                    try await placeAlbum(AlbumEntry(library: album.library, path: path, photoCount: album.photoCount), at: album.path)
                }
                finish(id, .undone)
            } catch {
                finish(id, .stuck(Self.reason(of: error)))
            }
        }
    }

    /// Each photo into the album it came from. One album that fails keeps the others from nothing.
    private func back(_ photos: [PhotoItem], of job: MoveJob, _ progress: (Int) -> (WorkProgress) -> Void) async throws {
        var done = 0
        var failure: Error?
        for (album, items) in Dictionary(grouping: photos, by: job.home).sorted(by: { $0.key < $1.key }) {
            var items = items
            do {
                if album.isEmpty, let first = items.popLast() {
                    // (whether MatPhoto takes something back there: one says it for all)
                    try await move([first], to: album)
                    done += 1
                }

                try await move(items, to: album, piece: Self.pieceSize(of: photos.count), progress: progress(done))
            } catch {
                failure = album.isEmpty && (error as? MatAPIError)?.status == 400 ? NoWayToTop() : error
            }
            done += items.count
        }

        for library in Set(photos.map(\.library)) { await refreshAlbums(library) }
        if let failure { throw failure }
    }

    private func outOfTrash(_ photos: [PhotoItem], _ progress: @escaping (WorkProgress) -> Void) async throws {
        var done = 0
        var missing = 0
        var failure: Error?
        for (library, items) in Dictionary(grouping: photos, by: \.library).sorted(by: { $0.key < $1.key }) {
            do {
                let found = TrashMatch.ids(of: items, in: try await trashItems(of: library))
                // (one that is back already – a second try – is not missed)
                missing += items.filter { found[$0.id] == nil && current($0) == nil }.count
                let before = done
                let ids = items.compactMap { current($0) == nil ? found[$0.id] : nil }
                if !ids.isEmpty {
                    try await restore(ids, in: library) { progress(WorkProgress(done: before + $0.done, total: photos.count)) }
                }
            } catch {
                failure = error
            }
            done += items.count
        }

        moves.trashCounts = [:]
        if let failure { throw failure }
        if missing > 0 { throw Elsewhere() }
    }

    /// A list just made goes again, unless something else came onto it meanwhile.
    private func dropList(_ list: ListEntry) async throws {
        let now = try await api.lists(list.library).first { $0.id == list.list.id }
        guard let now else { return }
        if Set(now.mediaIds) == Set(list.list.mediaIds) {
            try await deleteList(list)
        } else {
            try await remove(list.list.mediaIds.compactMap { index.byID["\(list.library)/\($0)"] }, from: list)
        }
    }

    /// The photos are no longer where the job had brought them.
    private struct Elsewhere: LocalizedError {
        var errorDescription: String? { String(localized: "These photos are somewhere else by now.") }
    }

    /// An older MatPhoto puts nothing back to the top of a library.
    private struct NoWayToTop: LocalizedError {
        var errorDescription: String? { String(localized: "This server puts nothing back to the top of the library.") }
    }

    private static func reason(of error: Error) -> String? {
        (error as? WorkLeft).map(\.reason) ?? ErrorText.of(error)
    }

    // MARK: - the trash of the libraries

    /// How many files lie in the trash of the libraries shown. Nil while nobody has said it.
    var trashCount: Int? {
        let counts = shownLibraries.compactMap { moves.trashCounts[$0.id] }
        return counts.isEmpty ? nil : counts.reduce(0, +)
    }

    /// The libraries whose trash nobody counted yet, or not since something went there: known only once the libraries are.
    var uncountedTrash: [String] {
        shownLibraries.filter { $0.canWrite && moves.trashCounts[$0.id] == nil }.map(\.id)
    }

    /// Counts what lies in the trash of the libraries shown (the pages Albums and the sidebar name the number).
    func countTrash() async {
        for id in uncountedTrash {
            guard let items = try? await trashItems(of: id) else { continue }
            moves.trashCounts[id] = items.count
        }
    }
}
