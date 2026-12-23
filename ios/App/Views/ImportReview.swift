import MatKit
import SwiftUI

/// One review of MatPhoto's import, shared by its pages (the groups, a group with all its files, the viewer): what MatPhoto answered and what the
/// person changed and has not sent yet. Every edit marks it `edited`; the edits go to MatPhoto with `decide` (start false) before a move or a merge and
/// when a page of the review goes (`saveIfEdited`), one save after the other. Move and merge answer the whole review, which then replaces what is shown.
/// A save refused after every page went is kept with its edits (`ImportUnsaved`): the page that stays says so, opening the review again shows them.
@MainActor
@Observable
final class ImportReview {
    let token: String
    let api: PhotoAPI
    private(set) var targets: [ImportSources.Target]

    private(set) var run: ImportRun?
    private(set) var groups: [ImportGroup] = []
    private(set) var targetLibrary: String?
    private(set) var targetFolder = ""
    /// New albums go into a folder of their year (nil: this MatPhoto does not offer it).
    private(set) var targetYears: Bool?
    /// Changed here and not sent yet.
    private(set) var edited = false
    /// A request that changes the review is under way (start, move, merge): the pages wait for it.
    private(set) var busy = false
    /// What went wrong, for an alert; `failedGroup` the group a refusal names (`group:<id>`).
    var failure: String?
    private(set) var failedGroup: String?
    /// MatPhoto works on it and did not answer the last time; it is asked again.
    private(set) var isCutOff = false
    /// The first load failed: nothing to show.
    private(set) var loadFailure: String?
    /// The libraries to import into could not be read.
    private(set) var targetsFailure: String?
    /// The pages of the review shown, the top one last: only it shows `failure` (the review, a group, the viewer).
    private(set) var pages: [String] = []
    /// How fast MatPhoto works on it, for the time that is left.
    private(set) var pace = ImportPace()

    /// Once, when the import is done; set again by the page that opens a review kept with refused edits.
    @ObservationIgnored var onImported: () -> Void
    /// How long it waits before it asks again while MatPhoto works on it.
    @ObservationIgnored var pause: Duration = .seconds(2)
    /// Counts the edits: an answer to a save keeps what was changed while it was under way.
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private var lastSave: Task<Bool, Never>?
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var importedSent = false
    /// The version of the review the person sees and changes (`ImportRun.version`). One read while edits wait does not become it: the edits were made on
    /// the older one, and MatPhoto has to say so.
    @ObservationIgnored private var version: String?
    /// The decisions whose answer got lost: the one MatPhoto has after all is ours, not somebody else's change.
    @ObservationIgnored private var unanswered: [ImportDecision] = []
    /// How often the review was replaced by what somebody else made of it: a start asked for before that is off.
    @ObservationIgnored private var replaced = 0

    init(token: String, api: PhotoAPI, targets: [ImportSources.Target] = [], onImported: @escaping () -> Void = {}) {
        self.token = token
        self.api = api
        self.targets = targets
        self.onImported = onImported
    }

    // MARK: - what the pages read

    /// This MatPhoto moves and merges, skips single files and has previews (an older one: none of it).
    var canSort: Bool { run?.canSort == true }
    /// Single files may be skipped (not for an upload into the data volume, whose files would be lost).
    var canSkipFiles: Bool { run?.canSkip == true }

    /// The words of the group action `skip`: "Don't import" where a skipped file would be lost.
    var skipTitle: String {
        run?.canSkip == false ? String(localized: "Don't import") : String(localized: "Skip")
    }

    func group(_ id: String) -> ImportGroup? {
        groups.first { $0.id == id }
    }

    /// The existing album a group goes into; nil: a new one.
    func albumText(of group: ImportGroup) -> String? {
        guard let album = group.existingAlbum else { return nil }
        let choices = run?.albumChoices ?? []
        return choice(of: album)?.place(among: choices, libraries: targets) ?? album.path ?? album.id
    }

    /// The album among those MatPhoto offers.
    func choice(of album: ImportAlbumRef) -> ImportAlbumChoice? {
        run?.albumChoices?.first { album.isSame($0.id, library: $0.library, path: $0.path) }
    }

    /// The albums MatPhoto offers beside a new one: those near the dates of the import, and those used last.
    var nearAlbums: [ImportAlbumChoice] { (run?.albumChoices ?? []).filter { $0.recent != true } }
    var recentAlbums: [ImportAlbumChoice] { (run?.albumChoices ?? []).filter { $0.recent == true } }
    /// Any album can be chosen, not only those.
    var takesAnyAlbum: Bool { canSort && run?.takesAnyAlbum == true && targetLibrary != nil }

