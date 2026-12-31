import Foundation
import Observation

@Observable
final class AIStore {
    private(set) var status: AIStatus?
    private(set) var loadError: String?
    /// Older servers have no such endpoint.
    private(set) var unsupported = false

    /// What the person changed and the server hasn't confirmed: shown as it will be.
    private(set) var newOrder: [String]?
    private(set) var turning: [String: Bool] = [:]
    /// Why the last change of the order, or of an account's switch, was not made.
    private(set) var orderRefusal: String?
    private(set) var refusals: [String: String] = [:]
    /// Counts for the haptics.
    private(set) var switched = 0
    private(set) var refused = 0

    private var sending = false
    /// Counts changes the server confirmed: an answer asked for before one is out of date.
    private var confirmations = 0
    private var asked = InOrder()

    private let server: Connection

    init(server: Connection = AppSettings.shared.connection) {
        self.server = server
    }

    /// The accounts from the first asked to the last.
    var accounts: [AIAccount] {
        let list = status?.order ?? []
        guard let newOrder else { return list }
        let place = Dictionary(newOrder.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        return list.enumerated()
            .sorted { (place[$0.element.id] ?? .max, $0.offset) < (place[$1.element.id] ?? .max, $1.offset) }
            .map(\.element)
    }

    func isOn(_ account: AIAccount) -> Bool { turning[account.id] ?? account.on }
    var isChanging: Bool { sending }

    @MainActor @discardableResult
    func load() async -> Bool {
        guard server.isConfigured else { return false }
        let before = confirmations, number = asked.ask()
        do {
            let now = try await server.client.ai()
            guard before == confirmations, asked.isNews(number) else { return true }
            status = now
            loadError = nil
            unsupported = false
            return true
        } catch APIError.server(404, _) {
            unsupported = true
            return true
        } catch {
            if !isCancellation(error), asked.isCurrent(number) { loadError = error.localizedDescription }
            return false
        }
    }

    /// The row moves at once, and back if the server says no.
    @MainActor
    func move(from source: IndexSet, to target: Int) {
        var ids = accounts.map(\.id)
        let moved = source.map { ids[$0] }
        let at = target - source.count { $0 < target }
        for index in source.reversed() { ids.remove(at: index) }
        ids.insert(contentsOf: moved, at: at)
        guard ids != accounts.map(\.id) else { return }
        orderRefusal = nil
        newOrder = ids
        send()
    }

    /// One place up or down, for VoiceOver.
    @MainActor
    func move(_ account: AIAccount, up: Bool) {
        let list = accounts
        guard let index = list.firstIndex(where: { $0.id == account.id }) else { return }
        if up, index > 0 { move(from: [index], to: index - 1) }
        if !up, index < list.count - 1 { move(from: [index], to: index + 2) }
    }

    /// The switch moves at once, and back if the server says no.
    @MainActor
    func turn(_ account: AIAccount, on: Bool) {
        guard on != isOn(account) else { return }
        refusals[account.id] = nil
        turning[account.id] = on
        send()
    }

    /// One change after the other: each answer is the whole list, so the last one is the truth.
    @MainActor
    private func send() {
        guard !sending else { return }
        sending = true
        Task {
            while true {
                if let order = newOrder {
                    let why = await change({ try await $0.orderAI(order) }, made: { ($0.order ?? []).map(\.id) == order })
                    guard newOrder == order else { continue } // moved again meanwhile
                    newOrder = nil
                    orderRefusal = why
                } else if let (id, on) = turning.first, let account = status?.order?.first(where: { $0.id == id }) {
                    let why = await change({ try await $0.switchAccount(account.name, of: account.provider, on: on) },
                                           made: { $0.order?.first { $0.id == id }?.on == on })
                    guard turning[id] == on else { continue }
                    turning[id] = nil
                    refusals[id] = why
                } else {
                    turning = [:]
                    break
                }
            }
            sending = false
        }
    }

    /// Nil when it was made, else why not.
    @MainActor
    private func change(_ ask: (APIClient) async throws -> AIStatus, made: (AIStatus) -> Bool) async -> String? {
        do {
            status = try await ask(server.client)
            confirmations += 1
            loadError = nil
            switched += 1
            return nil
        } catch {
            var message = error.localizedDescription
            if case APIError.transport(let short, _) = error { message = short }
            // Whatever went wrong, the change may have been made: what is true now is asked.
            if await load(), let status, made(status) {
                switched += 1
                return nil
            }
            refused += 1
            return message.asSentence
        }
    }
}
