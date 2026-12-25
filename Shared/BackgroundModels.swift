import Foundation

/// What the server writes on its own with the assistant's spare allowance: how fast,
/// which kinds of text, and how far each one is. All words and numbers are the server's.
struct BackgroundWork: Decodable {
    let mode: String
    /// When "wild" ends by itself.
    let until: Date?
    /// The mode after that.
    let modeBefore: String?
    let state: String?
    /// What it is doing, or why it waits.
    let line: String
    /// When a used-up limit is fresh again.
    let resumesAt: Date?
    let modes: [Choice]
    /// How long "wild" can last. Nil from a server that doesn't ask.
    let wildFor: [Choice]?
    let work: [Kind]

    struct Choice: Decodable, Identifiable, Equatable {
        let id: String
        let name: String
        let detail: String?
    }

    struct Kind: Decodable, Identifiable {
        let id: String
        let name: String
        let detail: String?
        let on: Bool
        /// It can't be switched here; `note` says why.
        let locked: Bool?
        let first: Bool?
        let canLead: Bool?
        /// 0 where there is no "all of it", as for a list made anew every day.
        let total: Int?
        let done: Int?
        let failed: Int?
        let finished: Bool?
        let note: String?

        var isFinished: Bool { finished ?? false }
        var fraction: Double? {
            guard let total, total > 0 else { return nil }
            return min(Double(done ?? 0) / Double(total), 1)
        }

        var progress: String? {
            let failures = (failed ?? 0) == 0 ? nil : "\((failed ?? 0).formatted()) couldn’t be written"
            var parts: [String?] = [note, failures]
            if let total, total > 0 {
                let count = (done ?? 0).formatted()
                parts.insert(isFinished ? "\(count) done" : "\(count) of \(total.formatted())", at: 0)
            } else if isFinished {
                parts.insert("Up to date", at: 0)
            }
            let text = parts.compactMap { $0 }.filter { !$0.isEmpty }
            return text.isEmpty ? nil : text.joined(separator: " · ")
        }
    }

    func name(of mode: String?) -> String? { modes.first { $0.id == mode }?.name }
    var first: String { work.first { $0.first == true }?.id ?? "" }
}

/// Exactly one of: a mode, a kind on or off, the kind that goes first ("" for none).
struct BackgroundChange: Encodable, Equatable {
    var mode: String?
    /// How long, for the mode that asks.
    var lasting: String?
    var work: String?
    var on: Bool?
    var first: String?

    enum CodingKeys: String, CodingKey {
        case mode, work, on, first
        case lasting = "for"
    }
}
