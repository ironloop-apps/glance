import Foundation
import Observation

/// The nightly check-up. A change shows at once, and goes back with the reason when the
/// server refuses it.
@Observable
final class CheckupStore {
    private(set) var checkup: Checkup?
    private(set) var loadError: String?
    /// Older servers have no such endpoint.
    private(set) var unsupported = false
    private(set) var details: [String: AppFindingDetail] = [:]
    private(set) var detailErrors: [String: String] = [:]
    /// Why a change did not happen, by what was changed: `modeKey`, `notifyKey` or a finding.
    private(set) var refusals: [String: String] = [:]
    private(set) var refused = 0
    /// Findings from before this were on screen already.
    private var seenUntil: Date

    static let modeKey = "mode"
    static let notifyKey = "notify"

    static let new = "new"
    static let wanted = "wanted"
    static let notWanted = "notWanted"

    private var pending: [String: CheckupChange] = [:]
    private var presses: [String: Int] = [:]
    /// Counts confirmed changes: an answer asked for before one is out of date.
    private var confirmations = 0
    /// One change at a time, in the order they were pressed.
    private var last: Task<Void, Never>?

    private let server: Connection
    private let seenKey: String

    init(server: Connection = AppSettings.shared.connection) {
        self.server = server
        seenKey = "checkupSeenUntil " + server.baseURL
        seenUntil = UserDefaults.standard.object(forKey: seenKey) as? Date ?? .distantPast
    }

    var mode: String { pending[Self.modeKey]?.mode ?? checkup?.mode ?? "" }
    var notify: Bool { pending[Self.notifyKey]?.notify ?? checkup?.notify ?? false }
    func isChanging(_ key: String) -> Bool { pending[key] != nil }

    /// What is to become of a finding, as last pressed.
    func state(of finding: AppFinding) -> String {
        switch pending[finding.id]?.want {
        case "yes": Self.wanted
        case "no": Self.notWanted
        case "undecided": Self.new
        default: finding.state
        }
    }

    /// New ones nobody has seen in the list.
    var unseen: [AppFinding] {
        (checkup?.findings ?? []).filter { state(of: $0) == Self.new && $0.foundAt > seenUntil }
    }

    @MainActor
    func markSeen() {
        guard let newest = checkup?.findings.map(\.foundAt).max(), newest > seenUntil else { return }
        seenUntil = newest
        UserDefaults.standard.set(newest, forKey: seenKey)
    }

    @MainActor
    func setMode(_ mode: String) {
        guard mode != self.mode else { return }
        change(CheckupChange(mode: mode), key: Self.modeKey)
    }

    @MainActor
    func setNotify(_ on: Bool) { change(CheckupChange(notify: on), key: Self.notifyKey) }

    /// Yes, no, or nil to leave it open again.
    @MainActor
    func want(_ finding: AppFinding, _ yes: Bool?) {
        change(CheckupChange(finding: finding.id, want: yes.map { $0 ? "yes" : "no" } ?? "undecided"), key: finding.id)
    }

    @MainActor @discardableResult
    func load() async -> Bool {
        guard server.isConfigured else { return false }
        do {
            let before = confirmations
            let now = try await server.client.checkup()
            guard before == confirmations else { return true }
            checkup = now
            loadError = nil
            unsupported = false
            return true
        } catch APIError.server(404, _) {
            checkup = nil
            loadError = nil
            unsupported = true
            return true
        } catch {
            if !isCancellation(error) { loadError = error.localizedDescription }
            return false
        }
    }

    @MainActor
    func loadDetail(_ id: String) async {
        do {
            details[id] = try await server.client.checkupFinding(id: id)
            detailErrors[id] = nil
        } catch {
            if !isCancellation(error) { detailErrors[id] = error.localizedDescription }
        }
    }

    @MainActor
    private func change(_ change: CheckupChange, key: String) {
        let press = (presses[key] ?? 0) + 1
        presses[key] = press
        // an old refusal stays until the answer: taking its line away would move what is under the finger
        pending[key] = change
        let before = last
        last = Task { @MainActor in
            await before?.value
            // pressed again meanwhile: only the newest counts
            guard presses[key] == press else { return }
            await send(change, key: key, press: press)
        }
    }

    @MainActor
    private func send(_ change: CheckupChange, key: String, press: Int) async {
        var why: String?
        do {
            checkup = try await server.client.changeCheckup(change)
            confirmations += 1
            loadError = nil
        } catch {
            // the answer may be lost and the change made, so ask how things are
            why = error.localizedDescription.asSentence
            if await load() {
                if made(change) { why = nil }
            } else {
                why = "It may not have changed. " + (why ?? "")
            }
        }
        guard presses[key] == press else { return }
        pending[key] = nil
        refusals[key] = why
        if why != nil { refused += 1 }
    }

    private func made(_ change: CheckupChange) -> Bool {
        guard let checkup else { return false }
        if let mode = change.mode { return checkup.mode == mode }
        if let notify = change.notify { return checkup.notify == notify }
        let states = ["yes": Self.wanted, "no": Self.notWanted, "undecided": Self.new]
        return checkup.findings.first { $0.id == change.finding }?.state == change.want.flatMap { states[$0] }
    }
}
