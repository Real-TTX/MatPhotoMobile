import Foundation

/// The photos a target still misses, newest first: read from Photos once and then worked through in the memory. Without it every finished file went through
/// the whole library again, over all the photos done before – the longer a first backup ran, the longer each step took.
///
/// It holds until something changes that Photos or the ledger has to be asked about (`invalidate`): the photos of the iPhone, what the target backs up, what is
/// never backed up, a ledger that starts anew. "Everything is backed up" is said only after a list read since then.
struct BackupQueue {
    /// Newest first. Those finished since it was read stay in it until `remove`.
    private(set) var photos: [String] = []
    /// The photos of the target that are not in it: they are there.
    private(set) var done = 0
    private(set) var isCurrent = false
    /// What the files of a photo are called in the ledger, once they were read: a photo whose files are all on their way is passed over without asking Photos.
    private var files: [String: [String]] = [:]

    mutating func invalidate() {
        isCurrent = false
    }

    /// Reads the list anew when it does not hold any more; only then `source` is asked for every photo the target is meant to get, newest first, and whether
    /// it is there.
    mutating func read(from source: (_ add: (_ photo: String, _ isDone: Bool) -> Void) -> Void) {
        read(until: { false }, from: source)
    }

    /// `stops`: iOS ends the time – what was read by then is no list of what is missing, nor a count: everything stays as it was, to be read again.
    mutating func read(until stops: () -> Bool, from source: (_ add: (_ photo: String, _ isDone: Bool) -> Void) -> Void) {
        guard !isCurrent else { return }
        var open: [String] = []
        var finished = 0
        source { photo, isDone in
            if isDone {
                finished += 1
            } else {
                open.append(photo)
            }
        }

        guard !stops() else { return }
        photos = open
        done = finished
        let kept = Set(open)
        files = files.filter { kept.contains($0.key) }
        isCurrent = true
    }

    /// These are at the target now.
    mutating func remove(_ finished: Set<String>) {
        guard !finished.isEmpty else { return }
        photos.removeAll(where: finished.contains)
        done += finished.count
        for photo in finished {
            files[photo] = nil
        }
    }

    mutating func setFiles(_ keys: [String], of photo: String) {
        files[photo] = keys
    }

    /// Every file of the photo that is not there yet is on its way (`busy`): there is nothing to do for it, and nothing to read.
    func isOnItsWay(_ photo: String, isDone: (String) -> Bool, busy: Set<String>) -> Bool {
        guard !busy.isEmpty, let keys = files[photo] else { return false }
        let missing = keys.filter { !isDone($0) }
        return !missing.isEmpty && missing.allSatisfy(busy.contains)
    }
}

/// Which photos go first: the newest, but one that would not go before waits behind all the others. Three long videos on a full iPhone, the newest of all,
/// would else be tried first again after every pause, and nothing older would ever go.
enum BackupOrder {
    /// Goes through the photos in this order until `body` answers false.
    static func walk(_ photos: [String], stumbled: Set<String>, _ body: (String) -> Bool) {
        var behind: [String] = []
        for photo in photos {
            if stumbled.contains(photo) {
                behind.append(photo)
            } else if !body(photo) {
                return
            }
        }

        for photo in behind where !body(photo) {
            return
        }
    }

    /// The next of the photos that have their turn.
    static func next(due: [String], stumbled: Set<String>, limit: Int) -> [String] {
        var next: [String] = []
        walk(due, stumbled: stumbled) { photo in
            guard next.count < limit else { return false }
            next.append(photo)
            return true
        }

        return next
    }
}
