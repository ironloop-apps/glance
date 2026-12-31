import Foundation
import Observation

/// Tracks refused changes, whether their outcome is unsure, and drops them once confirmed.
struct RefusalTracker<Entry> {
    private(set) var reasons: [String: String] = [:]
    private(set) var unsure: Set<String> = []
    private(set) var count = 0
    private var entries: [String: Entry] = [:]

    mutating func record(key: String, reason: String?, uncertain: Bool, entry: Entry) {
        reasons[key] = reason
        if reason != nil {
            if uncertain { unsure.insert(key) } else { unsure.remove(key) }
            entries[key] = entry
            count += 1
        } else {
            unsure.remove(key)
            entries[key] = nil
        }
    }

    mutating func reconcile(using shouldDrop: (Entry) -> Bool) {
        for (key, entry) in entries {
            if shouldDrop(entry) {
                reasons[key] = nil
                unsure.remove(key)
                entries[key] = nil
            } else {
                unsure.remove(key)
            }
        }
    }

    mutating func reset() {
        reasons = [:]
        unsure = []
        entries = [:]
    }
}

/// The background work's settings. A change shows at once, and goes back with the
/// reason when the server refuses it.
@Observable
final class BackgroundStore {
    private(set) var work: BackgroundWork?
    private(set) var loadError: String?
    /// Older servers have no such endpoint.
    private(set) var unsupported = false

    static let modeKey = "mode"
    static let firstKey = "first"
    static let wild = "wild"

    /// What was pressed and is not confirmed yet, by what it changes.
    private var wanted: [String: BackgroundChange] = [:]
    private var tracker = RefusalTracker<(change: BackgroundChange, earlier: BackgroundWork?)>()
    private var presses: [String: Int] = [:]
    /// Counts confirmed changes: an answer asked for before one is out of date.
    private var confirmations = 0
    private var order = InOrder()
    /// One change at a time, in the order they were pressed.
    private var last: Task<Void, Never>?

    private let server: Connection

    init(server: Connection = AppSettings.shared.connection) {
        self.server = server
    }

    /// Why a change did not happen, by what was changed: `modeKey`, `firstKey` or a kind.
    var refusals: [String: String] { tracker.reasons }
    /// Keys whose last change timed out or dropped and could not be checked yet.
    var unsure: Set<String> { tracker.unsure }
    var refused: Int { tracker.count }

    var mode: String { wanted[Self.modeKey]?.mode ?? work?.mode ?? "" }
    var first: String { wanted[Self.firstKey]?.first ?? work?.first ?? "" }
    var changingMode: Bool { wanted[Self.modeKey] != nil }
    var changingFirst: Bool { wanted[Self.firstKey] != nil }

    func isOn(_ kind: BackgroundWork.Kind) -> Bool { wanted[Self.key(kind.id)]?.on ?? kind.on }
    func isChanging(_ kind: BackgroundWork.Kind) -> Bool { wanted[Self.key(kind.id)] != nil }
    func isUnsure(_ kind: BackgroundWork.Kind) -> Bool { unsure.contains(Self.key(kind.id)) }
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
        let before = confirmations, number = order.ask()
        do {
            let now = try await server.client.background()
            guard before == confirmations, order.isNews(number) else { return true }
            work = now
            loadError = nil
            unsupported = false
            tracker.reconcile { made($0.change, since: $0.earlier) }
            return true
        } catch APIError.server(404, _) {
            work = nil
            loadError = nil
            unsupported = true
            tracker.reset()
            return true
        } catch {
            if !isCancellation(error), order.isCurrent(number) { loadError = error.localizedDescription }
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
        var uncertain = false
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
                uncertain = (error as? APIError)?.isDefiniteRefusal != true
            }
        }
        guard presses[key] == press else { return }
        wanted[key] = nil
        tracker.record(key: key, reason: why, uncertain: uncertain, entry: (change, earlier))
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
