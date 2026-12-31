import Foundation
import Observation

@Observable
final class ServicesStore {
    enum State {
        case loading
        case loaded([Service])
        case failed(String)
    }

    enum RestartOutcome: Equatable {
        case succeeded
        case lostAnswer(String)
        case failed(String)
        case busy
    }

    private(set) var state: State = .loading
    private(set) var restarting: Set<String> = []
    /// When a restart got no answer, so Restart isn't offered again before its state has told.
    private(set) var restartedAt: [String: Date] = [:]
    var lastError: String?
    private(set) var errorTitle = "Restart failed"
    /// Why the list on screen is not the latest, after more than one miss.
    private(set) var stale: String?

    // One failure on an empty screen is usually a restarted task or a slow
    // first connection; only a second one is worth showing.
    private var consecutiveFailures = 0
    private var order = InOrder()

    let server: Connection

    init(server: Connection = AppSettings.shared.connection) {
        self.server = server
    }

    @MainActor
    func load() async {
        guard server.isConfigured else { return }
        let number = order.ask()
        do {
            let list = try await server.client.services()
            // the server answers even when it cannot see its services
            if let why = list.error, !why.isEmpty, list.services.isEmpty { throw APIError.transport(why.asSentence) }
            // also an old answer says that the server is there
            consecutiveFailures = 0
            stale = nil
            if order.isNews(number) { state = .loaded(list.services) }
        } catch {
            if isCancellation(error) || !order.isCurrent(number) { return }
            // keep showing what we have; only an empty screen becomes an error
            consecutiveFailures += 1
            if case .loaded = state {
                if consecutiveFailures >= 2 { stale = error.localizedDescription }
                return
            }
            if consecutiveFailures >= 2 {
                state = .failed(error.localizedDescription)
            } else {
                state = .loading
                try? await Task.sleep(for: .seconds(1))
                await load()
            }
        }
    }

    func recentlyRestarted(_ name: String, now: Date = Date()) -> Bool {
        restartedAt[name].map { now.timeIntervalSince($0) < 90 } ?? false
    }

    @MainActor
    private func markRecentlyRestarted(_ name: String) {
        let when = Date()
        restartedAt[name] = when
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(90))
            if self?.restartedAt[name] == when {
                self?.restartedAt.removeValue(forKey: name)
            }
        }
    }

    /// Fires the restart and returns at once; the row shows it in flight and the
    /// next poll reflects the real state.
    @MainActor
    func restart(_ name: String) {
        Task { await performRestart(name, reportAlert: true) }
    }

    @MainActor @discardableResult
    func performRestart(_ name: String, reportAlert: Bool = true) async -> RestartOutcome {
        guard !restarting.contains(name), !recentlyRestarted(name) else { return .busy }
        restarting.insert(name)
        defer { restarting.remove(name) }
        let outcome: RestartOutcome
        do {
            // answered only once it is back, so it can be restarted again right away
            try await server.client.restart(service: name)
            outcome = .succeeded
        } catch let error as APIError where error.isLostAnswer {
            // restarting what carries the connection (the server, the socket proxy, nginx) drops the answer, not the restart
            markRecentlyRestarted(name)
            let message = "The server did not answer. \(name) may have restarted; its state here will tell."
            if reportAlert {
                errorTitle = "No answer to the restart"
                lastError = message
            }
            outcome = .lostAnswer(message)
        } catch {
            let message = "\(name): \(error.localizedDescription)"
            if reportAlert {
                errorTitle = "Restart failed"
                lastError = message
            }
            outcome = .failed(message)
        }
        await load()
        return outcome
    }
}