    /// Every album of the library the import goes to, for the picker. (Not the folders that only hold albums: MatPhoto refuses them as the album of a group.)
    func albums() async throws -> [AlbumEntry] {
        guard let library = targetLibrary else { return [] }
        var albums = LibraryIndex.folders(of: library, albums: try await api.albums(library)).filter(\.isAlbum)
        LibraryIndex.sort(&albums)
        return albums
    }

    /// What the picker of albums shows for some files: their days, and as paths of that library the albums that fit them and those used last.
    func hints(for ids: [String]) -> (days: [String], fitting: [String], recent: [String]) {
        func paths(_ choices: [ImportAlbumChoice]) -> [String] { choices.filter { $0.library == targetLibrary }.compactMap(\.path) }
        let wanted = Set(ids)
        return (groups.flatMap(\.items).filter { wanted.contains($0.id) }.compactMap { $0.takenDate.map { String($0.prefix(10)) } }, paths(nearAlbums), paths(recentAlbums))
    }

    /// A file of the review with its group.
    func entry(_ id: String) -> (item: ImportItem, group: ImportGroup)? {
        for group in groups {
            if let item = group.items.first(where: { $0.id == id }) {
                return (item, group)
            }
        }

        return nil
    }

    /// The files of "Clean up" (an import rule names them, not dismissed), by the reason of their rule.
    var cleanup: [(reason: String, entries: [(item: ImportItem, group: ImportGroup)])] {
        let files = groups.flatMap { group in group.items.filter(\.isCleanup).map { (item: $0, group: group) } }
        let reasons = Dictionary(grouping: files, by: { $0.item.rule?.reason ?? "" })
        return reasons.keys.sorted().map { (reason: $0, entries: reasons[$0] ?? []) }
    }

    func cleanupEntries(_ reason: String) -> [(item: ImportItem, group: ImportGroup)] {
        cleanup.first { $0.reason == reason }?.entries ?? []
    }

    /// "Import" may start (as MatPhoto): a file is imported, rejected or discarded – or nothing is left to decide (everything is in the library
    /// already), or the files lie in an import folder: what is not imported waits there for the person (every album skipped too; the duplicates go into
    /// the trash).
    var canStart: Bool {
        groups.isEmpty || run?.inbox == true || groups.contains { group in group.items.contains { group.acts(on: $0) } }
    }

    /// What may become of a file (the menu of a tile, the viewer) – also in a skipped album: Import or Reject there imports the file out of it.
    func actions(for item: ImportItem, in group: ImportGroup) -> [ImportFileAction] {
        var actions: [ImportFileAction] = [.include, .reject, .discard]
        if canSkipFiles {
            actions.append(.skip)
        }

        if item.fate != nil || item.rule?.dismissed == true {
            actions.append(.asAlbum)
        }

        return actions
    }

    func pageShown(_ page: String) {
        pages.removeAll { $0 == page }
        pages.append(page)
    }

    func pageGone(_ page: String) {
        pages.removeAll { $0 == page }
    }

    // MARK: - edits (sent with the next save)

    func setName(_ name: String, of id: String) {
        edit(id) { group in
            guard group.name != name else { return false }
            group.name = name
            return true
        }
    }

    /// The action of a group: `import`, `reject`, `discard`, or `skip` (the group stays out; its fate is kept).
    func setAction(_ action: String, of id: String) {
        edit(id) { group in
            guard group.action != action else { return false }
            if action == "skip" {
                group.include = false
            } else {
                group.include = true
                group.fate = action
            }
            return true
        }
    }

    /// The album of a group: an existing one (`albumChoices`), nil = a new album.
    func setAlbum(_ choice: ImportAlbumChoice?, of id: String) {
        edit(id) { group in
            guard group.existingAlbum?.id != choice?.id else { return false }
            group.existingAlbum = choice.map { ImportAlbumRef(id: $0.id, library: $0.library, path: $0.path) }
            return true
        }
    }

    /// Any album of the library the import goes to, as the picker names it: one MatPhoto offers by its id, one that is there by its place; a name that is
    /// not there yet is a new album (made at once when it lies elsewhere than the new albums of this import).
    func setAlbum(path: String, among albums: [AlbumEntry], of id: String) async {
        guard let library = targetLibrary else { return }
        let path = AlbumPath.spelled(path, like: albums.map(\.path))
        if let choice = run?.albumChoices?.first(where: { $0.library == library && $0.path == path }) {
            setAlbum(choice, of: id)
            return
        }

        if !albums.contains(where: { $0.path == path }) {
            if !path.contains("/"), targetFolder.isEmpty, targetYears != true {
                edit(id) { group in
                    group.existingAlbum = nil
                    group.name = path
                    return true
                }
                return
            }

            do {
                try await api.createAlbum(library, path: path)
            } catch {
                report(error)
                return
            }
        }

        edit(id) { group in
            group.existingAlbum = ImportAlbumRef(id: "", library: library, path: path)
            return true
        }
    }

