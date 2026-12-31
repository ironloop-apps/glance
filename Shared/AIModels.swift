import Foundation

/// Who answers for every app at home, and what is left of each provider's quota.
struct AIStatus: Decodable {
    let provider: String
    let choices: [AIChoice]
    /// Every account that can answer, in the order they are asked. Older servers have none.
    var order: [AIAccount]? = nil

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

/// One account that can answer. When it can't, the next in the person's order is asked.
struct AIAccount: Decodable, Identifiable {
    /// Its provider's name and its own, as in "gemini/trial".
    let id: String
    let label: String
    let signedIn: Bool
    /// The person's own switch.
    let on: Bool
    /// It answers the next question.
    let inUse: Bool
    /// Answers given today.
    let today: Int?
    let quota: [AIQuota]?
    /// When one that can't answer now is asked in its turn again.
    let backAt: Date?

    var provider: String { String(id.prefix { $0 != "/" }) }
    /// The provider's own name for it.
    var name: String { String(id.drop { $0 != "/" }.dropFirst()) }
    var quotas: [AIQuota] { quota ?? [] }

    enum CodingKeys: String, CodingKey { case id = "key", label, signedIn, on, inUse, today, quota, backAt }

    func state(now: Date = Date()) -> String {
        if !signedIn { return "Not signed in" }
        if !on { return "Switched off" }
        if inUse { return "Answering now" }
        if let backAt, backAt > now { return "Asked again \(DateText.inline(backAt, now: now))" }
        if quotas.contains(where: \.isUsedUp) { return "Limit reached" }
        return "Ready"
    }

    var answers: String? {
        guard let today, today > 0 else { return nil }
        return today == 1 ? "1 answer today" : "\(today) answers today"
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
