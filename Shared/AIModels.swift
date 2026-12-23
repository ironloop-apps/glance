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
}

struct AIQuota: Decodable, Identifiable {
    let label: String
    let usedPercent: Double
    let resetsAt: Date?

    var id: String { label }
    var fraction: Double { min(max(usedPercent / 100, 0), 1) }
    var isUsedUp: Bool { usedPercent >= 100 }
    /// Late enough to matter, early enough to still switch.
    var isLow: Bool { usedPercent >= 85 }
}