    func setTargetLibrary(_ library: String) {
        guard library != targetLibrary else { return }
        targetLibrary = library
        changed()
    }

    func setTargetFolder(_ folder: String) {
        guard folder != targetFolder else { return }
        targetFolder = folder
        changed()
    }

    func setTargetYears(_ on: Bool) {
        guard targetYears != nil, on != targetYears else { return }
        targetYears = on
        changed()
    }

    /// What becomes of files: their own fate (nil: as their group); `dismissed` true takes them out of "Clean up", false puts them back, nil leaves it.
    func apply(_ action: ImportFileAction, to ids: [String]) {
        switch action {
        case .include: setFate("import", of: ids, dismissed: true)
        case .reject: setFate("reject", of: ids, dismissed: nil)
        case .discard: setFate("discard", of: ids, dismissed: nil)
        case .skip: setFate("skip", of: ids, dismissed: nil)
        case .asAlbum: setFate(nil, of: ids, dismissed: false)
        }
    }

    /// Every file of "Clean up": discarded, rejected, or kept (out of "Clean up", as its album).
    func setCleanup(_ fate: String?, keep: Bool = false) {
        for g in groups.indices {
            for i in groups[g].items.indices where groups[g].items[i].isCleanup {
                groups[g].items[i].fate = keep ? nil : fate
                if keep {
                    groups[g].items[i].rule?.dismissed = true
                }
            }
        }

        changed()
    }

    private func setFate(_ fate: String?, of ids: [String], dismissed: Bool?) {
        let chosen = Set(ids)
        for g in groups.indices {
            for i in groups[g].items.indices where chosen.contains(groups[g].items[i].id) {
                groups[g].items[i].fate = fate
                if let dismissed, groups[g].items[i].rule != nil {
                    groups[g].items[i].rule?.dismissed = dismissed
                }
                // Reject chosen in a skipped album for a file its rule rejected: the person's own, so it is imported out of the album (MatPhoto keeps a
                // fate its rule gave waiting with the album) – the rule is taken back
                if !groups[g].include && groups[g].items[i].ruleGave && fate == "reject" {
                    groups[g].items[i].rule?.dismissed = true
                }
            }
        }

        changed()
    }

    private func edit(_ id: String, _ change: (inout ImportGroup) -> Bool) {
        guard let index = groups.firstIndex(where: { $0.id == id }) else { return }
        var group = groups[index]
        if change(&group) {
            groups[index] = group
            changed()
        }
    }

    private func changed() {
        edited = true
        revision += 1
    }

    // MARK: - talking to MatPhoto

    /// The page shows: read the review (again every two seconds while MatPhoto works on it) and, once, the libraries to import into.
    func appeared() {
        watch()
        if targets.isEmpty && targetsFailure == nil {
            Task { await loadTargets() }
        }
    }

    /// The page goes (closed, left, or covered by a page of a group): stop reading, keep what was changed.
    func disappeared() {
        stopWatching()
        saveIfEdited()
    }

    /// Reads the review while MatPhoto works on it; never twice at the same time.
    func watch() {
        guard pollTask == nil else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let goesOn = await self.refresh()
                guard goesOn, !Task.isCancelled, self.run?.isWorking == true else { break }
                try? await Task.sleep(for: self.pause)
            }

