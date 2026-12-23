import Foundation

/// What the bar at the bottom of every page says of a job (`PhotoMoves`): one sentence and the button that helps.
struct MoveNote: Equatable {
    enum Button: Equatable {
        case undo
        case tryAgain
    }

    let id: UUID
    let text: String
    /// Why something is left, in the words for the person.
    var detail: String?
    var isRunning = false
    /// How far it is (nil: nobody knows).
    var progress: Double?
    var button: Button?
    /// Where a tap on the text leads.
    var album: AlbumEntry?
    var isProblem = false
}

extension PhotoLibrary {
    var moveNote: MoveNote? {
        guard let job = moves.shown else { return nil }
        let total = job.before?.count ?? job.items.count
        switch job.state {
        case .waiting:
            return MoveNote(id: job.id, text: job.beginning(total), isRunning: true)
        case .running(let step):
            // (the first photos have not arrived: what it is about)
            let text = step.done == 0 || step.total < 2 ? job.beginning(total) : job.going(step)
            return MoveNote(id: job.id, text: text, isRunning: true, progress: step.total > 1 ? Double(step.done) / Double(step.total) : nil)
        case .done:
            // (an album without photos went into another one: nothing would come back)
            let isEmptyMerge = if case .merge = job.what { total == 0 } else { false }
            return MoveNote(id: job.id, text: job.done(total), button: isEmptyMerge ? nil : .undo, album: target(job))
        case .left(let reason):
            let open = open(job).count
            return MoveNote(id: job.id, text: open > 0 ? String(localized: "\(open) photos stayed behind") : String(localized: "That did not work"), detail: reason,
                            button: .tryAgain, album: target(job), isProblem: true)
        case .undoing(let step):
            return MoveNote(id: job.id, text: String(localized: "Undoing …"), isRunning: true, progress: step.total > 1 ? Double(step.done) / Double(step.total) : nil)
        case .undone:
            return MoveNote(id: job.id, text: String(localized: "Undone"))
        case .stuck(let reason):
            let there = brought(job).count
            let text = there > 0 ? job.notBack(there) : job.items.isEmpty ? String(localized: "That did not work") : reason ?? String(localized: "That did not work")
            return MoveNote(id: job.id, text: text, detail: text == reason ? nil : reason, button: there > 0 || job.items.isEmpty ? .tryAgain : nil, album: target(job),
                            isProblem: true)
        }
    }

    private func target(_ job: MoveJob) -> AlbumEntry? {
        switch job.what {
        case .album, .merge: job.album.flatMap { album($0, of: job.library) }
        case let .place(_, path): album(path, of: job.library)
        default: nil
        }
    }
}

extension MoveJob {
    private var albumName: String {
        switch what {
        case .album(let path): AlbumOption(path: album ?? path).name
        case .merge(_, let into): AlbumOption(path: into).name
        case .place(_, let path): AlbumOption(path: path).parent.isEmpty ? String(localized: "Top level") : AlbumOption(path: AlbumOption(path: path).parent).name
        case .list(let list): list.list.name
        case .newList(let name): name
        default: ""
        }
    }

    /// Before the first photo is there.
    func beginning(_ total: Int) -> String {
        switch what {
        case .album where total > 0, .merge where total > 0: String(localized: "Moving \(total) photos …")
        case .trash: String(localized: "Moving \(total) photos to the trash …")
        default: String(localized: "One moment …")
        }
    }

    func going(_ step: WorkProgress) -> String {
        switch what {
        case .album, .merge: String(localized: "\(step.done) of \(step.total) moved")
        case .trash: String(localized: "\(step.done) of \(step.total) in the trash")
        default: String(localized: "\(step.done) of \(step.total) done")
        }
    }

    func done(_ total: Int) -> String {
        switch what {
        case .album: String(localized: "\(total) photos moved to “\(albumName)”")
        case .merge(let album, _): String(localized: "“\(album.name)” merged with “\(albumName)”")
        case .place(let album, _): String(localized: "“\(album.name)” moved to “\(albumName)”")
        case .trash: String(localized: "\(total) photos in the trash")
        case .list, .newList: String(localized: "\(total) photos on “\(albumName)”")
        case .reject(true): String(localized: "\(total) photos rejected")
        case .reject(false): String(localized: "\(total) photos no longer rejected")
        case .favorite(true): String(localized: "\(total) photos are favorites")
        case .favorite(false): String(localized: "\(total) photos are no longer favorites")
        }
    }

    /// Taking it back did not work for some.
    func notBack(_ count: Int) -> String {
        switch what {
        case .album, .merge: String(localized: "\(count) photos are still in “\(albumName)”")
        case .trash: String(localized: "\(count) photos are still in the trash")
        default: String(localized: "That did not work")
        }
    }
}
