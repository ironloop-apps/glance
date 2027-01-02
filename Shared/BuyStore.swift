import Foundation
import Observation

/// "Should I buy this?": every product asked about, newest first. The server does the looking,
/// so a closed app loses nothing.
@Observable
final class BuyStore {
    private(set) var checks: [BuyCheck] = []
    private(set) var things = ""
    private(set) var loaded = false
    private(set) var unsupported = false
    private(set) var loadError: String?
    private(set) var starting = false
    /// Why the last thing asked for didn't happen.
    var refusal: String?

    private var order = InOrder()
    /// Counts changes: a list asked for before one is out of date.
    private var changes = 0
    private let server: Connection

    init(server: Connection = AppSettings.shared.connection) {
        self.server = server
    }

    var working: Bool { checks.contains { $0.state == .working } }

    func check(_ id: String) -> BuyCheck? { checks.first { $0.id == id } }

    @MainActor
    func load() async {
        guard server.isConfigured else { return }
        let before = changes, number = order.ask()
        do {
            let list = try await server.client.buyChecks()
            guard before == changes, order.isNews(number) else { return }
            (checks, things, loaded, unsupported, loadError) = (list.checks, list.things, true, false, nil)
        } catch {
            guard !isCancellation(error), order.isCurrent(number) else { return }
            switch error {
            case APIError.server(404, _): unsupported = true
            case APIError.server(503, let why?) where why.contains("not set up"): unsupported = true
            default: loadError = error.localizedDescription
            }
        }
    }

    /// Keeps asking while something is being looked at.
    @MainActor
    func follow() async {
        await load()
        while !Task.isCancelled, working {
            try? await Task.sleep(for: .seconds(2))
            if Task.isCancelled { return }
            await load()
        }
    }

    /// The new check, or nil with the reason in `refusal`.
    @MainActor
    func start(url: String = "", text: String = "", picture: Data? = nil) async -> BuyCheck? {
        guard !starting else { return nil }
        (starting, refusal) = (true, nil)
        defer { starting = false }
        var small: Data?
        if let picture {
            small = await Task.detached { Picture.small(picture) }.value
            guard small != nil else {
                refusal = "This picture can't be read."
                return nil
            }
        }
        return await change { try await $0.startBuy(url: url, text: text, picture: small) }
    }

    @MainActor
    func again(_ id: String) async {
        guard !starting else { return }
        starting = true
        defer { starting = false }
        _ = await change { try await $0.buyAgain(id) }
    }

    @MainActor
    private func change(_ ask: (APIClient) async throws -> BuyCheck) async -> BuyCheck? {
        refusal = nil
        do {
            let new = try await ask(server.client)
            changes += 1
            checks.removeAll { $0.id == new.id }
            checks.insert(new, at: 0)
            return new
        } catch {
            if !isCancellation(error) { refusal = error.localizedDescription }
            return nil
        }
    }

    @MainActor
    func delete(_ id: String) async {
        refusal = nil
        guard let index = checks.firstIndex(where: { $0.id == id }) else { return }
        let old = checks.remove(at: index)
        changes += 1
        do {
            try await server.client.deleteBuy(id)
        } catch APIError.server(404, _) {
            // gone already
        } catch {
            refusal = error.localizedDescription
            if check(id) == nil { checks.insert(old, at: min(index, checks.count)) }
        }
        changes += 1
    }

    @MainActor
    func save(things text: String) async -> Bool {
        refusal = nil
        do {
            try await server.client.saveThings(text)
            changes += 1
            things = text
            return true
        } catch {
            refusal = error.localizedDescription
            return false
        }
    }
}