            if !Task.isCancelled {
                self?.pollTask = nil
            }
        }
    }

    /// The person wants it once more after it could not be read at all.
    func readAgain() {
        loadFailure = nil
        watch()
    }

    func stopWatching() {
        pollTask?.cancel()
        pollTask = nil
    }

    /// Reads the review. While MatPhoto works on it an answer that does not come is only noted (`isCutOff`) and asked for again: a dialog for each of them, every
    /// two seconds, covered the page until the connection was back. False: MatPhoto has refused it, there is no point in asking on.
    @discardableResult
    func refresh() async -> Bool {
        do {
            take(try await api.importRun(token))
            isCutOff = false
        } catch {
            guard let text = ErrorText.of(error) else { return false }
            if run?.isWorking == true && Self.passes(error) {
                isCutOff = true
                return true
            }

            isCutOff = false
            if run == nil {
                loadFailure = text
            } else {
                failure = text
            }

            return false
        }

        return true
    }

    /// Nothing is wrong with the import: no connection for the moment, or a server that restarts.
    private static func passes(_ error: Error) -> Bool {
        switch MatProblem(error) {
        case .unreachable, .busy, .otherService: true
        default: ((error as? MatAPIError)?.status ?? 0) >= 500
        }
    }

    private func loadTargets() async {
        do {
            targets = try await api.importSources().targets
            if targetLibrary == nil || !targets.contains(where: { $0.id == targetLibrary }) {
                targetLibrary = run?.target?.library ?? targets.first?.id
            }
        } catch {
            targetsFailure = ErrorText.of(error)
        }
    }

    /// Saves what was changed (the review stays open), not waiting for it: the page may go meanwhile.
    func saveIfEdited() {
        guard edited, run?.state == "review" else { return }
        Task { await flush() }
    }

    /// Sends what was changed and not sent yet (`decide`, start false) – after a save under way; false when MatPhoto refused it.
    @discardableResult
    func flush() async -> Bool {
        let previous = lastSave
        let save = Task { () -> Bool in
            _ = await previous?.value
            return await self.sendEdits()
        }
        lastSave = save
        return await save.value
    }

    private func sendEdits() async -> Bool {
        guard edited, run?.state == "review" else { return true }
        let sent = revision
        do {
            let fresh = try await decide(start: false)
            if revision == sent {
                accept(fresh)
            } else {
                run = fresh
                version = fresh.version
            }
            return true
        } catch {
            if Self.isChangedElsewhere(error) {
                await showCurrent(error)
                return false
            }

            report(error)
            // every page of the review went (closed, left): nobody sees `failure` – the page that stays says it, the edits are kept for the next opening
            if pages.isEmpty {
                ImportUnsaved.shared.refused(self, error: error)
            }
            return false
        }
    }

    /// The decision as it is now. A save whose answer got lost made another version of the review: when MatPhoto has just what was sent, it was ours, and this
    /// one follows it.
    private func decide(start: Bool) async throws -> ImportRun {
        let decision = decision(start: start)
        do {
            let fresh = try await api.decide(token, decision)
            unanswered = []
            return fresh
        } catch {
            if Self.isChangedElsewhere(error), !unanswered.isEmpty, let fresh = try? await api.importRun(token), unanswered.contains(where: { $0.isKept(in: fresh) }) {
                unanswered = []
                version = fresh.version
                return try await decide(start: start)
            }

            if Self.passes(error) { unanswered.append(decision) }
            throw error
        }
    }

    /// Somebody else changed the review meanwhile (the web, another device).
    static func isChangedElsewhere(_ error: Error) -> Bool {
        guard let error = error as? MatAPIError else { return false }
        return error.status == 409 && error.field == "version"
    }

    static let changedElsewhere = String(localized: "Somebody else changed this import. You see it as it is now.")

    /// The review as it is now instead of what was changed here, with one sentence: never half of each. Not to be read just now: the edits stay, and the
    /// next save asks again.
    private func showCurrent(_ error: Error) async {
        guard let fresh = try? await api.importRun(token) else {
            report(error)
            return
        }

        unanswered = []
        replaced += 1
        accept(fresh)
        if fresh.isWorking { watch() }
        guard fresh.state == "review" else { return }
        if pages.isEmpty {
            ImportUnsaved.shared.notice = .init(message: Self.changedElsewhere, kept: false)
        } else {
            failure = Self.changedElsewhere
        }
    }

    /// "Import": the decision with `start` – MatPhoto imports, the page follows it.
    func start() {
        guard !busy else { return }
        busy = true
        failedGroup = nil
        let seen = replaced
        Task {
            defer { busy = false }
            _ = await lastSave?.value
            // (the save under way brought what somebody else decided: the person has not seen it, nothing is imported)
            guard replaced == seen else { return }
            do {
                accept(try await decide(start: true))
            } catch where Self.isChangedElsewhere(error) {
                await showCurrent(error)
            } catch {
                // the answer may be all that got lost: MatPhoto knows whether it imports (the review stayed as it was, and starting once more was refused)
                await refresh()
                if run?.state == "review" {
                    report(error)
                }
            }

            if run?.isWorking == true {
                watch()
            }
        }
    }

    /// Files into another group, or into a new one (`group` nil; `name` nil: MatPhoto's suggestion).
    @discardableResult
    func move(_ ids: [String], to group: String?, name: String? = nil) async -> Bool {
        let name = name.map { $0.trimmingCharacters(in: .whitespaces) }.flatMap { $0.isEmpty ? nil : $0 }
        return await change { [api, token] version in try await api.moveImportItems(token, ImportMove(items: ids, group: group, name: name, version: version)) }
    }

    /// Files into an album that is there: with those that go there already, else as a group of their own that goes there. (Never with a group that is skipped,
    /// rejected or discarded: they would share its fate.)
    @discardableResult
    func move(_ ids: [String], toAlbum album: ImportAlbumRef) async -> Bool {
        guard let first = ids.first else { return false }
        if let group = groups.first(where: { $0.action == "import" && $0.existingAlbum?.isSame(album.id, library: album.library, path: album.path) == true }) {
            let there = Set(group.items.map(\.id))
            let others = ids.filter { !there.contains($0) }
            return others.isEmpty ? true : await move(others, to: group.id)
        }

        let name = album.path?.split(separator: "/").last.map(String.init)
        guard await move(ids, to: nil, name: name), let made = entry(first)?.group.id else { return false }
        edit(made) { group in
            group.existingAlbum = album
            return true
        }
        return await flush()
    }

    /// The same with the album the picker names.
    @discardableResult
    func move(_ ids: [String], toAlbum path: String, among albums: [AlbumEntry]) async -> Bool {
        guard let library = targetLibrary else { return false }
        let path = AlbumPath.spelled(path, like: albums.map(\.path))
        if let choice = run?.albumChoices?.first(where: { $0.library == library && $0.path == path }) {
            return await move(ids, toAlbum: ImportAlbumRef(id: choice.id, library: choice.library, path: choice.path))
        }

        if !albums.contains(where: { $0.path == path }) {
            do {
                try await api.createAlbum(library, path: path)
            } catch {
                report(error)
                return false
            }
        }

        return await move(ids, toAlbum: ImportAlbumRef(id: "", library: library, path: path))
    }

    /// Every file of a group into another; the group is gone then.
    @discardableResult
    func merge(_ group: String, into: String) async -> Bool {
        await change { [api, token] version in try await api.mergeImportGroups(token, ImportMerge(group: group, into: into, version: version)) }
    }

    func cancelImport() {
        Task {
            do {
                try await api.cancelImport(token)
                edited = false
                ImportUnsaved.shared.forget(token)
            } catch {
                // (the import is still there, and so is what was changed in it)
                report(error)
            }

            await refresh()
        }
    }

    /// A move or a merge: the edits first, then the call, whose answer replaces the review; a refusal reads the review again.
    private func change(_ call: @escaping (String?) async throws -> ImportRun) async -> Bool {
        guard !busy else { return false }
        busy = true
        failedGroup = nil
        defer { busy = false }
        guard await flush() else { return false }
        do {
            accept(try await call(version))
            return true
        } catch where Self.isChangedElsewhere(error) {
            await showCurrent(error)
            return false
        } catch {
            report(error)
            await refresh()
            return false
        }
    }

    private func decision(start: Bool) -> ImportDecision {
        // (a folder typed here gets a name MatPhoto takes, the one it named itself stays as it is)
        let kept = run?.target?.folder ?? ""
        let folder = AlbumPath.isSame(targetFolder, kept) ? kept : AlbumPath.named(targetFolder)
        return ImportDecision.of(groups: groups, target: .init(library: targetLibrary, folder: folder, yearFolders: targetYears), start: start, version: version)
    }

    /// What MatPhoto answered while reading: what the person changed and has not sent stays.
    private func take(_ fresh: ImportRun) {
        let entersReview = run?.state != "review" && fresh.state == "review"
        if entersReview || !edited || fresh.state != "review" {
            accept(fresh)
        } else {
            run = fresh
        }

        if fresh.isWorking {
            pace.heard(done: fresh.done)
        } else {
            pace.forget()
        }
    }

    /// The answer of MatPhoto replaces the review (edits kept after a refusal are gone then).
    private func accept(_ fresh: ImportRun) {
        run = fresh
        groups = fresh.groups
        targetLibrary = fresh.target?.library ?? targetLibrary ?? targets.first?.id
        targetFolder = fresh.target?.folder ?? ""
        targetYears = fresh.target?.yearFolders
        version = fresh.version
        edited = false
        ImportUnsaved.shared.forget(token)
        loadFailure = nil
        if fresh.state == "done" && !importedSent {
            importedSent = true
            onImported()
        }
    }

    private func report(_ error: Error) {
        guard let text = ErrorText.of(error) else { return }
        failure = text
        // "group:<id>": the group the refusal is about
        if let field = (error as? MatAPIError)?.field, field.hasPrefix("group:") {
            failedGroup = String(field.dropFirst("group:".count))
        }
    }
}

