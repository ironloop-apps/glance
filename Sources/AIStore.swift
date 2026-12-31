import Foundation
import Observation

@Observable
final class AIStore {
    private(set) var status: AIStatus?
    private(set) var loadError: String?
    /// Older servers have no such endpoint.
    private(set) var unsupported = false

    /// The provider being tested right now, and since when.
    private(set) var switching: String?
    private(set) var switchingSince = Date()
    /// Why the last switch to a provider did not happen, by provider.
    private(set) var refusals: [String: String] = [:]
    /// Providers where the answer dropped and polling couldn't reach the server.
    private(set) var unconfirmed: Set<String> = []
    /// Counts finished switches, for the haptic.
    private(set) var switched = 0
    private(set) var refused = 0
    /// Account switches on their way, by provider and account: shown as they will be.
    private(set) var turning: [String: Bool] = [:]
    private(set) var accountRefusals: [String: String] = [:]

    /// Counts switches the server confirmed: an answer asked for before one is out of date.
    private var confirmations = 0
    private var order = InOrder()

    private let server: Connection
    private let confirmTimeout: TimeInterval
    private let serverTimeout: TimeInterval
    private let pollInterval: Duration

    init(
        server: Connection = AppSettings.shared.connection,
        confirmTimeout: TimeInterval = 150,
        serverTimeout: TimeInterval = 125,
        pollInterval: Duration = .seconds(5)
    ) {
        self.server = server
        self.confirmTimeout = confirmTimeout
        self.serverTimeout = serverTimeout
        self.pollInterval = pollInterval
    }

    @MainActor @discardableResult
    func load() async -> Bool {
        guard server.isConfigured else { return false }
        let before = confirmations, number = order.ask()
        do {
            let now = try await server.client.ai()
            guard before == confirmations, order.isNews(number) else { return true }
            status = now
            // switched from somewhere else after all
            refusals[now.provider] = nil
            unconfirmed = []
            loadError = nil
            unsupported = false
            return true
        } catch APIError.server(404, _) {
            unsupported = true
            return true
        } catch {
            if !isCancellation(error), order.isCurrent(number) { loadError = error.localizedDescription }
            return false
        }
    }

    /// The old provider keeps answering, and stays marked, until the server says
    /// the new one works.
    @MainActor
    func use(_ choice: AIChoice) {
        guard switching == nil, status?.provider != choice.id else { return }
        switching = choice.id
        switchingSince = Date()
        refusals = [:]
        unconfirmed = []
        Task {
            defer { switching = nil }
            do {
                status = try await server.client.useAI(provider: choice.id)
                confirmations += 1
                loadError = nil
                switched += 1
            } catch APIError.transport(let message, let code) {
                if code?.isOffline == true {
                    refuse(choice, message)
                    return
                }
                // the phone lost the answer, which says nothing about the switch
                switch await confirmed(choice.id) {
                case .switched:
                    switched += 1
                case .rejected:
                    refuse(choice, "The connection dropped before the server answered.")
                case .unconfirmed:
                    unconfirmed.insert(choice.id)
                    refused += 1
                }
            } catch {
                refuse(choice, error.localizedDescription)
            }
        }
    }

    /// The server names accounts within their provider: two providers may both have a "personal".
    static func slot(_ account: AIAccount, of choice: AIChoice) -> String { "\(choice.id)/\(account.id)" }

    func isOn(_ account: AIAccount, of choice: AIChoice) -> Bool { turning[Self.slot(account, of: choice)] ?? account.isOn }

    /// One of an assistant's sign-ins on or off. The switch moves at once, and back if the server says no.
    @MainActor
    func turn(_ account: AIAccount, of choice: AIChoice, on: Bool) {
        guard let key = account.key, turning.isEmpty, on != account.isOn else { return }
        let slot = Self.slot(account, of: choice)
        turning[slot] = on
        accountRefusals = [:]
        Task {
            defer { turning[slot] = nil }
            do {
                status = try await server.client.switchAccount(key, of: choice.id, on: on)
                confirmations += 1
                loadError = nil
                switched += 1
            } catch {
                var message = error.localizedDescription
                if case APIError.transport(let short, _) = error { message = short }
                // Whatever went wrong, the change may have been made: what is true now is asked.
                if await load(), status?.choices.first(where: { $0.id == choice.id })?
                    .severalAccounts.first(where: { $0.key == key })?.isOn == on {
                    switched += 1
                } else {
                    accountRefusals[slot] = message.asSentence
                    refused += 1
                }
            }
        }
    }

    private enum Confirmation {
        case switched, rejected, unconfirmed
    }

    /// Asks who is active until the test must be over.
    @MainActor
    private func confirmed(_ id: String) async -> Confirmation {
        let deadline = switchingSince.addingTimeInterval(confirmTimeout)
        let settledBy = switchingSince.addingTimeInterval(serverTimeout)
        var answeredAfterSettle = false
        while true {
            let checkTime = Date()
            if await load() {
                if status?.provider == id { return .switched }
                if checkTime >= settledBy { answeredAfterSettle = true }
            }
            if Date() >= deadline { break }
            try? await Task.sleep(for: pollInterval)
        }
        return answeredAfterSettle ? .rejected : .unconfirmed
    }

    @MainActor
    private func refuse(_ choice: AIChoice, _ why: String) {
        refusals[choice.id] = why.asSentence
        refused += 1
    }
}
