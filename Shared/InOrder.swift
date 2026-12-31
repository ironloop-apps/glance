import Foundation

/// Answers can overtake each other on the way: one asked for before the answer that is shown is old news.
struct InOrder {
    private var asked = 0
    private var shown = 0

    /// Before asking; the number goes with the answer.
    mutating func ask() -> Int {
        asked += 1
        return asked
    }

    /// Whether this answer may be shown.
    mutating func isNews(_ number: Int) -> Bool {
        guard number > shown else { return false }
        shown = number
        return true
    }

    /// Whether a failure still says something: one asked for before the answer that is shown is old news too.
    func isCurrent(_ number: Int) -> Bool { number > shown }
}