/// What becomes of a file of the review.
enum ImportFileAction: String, Identifiable, CaseIterable {
    case include, reject, discard, skip, asAlbum

    var id: String { rawValue }

    var title: String {
        switch self {
        case .include: String(localized: "Add to library")
        case .reject: String(localized: "Reject")
        case .discard: String(localized: "Discard")
        case .skip: String(localized: "Skip")
        case .asAlbum: String(localized: "As the album")
        }
    }

    var icon: String {
        switch self {
        case .include: "checkmark.circle"
        case .reject: "hand.thumbsdown"
        case .discard: "trash"
        case .skip: "forward.end"
        case .asAlbum: "arrow.uturn.backward"
        }
    }

    /// The fate a file shows when it has this action (`asAlbum` has none).
    var fate: String? {
        switch self {
        case .include: "import"
        case .reject: "reject"
        case .discard: "discard"
        case .skip: "skip"
        case .asAlbum: nil
        }
    }
}

/// The pages of a review: a group with all its files, the files of one reason of "Clean up".
enum ImportPage: Hashable {
    case group(String)
    case cleanup(String)
}

extension ImportGroup {
    /// The name shown (a group without one: "Untitled").
    var title: String {
        let name = name.trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? String(localized: "Untitled") : name
    }

    /// The days of its files, `1 Dec 2026 – 3 Dec 2026`.
    var days: String? {
        guard let start = startDate.flatMap(ImportGroup.day) else { return nil }
        guard let end = endDate.flatMap(ImportGroup.day), end != start else { return start }
        return "\(start) – \(end)"
    }

