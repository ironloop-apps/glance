import Foundation
import Observation

@Observable
final class HistoryStore {
    private(set) var events: [HomeHistoryEvent] = []
    private(set) var loadError: String?
    /// Older servers answer 404 with no JSON `"error"`.
    private(set) var unsupported = false
    private(set) var loaded = false

    private let server: Connection
    private var order = InOrder()

    init(server: Connection = AppSettings.shared.connection) {
        self.server = server
    }

    @MainActor @discardableResult
    func load() async -> Bool {
        guard server.isConfigured else { return false }
        let number = order.ask()
        do {
            let history = try await server.client.homeHistory(days: 7)
            guard order.isNews(number) else { return true }
            events = history.events
            loadError = nil
            unsupported = false
            loaded = true
            return true
        } catch APIError.server(404, nil) {
            events = []
            loadError = nil
            unsupported = true
            loaded = true
            return true
        } catch {
            if !isCancellation(error), order.isCurrent(number) { loadError = error.localizedDescription }
            return false
        }
    }
}
