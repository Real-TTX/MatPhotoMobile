import Foundation

/// What the row of a folder that waits offers. A large backlog of a phone (20,000 photos) is never one review: MatPhoto sorts it by itself, or the person
/// goes year by year.
enum WaitingPlan: Equatable {
    /// "Sort into albums" or "Continue review" of the whole folder: another folder, or an older MatPhoto that knows no years.
    case whole
    /// MatPhoto sorts it by itself: how many are left, and the way to stop that. `reviews`: those that wait for the person all the same.
    case sortsItself(left: Int, reviews: [ImportPeriod], whole: String?)
    /// "15,500 photos waiting" with the one button that does it all, and the years to go through by hand. `whole`: a review of the whole folder left open.
    case backlog(count: Int, years: [ImportPeriod], whole: String?)

    /// `own`: the folder of this device – another one is sorted as a whole (`backup/*` speaks only for the device that asks).
    static func of(_ folder: ImportWaiting, own: Bool) -> WaitingPlan {
        guard own, let periods = folder.periods else { return .whole }
        // (a review held by no year alone covers more than one of them)
        let whole = folder.review.flatMap { review in periods.contains { $0.review == review } ? nil : review }
        let years = periods.filter { $0.count > 0 || $0.review != nil }.sorted { $0.year > $1.year }
        if folder.autoSort == true {
            return .sortsItself(left: folder.count, reviews: years.filter { $0.review != nil }, whole: whole)
        }

        return .backlog(count: folder.count, years: years, whole: whole)
    }
}

/// What waits for the person in all folders together: the line above the photos and the albums, and the number on the tab.
struct WaitingCall: Equatable {
    /// The photos nobody sorts by itself, with those of reviews left open.
    var photos = 0
    /// Every photo of them is in a review left open: there is nothing to start, only to go on with.
    var isReview = true
    /// An older MatPhoto counts files: both of a Live Photo.
    var countsFiles = false

    /// Folders nobody owns (an administrator sees them) wait on the page, they call nobody.
    static func of(_ folders: [ImportWaiting]) -> WaitingCall {
        folders.filter { $0.kind != "other" }.reduce(into: WaitingCall()) { call, folder in
            let open = folder.autoSort == true ? 0 : folder.count
            call.photos += open + inReview(folder)
            if open > 0 {
                call.isReview = false
                call.countsFiles = call.countsFiles || (folder.kind == "device" && folder.periods == nil)
            }
        }
    }

    /// The photos in reviews left open. Where MatPhoto names the years only those of the years with a review: `held` of the folder has also what it sorts by itself
    /// just now.
    private static func inReview(_ folder: ImportWaiting) -> Int {
        guard let review = folder.review else { return 0 }
        guard let periods = folder.periods, periods.contains(where: { $0.review == review }) else { return folder.held }
        return periods.reduce(0) { $0 + ($1.review == nil ? 0 : $1.held) }
    }

    /// Whether to say it: not again while the person put it off and nothing was added (photos skipped in a review wait on for good).
    func isShown(putOffAt: Int) -> Bool { photos > putOffAt }

    /// What was put off, as far as it still waits: once some of them are sorted, new ones count again.
    func stillPutOff(_ count: Int) -> Int { min(count, photos) }

    /// The number on the tab: beyond 999 it only says that there are many.
    static func badge(_ photos: Int) -> String? {
        photos <= 0 ? nil : photos > 999 ? "999+" : "\(photos)"
    }
}