    /// Dates · place · number of files.
    var details: String {
        var parts: [String] = []
        if let days {
            parts.append(days)
        }

        if let place, !place.isEmpty {
            parts.append(place)
        }

        // (a MatPhoto that joins the two files of a Live Photo counts photos)
        if items.contains(where: { $0.live != nil }) {
            parts.append(String(localized: "\(items.count) photos"))
        } else {
            parts.append(items.count == 1 ? String(localized: "1 file") : String(localized: "\(items.count) files"))
        }
        return parts.joined(separator: " · ")
    }

    static func day(_ text: String) -> String? {
        CameraTime.day(text)?.formatted(CameraTime.style(date: .abbreviated, time: .omitted))
    }
}

/// The words and the colour of an action of a group or a file.
@MainActor
enum ImportActionStyle {
    /// `file`: the words of a single file ("Reject" instead of "Add as rejected").
    static func title(_ action: String, review: ImportReview, file: Bool = false) -> String {
        switch action {
        case "reject": file ? String(localized: "Reject") : String(localized: "Add as rejected")
        case "discard": String(localized: "Discard")
        case "skip": review.skipTitle
        default: String(localized: "Add to library")
        }
    }

    static func color(_ action: String) -> Color {
        switch action {
        case "reject": MatTheme.warningText
        case "discard": MatTheme.errorText
        case "skip": .secondary
        default: MatTheme.orchidText
        }
    }
}

/// The action of a group as a small capsule.
struct ImportActionChip: View {
    let action: String
    let review: ImportReview
    var file = false

    var body: some View {
        Text(ImportActionStyle.title(action, review: review, file: file))
            .font(.caption.weight(.medium))
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .foregroundStyle(ImportActionStyle.color(action))
            .background(ImportActionStyle.color(action).opacity(0.14), in: Capsule())
    }
}

/// The thumbnail of a file of the review with what becomes of it: rejected dimmed with an X, discarded red with a bin, skipped dimmed.
struct ImportThumbnail: View {
    let review: ImportReview
    let item: ImportItem
    let fate: String

    var body: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if item.hasThumb == false {
                    Rectangle()
                        .fill(Color(.secondarySystemFill))
                        .overlay {
                            Image(systemName: item.kind == "video" ? "video" : "photo")
                                .foregroundStyle(.secondary)
                        }
                } else {
                    AuthImage(request: review.api.importThumb(review.token, item.id), key: "import/\(review.token)/\(item.id)", maxPixel: 240, keep: false)
                }
            }
            .clipped()
            .overlay {
                switch fate {
                case "reject":
                    Color.black.opacity(0.45)
                    Image(systemName: "xmark").font(.title3.bold()).foregroundStyle(.white)
                case "discard":
                    Color.red.opacity(0.5)
                    Image(systemName: "trash").font(.title3.bold()).foregroundStyle(.white)
                case "skip":
                    Color(.systemBackground).opacity(0.55)
                    Image(systemName: "forward.end").font(.title3.bold()).foregroundStyle(.secondary)
                default:
                    EmptyView()
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if item.kind == "video" {
                    Image(systemName: "play.fill").font(.caption2).foregroundStyle(.white).padding(4).shadow(radius: 1)
                } else if item.live == true {
                    Image(systemName: "livephoto").font(.caption2).foregroundStyle(.white).padding(4).shadow(radius: 1)
                }
            }
            .accessibilityElement()
            .accessibilityLabel(item.live == true ? String(localized: "\(item.fileName), Live Photo") : item.fileName)
            .accessibilityValue(ImportThumbnail.fateText(fate))
    }

    static func fateText(_ fate: String) -> String {
        switch fate {
        case "reject": String(localized: "will be rejected")
        case "discard": String(localized: "will be discarded")
        case "skip": String(localized: "will be skipped")
        default: ""
        }
    }
}

