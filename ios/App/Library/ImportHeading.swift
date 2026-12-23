import Foundation

/// The headings of a long review, by the reason MatPhoto names for each album (`ImportGroup.reason`).
enum ImportHeading: Int, CaseIterable, Identifiable {
    case trips, days, everyday, screenshots, others

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .trips: String(localized: "Trips")
        case .days: String(localized: "Special days")
        case .everyday: String(localized: "Everyday")
        case .screenshots: String(localized: "Screenshots")
        case .others: String(localized: "Other albums")
        }
    }

    init(reason: String?) {
        switch reason {
        case "trip": self = .trips
        case "day": self = .days
        case "month": self = .everyday
        case "screenshots": self = .screenshots
        default: self = .others
        }
    }

    struct Part: Identifiable {
        /// Nil: one list without headings, as every review was before.
        let heading: ImportHeading?
        let groups: [ImportGroup]

        var id: Int { heading?.rawValue ?? -1 }
    }

    /// The groups below their headings, in the order MatPhoto gave them. Headings only where MatPhoto says what kind an album is (an older one: no trips, no
    /// days, no months – screenshots alone make none).
    static func parts(of groups: [ImportGroup]) -> [Part] {
        guard groups.contains(where: { ["trip", "day", "month"].contains($0.reason) }) else {
            return groups.isEmpty ? [] : [Part(heading: nil, groups: groups)]
        }

        let sorted = Dictionary(grouping: groups) { ImportHeading(reason: $0.reason) }
        return allCases.compactMap { heading in sorted[heading].map { Part(heading: heading, groups: $0) } }
    }
}

/// How long MatPhoto still needs for the files it reads or imports: measured by the app from what it hears every two seconds.
struct ImportPace: Equatable {
    private var samples: [(time: Date, done: Int)] = []
    /// What is reckoned with: the last minutes (the first files of a run say little about the rest).
    private static let window: TimeInterval = 180
    private static let atLeast: TimeInterval = 15

    mutating func heard(done: Int, at now: Date = Date()) {
        // (another run, or it began anew)
        if let last = samples.last, done < last.done { samples = [] }
        guard samples.last?.done != done || samples.isEmpty else { return }
        samples.append((now, done))
        // the oldest one stays until the next is old enough itself
        while samples.count > 2, now.timeIntervalSince(samples[1].time) >= Self.window { samples.removeFirst() }
    }

    mutating func forget() {
        samples = []
    }

    /// Nil: too little is known yet.
    func left(total: Int) -> TimeInterval? {
        guard let first = samples.first, let last = samples.last, last.done > first.done, total > last.done else { return nil }
        let time = last.time.timeIntervalSince(first.time)
        guard time >= Self.atLeast else { return nil }
        return time / Double(last.done - first.done) * Double(total - last.done)
    }

    static func == (a: ImportPace, b: ImportPace) -> Bool {
        a.samples.elementsEqual(b.samples) { $0 == $1 }
    }
}
