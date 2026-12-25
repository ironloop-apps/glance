import Foundation
import Observation

/// The background work's settings. A change shows at once, and goes back with the
/// reason when the server refuses it.
@Observable
final class BackgroundStore {
    private(set) var work: BackgroundWork?
    private(set) var loadError: String?
    /// Older servers have no such endpoint.
    private(set) var unsupported = false
    /// Why a change did not happen, by what was changed: `modeKey`, `firstKey` or a kind.
    private(set) var refusals: [String: String] = [:]
    private(set) var refused = 0

    static let modeKey = "mode"
    static let firstKey = "first"
    static let wild = "wild"

    /// What was pressed and is not confirmed yet, by what it changes.
    private var wanted: [String: BackgroundChange] = [:]
    private var presses: [String: Int] = [:]
    /// Counts confirmed changes: an answer asked for before one is out of date.
    private var confirmations = 0
    /// One change at a time, in the order they were pressed.
    private var last: Task<Void, Never>?

    private let server: Connection

    init(server: Connection = AppSettings.shared.connection) {
        self.server = server
    }

    var mode: String { wanted[Self.modeKey]?.mode ?? work?.mode ?? "" }
    var first: String { wanted[Self.firstKey]?.first ?? work?.first ?? "" }
    var changingMode: Bool { wanted[Self.modeKey] != nil }
    var changingFirst: Bool { wanted[Self.firstKey] != nil }

    func isOn(_ kind: BackgroundWork.Kind) -> Bool { wanted[Self.key(kind.id)]?.on ?? kind.on }
    func isChanging(_ kind: BackgroundWork.Kind) -> Bool { wanted[Self.key(kind.id)] != nil }
    func refusal(of kind: BackgroundWork.Kind) -> String? { refusals[Self.key(kind.id)] }

    @MainActor
    func setMode(_ mode: String, lasting: String? = nil) {
        change(BackgroundChange(mode: mode, lasting: lasting), key: Self.modeKey)
    }

    @MainActor
    func turn(_ kind: BackgroundWork.Kind, on: Bool) {
        change(BackgroundChange(work: kind.id, on: on), key: Self.key(kind.id))
    }

    /// "" is the usual order.
    @MainActor
    func putFirst(_ id: String) {
        change(BackgroundChange(first: id), key: Self.firstKey)
    }

    private static func key(_ kind: String) -> String { "kind " + kind }

    @MainActor @discardableResult
    func load() async -> Bool {
        guard server.isConfigured else { return false }
        do {
            let before = confirmations
            let now = try await server.client.background()
            guard before == confirmations else { return true }
            work = now
            loadError = nil
            unsupported = false
            return true
        } catch APIError.server(404, _) {
            work = nil
            loadError = nil
            unsupported = true
            return true
        } catch {
            if !isCancellation(error) { loadError = error.localizedDescription }
            return false
        }
    }

    @MainActor
    private func change(_ change: BackgroundChange, key: String) {
        let press = (presses[key] ?? 0) + 1
        presses[key] = press
        // an old refusal stays until the answer: taking its line away would move the row under the finger
        wanted[key] = change
        let before = last
        last = Task { @MainActor in
            await before?.value
            // pressed again meanwhile: only the newest counts
            guard presses[key] == press else { return }
            await send(change, key: key, press: press)
        }
    }

    @MainActor
    private func send(_ change: BackgroundChange, key: String, press: Int) async {
        var why: String?
        let earlier = work
        do {
            work = try await server.client.changeBackground(change)
            confirmations += 1
            loadError = nil
        } catch {
            // the answer may be lost and the change made, so ask how things are
            why = error.localizedDescription.asSentence
            if await load() {
                if made(change, since: earlier) { why = nil }
            } else {
                why = "It may not have changed. " + (why ?? "")
            }
        }
        guard presses[key] == press else { return }
        wanted[key] = nil
        refusals[key] = why
        if why != nil { refused += 1 }
    }

    /// Whether things are as this change wanted them.
    private func made(_ change: BackgroundChange, since earlier: BackgroundWork?) -> Bool {
        guard let work else { return false }
        if let mode = change.mode {
            // a longer "wild" shows by its new end
            return work.mode == mode && (change.lasting == nil || earlier?.mode != mode || earlier?.until != work.until)
        }
        if let id = change.work { return work.work.first { $0.id == id }?.on == change.on }
        return work.first == change.first
    }
}