/// "Move to …": the other groups by name (their days below), the albums that are there, and a new album of the files.
struct ImportMoveMenu: View {
    let review: ImportReview
    let ids: [String]
    /// The group the files are in (left out of the list), nil when they come from several.
    let from: String?
    /// "Other album …": the picker, opened by the page (this menu is gone by then).
    let otherAlbum: () -> Void
    let newAlbum: () -> Void
    /// A long review has a hundred of them: a menu shows the first, the albums near the files.
    private static let most = 12

    /// The groups nearest to the one the files are in, or the first of them (`beside`): what belongs together lies side by side.
    static func near(_ groups: [ImportGroup], to from: String?, beside: String? = nil) -> [ImportGroup] {
        let others = groups.filter { $0.id != from }
        guard others.count > most, let place = groups.firstIndex(where: { $0.id == from ?? beside }) else { return Array(others.prefix(most)) }
        let start = min(max(0, place - most / 2), others.count - most)
        return Array(others[start ..< start + most])
    }

    var body: some View {
        Menu {
            Section("Albums of this import") {
                ForEach(Self.near(review.groups, to: from, beside: from == nil ? ids.first.flatMap { review.entry($0)?.group.id } : nil)) { into($0) }
                // (those further away, in a menu of their own)
                if review.groups.count > Self.most + 1 {
                    Menu("All albums") {
                        ForEach(review.groups.filter { $0.id != from }) { into($0) }
                    }
                }
            }

            ImportAlbumChoices(review: review) { choice in
                Task { await review.move(ids, toAlbum: ImportAlbumRef(id: choice.id, library: choice.library, path: choice.path)) }
            }

            Section {
                if review.takesAnyAlbum {
                    Button("Other album …", systemImage: "rectangle.stack") { otherAlbum() }
                        .accessibilityIdentifier("importMoveOther")
                }
                Button(ids.count > 1 ? String(localized: "New album from selection …") : String(localized: "New album …"), systemImage: "plus") {
                    newAlbum()
                }
            }
        } label: {
            Label("Move to", systemImage: "folder")
        }
        .disabled(ids.isEmpty || review.busy)
        .accessibilityIdentifier("importMove")
    }

    private func into(_ group: ImportGroup) -> some View {
        Button {
            Task { await review.move(ids, to: group.id) }
        } label: {
            Text(group.title)
            if let days = group.days {
                Text(days)
            }
        }
    }
}

/// The albums MatPhoto offers, in a menu: those near the dates of the import, and those used last.
struct ImportAlbumChoices: View {
    let review: ImportReview
    let choose: (ImportAlbumChoice) -> Void

    var body: some View {
        // (an older MatPhoto sends the albums of any date among them)
        part(review.run?.takesAnyAlbum == true ? String(localized: "Fits the date") : String(localized: "Albums"), review.nearAlbums)
        part(String(localized: "Used last"), review.recentAlbums)
    }

    @ViewBuilder
    private func part(_ title: String, _ albums: [ImportAlbumChoice]) -> some View {
        if !albums.isEmpty {
            Section(title) {
                ForEach(albums) { album in
                    Button(album.label(among: review.run?.albumChoices ?? [], libraries: review.targets)) { choose(album) }
                }
            }
        }
    }
}

/// "Other album …": every album of the library the import goes to (`AlbumPicker`), read when it opens.
struct ImportAlbumSheet: ViewModifier {
    @Binding var isOpen: Bool
    let review: ImportReview
    /// The files that go there.
    let files: [String]
    /// The path chosen, with the albums it was chosen from.
    let choose: (String, [AlbumEntry]) -> Void

    func body(content: Content) -> some View {
        content.sheet(isPresented: $isOpen) {
            Loader(review: review, files: files, choose: choose)
        }
    }

    private struct Loader: View {
        let review: ImportReview
        let files: [String]
        let choose: (String, [AlbumEntry]) -> Void
        @Environment(AppModel.self) private var model
        @State private var albums: [AlbumEntry]?
        @State private var failure: String?
        @Environment(\.dismiss) private var dismiss

        var body: some View {
            if let albums {
                let hints = review.hints(for: files)
                AlbumPicker(albums: albums, recent: hints.recent, fitting: hints.fitting, days: hints.days,
                            dateFormat: review.targetLibrary.flatMap { model.library?.dateFormat(of: $0) }) { choose($0, albums) }
            } else {
                NavigationStack {
                    Group {
                        if let failure {
                            FailedPage(title: String(localized: "That did not work"), text: failure) { await load() }
                        } else {
                            ProgressView()
                        }
                    }
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel") { dismiss() }
                        }
                    }
                }
                .task { await load() }
            }
        }

        private func load() async {
            failure = nil
            do {
                albums = try await review.albums()
            } catch {
                failure = ErrorText.of(error)
            }
        }
    }
}

