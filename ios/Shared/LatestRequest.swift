import Foundation

/// Which of several questions was asked last. The answer to an earlier one may come later, and says nothing any more: the libraries of a MatPhoto the person
/// has just switched away from.
struct LatestRequest {
    private var last = 0

    /// A new question: its number.
    mutating func ask() -> Int {
        last += 1
        return last
    }

    /// Whether the answer to a question still counts.
    func isLatest(_ number: Int) -> Bool {
        number == last
    }
}
