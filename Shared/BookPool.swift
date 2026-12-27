import Foundation

/// The novels the book recommendations are chosen from: whether they are collected and
/// used, and how many there are.
struct BookPool: Decodable, Equatable {
    let on: Bool
    let count: Int
    /// How many there are, or what it is doing, in one line.
    let line: String
}
