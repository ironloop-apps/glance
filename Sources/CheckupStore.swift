import Foundation
import Observation

/// The nightly check-up. Mode and message switches apply at once; finding choices are
/// shown as saved only once the server confirms them.
@Observable
final class CheckupStore {
    private(set) var checkup: Checkup?
    private(set) var loadError: String?
    /// Older servers have no such endpoint.
    private(set) var unsupported = false
    private(set) var details: [String: AppFindingDetail] = [:]
    private(set) var detailErrors: [String: String] = [:]
    /// Findings already seen on this device, by `seenMark`.
    private var seenIDs: Set<String>
    private var legacySeenUntil: Date?

    static let modeKey = "mode"
    static let notifyKey = "notify"

    static let new = "new"
    static let wanted = "wanted"
    static let notWanted = "notWanted"
    static let done = "done"
    static let gone = "gone"
    static let knownStates: Set<String> = [new, wanted, notWanted, done, gone]

    private var pending: [String: CheckupChange] = [:]
    private var tracker = RefusalTracker<CheckupChange>()
    private var presses: [String: Int] = [:]
    /// Counts confirmed changes: an answer asked for before one is out of date.
    private var confirmations = 0
    private var order = InOrder()
    /// One change at a time, in the order they were pressed.
    private var last: Task<Void, Never>?

    private let server: Connection
    private let seenKey: String

    init(server: Connection = AppSettings.shared.connection) {
        self.server = server
        let defaults = UserDefaults.standard
        seenKey = "checkupSeenIDs " + server.baseURL
        if let saved = defaults.stringArray(forKey: seenKey) {
            seenIDs = Set(saved)
        } else {
            seenIDs = []
            legacySeenUntil = defaults.object(forKey: "checkupSeenUntil " + server.baseURL) as? Date
        }
    }

    /// Why a change did not happen, by what was changed: `modeKey`, `notifyKey` or a finding.
    var refusals: [String: String] { tracker.reasons }
    /// Keys whose last change timed out or dropped and could not be checked yet.
    var unsure: Set<String> { tracker.unsure }
    var refused: Int { tracker.count }

    var isConfigured: Bool { server.isConfigured }
    var mode: String { pending[Self.modeKey]?.mode ?? checkup?.mode ?? "" }
    var notify: Bool { pending[Self.notifyKey]?.notify ?? checkup?.notify ?? false }
    func isChanging(_ key: String) -> Bool { pending[key] != nil }

    /// What is to become of a finding, as confirmed by the server.
    func state(of finding: AppFinding) -> String { finding.state }

    func pendingWant(for id: String) -> String? { pending[id]?.want }

    func savingLabel(for id: String) -> String? {
        switch pending[id]?.want {
        case "yes": "Want it"
        case "no": "Not wanted"
        case "undecided": "Decide later"
        default: nil
        }
    }

    static func canDecide(_ finding: AppFinding) -> Bool {
        [new, wanted, notWanted].contains(finding.state)
    }

    static func targetState(for want: Bool?) -> String {
        switch want {
        case .some(true): wanted
        case .some(false): notWanted
        case .none: new
        }
    }

    /// New ones not seen in the list yet.
    var unseen: [AppFinding] {
        (checkup?.findings ?? []).filter { state(of: $0) == Self.new && !seenIDs.contains(Self.seenMark($0)) }
    }

    /// One that was fixed and is back keeps its id, but was found anew.
    private static func seenMark(_ finding: AppFinding) -> String { "\(finding.id) \(Int(finding.foundAt.timeIntervalSince1970))" }

    @MainActor
    func markSeen() {
        guard let findings = checkup?.findings else { return }
        let current = Set(findings.map(Self.seenMark))
        guard seenIDs != current else { return }
        seenIDs = current
        UserDefaults.standard.set(Array(current).sorted(), forKey: seenKey)
    }

    @MainActor
    func setMode(_ mode: String) {
        guard mode != self.mode else { return }
        change(CheckupChange(mode: mode), key: Self.modeKey)
    }

    @MainActor
    func setNotify(_ on: Bool) { change(CheckupChange(notify: on), key: Self.notifyKey) }

    /// Yes, no, or nil to decide later.
    @MainActor
    func want(_ finding: AppFinding, _ yes: Bool?) {
        guard Self.canDecide(finding), !isChanging(finding.id) else { return }
        let target = Self.targetState(for: yes)
        guard target != finding.state else { return }
        change(CheckupChange(finding: finding.id, want: yes.map { $0 ? "yes" : "no" } ?? "undecided"), key: finding.id)
    }

    @MainActor @discardableResult
    func load() async -> Bool {
        guard server.isConfigured else { return false }
        let before = confirmations, number = order.ask()
        do {
            let now = try await server.client.checkup()
            guard before == confirmations, order.isNews(number) else { return true }
            checkup = now
            loadError = nil
            unsupported = false
            reconcileSeen(with: now.findings)
            tracker.reconcile { change in
                if made(change) { return true }
                guard let id = change.finding else { return false }
                guard let finding = checkup?.findings.first(where: { $0.id == id }) else { return true }
                return !Self.canDecide(finding)
            }
            return true
        } catch APIError.server(404, _) {
            checkup = nil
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
        var uncertain = false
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
                uncertain = (error as? APIError)?.isDefiniteRefusal != true
            }
        }
        guard presses[key] == press else { return }
        pending[key] = nil
        tracker.record(key: key, reason: why, uncertain: uncertain, entry: change)
    }

    private func reconcileSeen(with findings: [AppFinding]) {
        let current = Set(findings.map(Self.seenMark))
        var next = seenIDs.intersection(current)
        if let cutoff = legacySeenUntil {
            legacySeenUntil = nil
            next.formUnion(findings.filter { $0.foundAt <= cutoff }.map(Self.seenMark))
            UserDefaults.standard.removeObject(forKey: "checkupSeenUntil " + server.baseURL)
        }
        guard next != seenIDs else { return }
        seenIDs = next
        UserDefaults.standard.set(Array(next).sorted(), forKey: seenKey)
    }

    private func made(_ change: CheckupChange) -> Bool {
        guard let checkup else { return false }
        if let mode = change.mode { return checkup.mode == mode }
        if let notify = change.notify { return checkup.notify == notify }
        let states = ["yes": Self.wanted, "no": Self.notWanted, "undecided": Self.new]
        return checkup.findings.first { $0.id == change.finding }?.state == change.want.flatMap { states[$0] }
    }
}

extension AppFinding {
    /// Short plain-language note explaining what "Want it" and "Not wanted" do.
    var decisionFooter: String {
        let want = hasFix == true
            ? "“Want it” marks this and keeps the change for the next version."
            : "“Want it” marks this to be fixed; no change is ready yet."
        return "\(want) Nothing is built or released by itself. “Not wanted” never comes back."
    }

    /// Short label on the list row for why a finding is already resolved, or serious.
    var rowNote: (text: String, isSerious: Bool)? {
        switch state {
        case CheckupStore.done: ("Fixed in the app", false)
        case CheckupStore.gone: ("Changed since it was found", false)
        default: serious ? ("Serious: \(kind.lowercased())", true) : nil
        }
    }

    /// Plain-language message on the finding page when it can no longer be decided.
    var closedNote: String {
        switch state {
        case CheckupStore.done: "This is already fixed in the app."
        case CheckupStore.gone: "The part of the app this was about has changed since."
        default: "Glance doesn’t know this status yet."
        }
    }
}
