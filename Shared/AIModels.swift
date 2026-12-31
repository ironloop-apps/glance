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
    /// The sign-ins the server can answer with, when it has several. `quota` is that of the one in use.
    var accounts: [AIAccount]? = nil

    /// Shown one by one when there are several, or when one has a switch.
    var severalAccounts: [AIAccount] {
        guard let accounts, accounts.count > 1 || accounts.contains(where: { $0.key != nil }) else { return [] }
        return accounts
    }
    /// Its sign-ins are chosen one by one, not the provider as a whole.
    var choosesAccounts: Bool { severalAccounts.contains { $0.canUse == true } }
    var quotas: [AIQuota] { quota ?? [] }
    /// The limit closest to running out.
    var tightest: AIQuota? { quotas.max { $0.usedPercent < $1.usedPercent } }
    /// The limits the server tells background work's part of, each name once.
    var shares: [AIQuota] {
        var seen = Set<String>()
        return quotas.filter { $0.background != nil && seen.insert($0.label).inserted }
    }
}

/// One sign-in at a provider. The server moves on to the next when one is used up.
struct AIAccount: Decodable, Identifiable {
    /// What the server calls it; nil on one that has no switches yet.
    let key: String?
    let label: String
    let signedIn: Bool
    let inUse: Bool
    /// The person's own switch.
    let on: Bool?
    let quota: [AIQuota]?
    /// When a used up one is tried again.
    let backAt: Date?
    /// The server can let it answer first.
    var canUse: Bool? = nil

    var id: String { key ?? label }
    var quotas: [AIQuota] { quota ?? [] }
    var isOn: Bool { on ?? true }

    enum CodingKeys: String, CodingKey { case key = "id", label, signedIn, inUse, on, quota, backAt, canUse }

    func state(now: Date = Date()) -> String {
        if !signedIn { return "Not signed in" }
        if !isOn { return "Switched off" }
        if inUse { return "Answering" }
        if let backAt, backAt > now { return "Tried again \(DateText.inline(backAt, now: now))" }
        return "Ready"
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
