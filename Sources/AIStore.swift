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
    /// Counts finished switches, for the haptic.
    private(set) var switched = 0
    private(set) var refused = 0

    /// Counts switches the server confirmed: an answer asked for before one is out of date.
    private var confirmations = 0

    private let server: Connection

    init(server: Connection = AppSettings.shared.connection) {
        self.server = server
    }

    @MainActor
    func load() async {
        guard server.isConfigured else { return }
        do {
            let before = confirmations
            let now = try await server.client.ai()
            guard before == confirmations else { return }
            status = now
            // switched from somewhere else after all
            refusals[now.provider] = nil
            loadError = nil
            unsupported = false
        } catch APIError.server(404, _) {
            unsupported = true
        } catch {
            if !isCancellation(error) { loadError = error.localizedDescription }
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
        Task {
            defer { switching = nil }
            do {
                status = try await server.client.useAI(provider: choice.id)
                confirmations += 1
                loadError = nil
                switched += 1
            } catch APIError.transport {
                // the phone lost the answer, which says nothing about the switch
                if await confirmed(choice.id) {
                    switched += 1
                } else {
                    refuse(choice, "The connection dropped before the server answered.")
                }
            } catch {
                refuse(choice, error.localizedDescription)
            }
        }
    }

    /// Asks who is active until the test must be over.
    @MainActor
    private func confirmed(_ id: String) async -> Bool {
        let deadline = switchingSince.addingTimeInterval(150)
        repeat {
            await load()
            if status?.provider == id { return true }
            try? await Task.sleep(for: .seconds(5))
        } while Date() < deadline
        return false
    }

    @MainActor
    private func refuse(_ choice: AIChoice, _ why: String) {
        refusals[choice.id] = why.asSentence
        refused += 1
    }
}