/// The menu of one file (a long press on its tile): its name, the reason of its rule, what may become of it, "Move to …".
struct ImportFileMenu: View {
    let review: ImportReview
    let item: ImportItem
    let group: ImportGroup
    let otherAlbum: () -> Void
    let newAlbum: () -> Void

    var body: some View {
        Text(item.fileName)
        if let rule = item.rule, !rule.dismissed {
            Text(rule.reason)
        }

        ForEach(review.actions(for: item, in: group)) { action in
            if action == .discard {
                // (in a menu iOS draws the bin in the colour of the app, beside the red word)
                button(action).tint(.red)
            } else {
                button(action)
            }
        }

        if review.canSort {
            ImportMoveMenu(review: review, ids: [item.id], from: group.id, otherAlbum: otherAlbum, newAlbum: newAlbum)
        }
    }

    private func button(_ action: ImportFileAction) -> some View {
        Button(role: action == .discard ? .destructive : nil) {
            review.apply(action, to: [item.id])
        } label: {
            Label(action.title, systemImage: action.icon)
        }
        .disabled(review.busy)
        .accessibilityIdentifier("importFile.\(action.rawValue)")
    }
}

/// "That did not work" of the review, on the page on top only (`ImportReview.pages`).
struct ImportFailureAlert: ViewModifier {
    let review: ImportReview
    let page: String

    func body(content: Content) -> some View {
        content
            .alert("That did not work", isPresented: Binding(get: { review.failure != nil && review.run != nil && review.pages.last == page },
                                                             set: { if !$0 { review.failure = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(review.failure ?? "")
            }
            .onAppear { review.pageShown(page) }
            .onDisappear { review.pageGone(page) }
    }
}

/// Reviews left with edits MatPhoto refused to save (the save when the last page of the review went): kept with the edits until they are saved, the
/// review is cancelled or done – opening the review again (by its token) shows them with the refusal –, and the refusal for the page that stays
/// (`ImportUnsavedAlert`).
@MainActor
@Observable
final class ImportUnsaved {
    static let shared = ImportUnsaved()

    struct Notice: Equatable {
        let message: String
        /// The edits are kept (not when the review is no longer open).
        let kept: Bool
    }

    /// The refusal to show.
    var notice: Notice?
    /// The import sheet is open: it shows the notice, else the tabs do.
    var sheetShown = false
    @ObservationIgnored private var reviews: [String: ImportReview] = [:]

    /// The review of this token kept with its edits.
    func kept(_ token: String) -> ImportReview? {
        reviews[token]
    }

    func refused(_ review: ImportReview, error: Error) {
        guard let text = ErrorText.of(error) else { return }
        let status = (error as? MatAPIError)?.status
        // not in review any more (409) or gone (404): nothing to keep
        let keep = status != 409 && status != 404
        if keep {
            reviews[review.token] = review
        }

        notice = Notice(message: text, kept: keep)
    }

    func forget(_ token: String) {
        reviews[token] = nil
    }
}

/// "Changes not saved" (`ImportUnsaved`) on the page that stays: the import sheet while it is open (`sheet`), else the tabs.
struct ImportUnsavedAlert: ViewModifier {
    let sheet: Bool

    func body(content: Content) -> some View {
        let unsaved = ImportUnsaved.shared
        let shown = unsaved.notice != nil && unsaved.sheetShown == sheet
        content
            .alert("Changes not saved", isPresented: Binding(get: { shown }, set: { if !$0 { unsaved.notice = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(Self.message(unsaved.notice))
            }
            .onAppear {
                if sheet { unsaved.sheetShown = true }
            }
            .onDisappear {
                if sheet { unsaved.sheetShown = false }
            }
    }

    /// MatPhoto's words, and that the edits wait for the review when they are kept.
    static func message(_ notice: ImportUnsaved.Notice?) -> String {
        guard let notice else { return "" }
        return notice.kept ? String(localized: "\(notice.message)\n\nYour changes are kept until you continue the review.") : notice.message
    }
}

/// The name of a new album of chosen files (empty: MatPhoto's suggestion).
struct ImportNewAlbumAlert: ViewModifier {
    @Binding var files: [String]?
    let review: ImportReview
    var done: () -> Void = {}

    @State private var name = ""

    func body(content: Content) -> some View {
        content
            .alert("New album", isPresented: Binding(get: { files != nil }, set: { if !$0 { files = nil } })) {
                TextField("Album name", text: $name)
                Button("Create") {
                    let ids = files ?? []
                    let chosen = name
                    files = nil
                    Task {
                        if await review.move(ids, to: nil, name: chosen) {
                            done()
                        }
                    }
                }
                Button("Cancel", role: .cancel) { files = nil }
            }
            .onChange(of: files == nil) { _, closed in
                if !closed { name = "" }
            }
    }
}
