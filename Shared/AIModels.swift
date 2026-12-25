import Foundation

/// Who answers for every app at home, and what is left of each provider's quota.
struct AIStatus: Decodable {
    let provider: String
    let choices: [AIChoice]

    var active: AIChoice? { choices.first { $0.id == provider } }
}

struct AIChoice: Decodable, Identifiable {
    let id: String
    let label: String
    let available: Bool
    let model: String?
    /// Says why when `available` is false.
    let detail: String?
    /// Answers given today.
    let today: Int?
    /// Empty when the provider has no limit or does not report one.
    let quota: [AIQuota]?

    var quotas: [AIQuota] { quota ?? [] }
    /// The limit closest to running out.
    var tightest: AIQuota? { quotas.max { $0.usedPercent < $1.usedPercent } }
    /// The limits the server tells background work's part of, each name once.
    var shares: [AIQuota] {
        var seen = Set<String>()
        return quotas.filter { $0.background != nil && seen.insert($0.label).inserted }
    }
}

/// Of what the apps at home asked since a limit was last reset.
struct AIShare: Decodable {
    let percent: Int
    /// Answers for background work, and for everything else.
    let answers: Int
    let others: Int
}

struct AIQuota: Decodable, Identifiable {
    let label: String
    let usedPercent: Double
    let resetsAt: Date?
    /// The part background work had in it. Nil when the server can't tell.
    let background: AIShare?

    var id: String { label }
    var fraction: Double { min(max(usedPercent / 100, 0), 1) }
    var isUsedUp: Bool { usedPercent >= 100 }
    /// Late enough to matter, early enough to still switch.
    var isLow: Bool { usedPercent >= 85 }
}
