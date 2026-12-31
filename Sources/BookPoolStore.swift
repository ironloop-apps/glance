import Foundation
import Observation

/// The one switch of the book pool. It shows at once, and goes back with the reason when
/// the server refuses it.
@Observable
final class BookPoolStore {
    private(set) var pool: BookPool?
    private(set) var refusal: String?
    /// The answer to the last change got lost and could not be checked yet.
    private(set) var unsure = false
    private(set) var refused = 0
    private var wanted: Bool?
    private var refusedOn: Bool?
    /// Counts changes: an answer asked for before one is out of date.
    private var changes = 0
    private var order = InOrder()

    private let server: Connection

    init(server: Connection = AppSettings.shared.connection) {
        self.server = server
    }

    var isOn: Bool { wanted ?? pool?.on ?? false }
    var isChanging: Bool { wanted != nil }

    /// An older server has none, and then there is no row. The rest of the page says it
    /// when the server can't be reached.
    @MainActor @discardableResult
    func load() async -> Bool {
        guard server.isConfigured else { return false }
        let before = changes, number = order.ask()
        do {
            let now = try await server.client.bookPool()
            guard before == changes else { return false }
            guard order.isNews(number) else { return true }
            take(now)
            return true
        } catch APIError.server(404, _) {
            guard before == changes else { return false }
            guard order.isNews(number) else { return true }
            pool = nil
            return true
        } catch {
            return false
        }
    }

    @MainActor
    private func take(_ now: BookPool) {
        pool = now
        unsure = false
        if refusedOn == now.on { (refusal, refusedOn) = (nil, nil) }
    }

    @MainActor
    func turn(on: Bool) {
        guard wanted == nil, on != pool?.on else { return }
        wanted = on
        changes += 1
        Task { @MainActor in
            var why: String?
            var lost = false
            do {
                take(try await server.client.changeBookPool(on: on))
            } catch {
                // the answer may be lost and the change made, so ask how things are
                why = error.localizedDescription.asSentence
                if await load() {
                    if pool?.on == on { why = nil }
                } else {
                    lost = (error as? APIError)?.isDefiniteRefusal != true
                }
            }
            wanted = nil
            changes += 1
            (refusal, refusedOn, unsure) = (why, why == nil ? nil : on, lost)
            if why != nil { refused += 1 }
        }
    }
}
