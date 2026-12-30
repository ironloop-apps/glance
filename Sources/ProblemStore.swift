import Foundation
import Observation

/// Plain state machine for the follow-up checks after triggering a problem fix.
/// Kept free of SwiftUI so transitions can be verified directly in unit tests.
struct FixFollowUp: Equatable {
    enum Phase: Equatable {
        case idle
        case applying(ProblemFix)
        case polling(ProblemFix, checks: Int)
        case fixed(ProblemFix)
        case notFixed(ProblemFix, reason: String?)
    }

    enum CheckDecision: Equatable {
        case continueWaiting
        case doneFixed
        case doneNotFixed
    }

    private(set) var phase: Phase = .idle
    /// When it first read fine in these checks, if it still does.
    private var fineSince: TimeInterval?

    var isWorking: Bool {
        switch phase {
        case .applying, .polling: true
        case .idle, .fixed, .notFixed: false
        }
    }

    var activeFix: ProblemFix? {
        switch phase {
        case .applying(let fix), .polling(let fix, _): fix
        case .idle, .fixed, .notFixed: nil
        }
    }

    @discardableResult
    mutating func start(_ fix: ProblemFix) -> Bool {
        guard !isWorking else { return false }
        phase = .applying(fix)
        return true
    }

    /// Returns `true` when follow-up polling should run, `false` when the fix failed definitively.
    @discardableResult
    mutating func fixTriggered(succeeded: Bool, uncertain: Bool, error: String?) -> Bool {
        guard case .applying(let fix) = phase else { return false }
        if !succeeded && !uncertain {
            phase = .notFixed(fix, reason: error)
            return false
        }
        fineSince = nil
        phase = .polling(fix, checks: 0)
        return true
    }

    mutating func receiveCheck(
        _ result: Result<ProblemDetail, Error>,
        elapsed: TimeInterval,
        maxWait: TimeInterval = 90,
        staysFine: TimeInterval = 15
    ) -> CheckDecision {
        guard case .polling(let fix, let checks) = phase else { return .doneNotFixed }
        switch result {
        case .success(let detail):
            if detail.state == .fine {
                // Once isn't enough: what crashes again reads fine for its first seconds.
                let since = fineSince ?? elapsed
                fineSince = since
                if elapsed - since >= staysFine {
                    phase = .fixed(fix)
                    return .doneFixed
                }
                phase = .polling(fix, checks: checks + 1)
                return .continueWaiting
            }
            fineSince = nil
            // one that is still starting gets longer
            if elapsed >= (detail.state == .warning ? maxWait * 2 : maxWait) {
                phase = .notFixed(fix, reason: nil)
                return .doneNotFixed
            }
            phase = .polling(fix, checks: checks + 1)
            return .continueWaiting
        case .failure(let error):
            if Self.isTerminal(error) || elapsed >= maxWait {
                phase = .notFixed(fix, reason: error.localizedDescription)
                return .doneNotFixed
            }
            phase = .polling(fix, checks: checks + 1)
            return .continueWaiting
        }
    }

    mutating func resetForRefresh() {
        if case .notFixed = phase {
            phase = .idle
        }
    }

    /// It broke again after a fix that had worked.
    mutating func noticed(_ detail: ProblemDetail) {
        if case .fixed = phase, detail.state != .fine { phase = .idle }
    }

    private static func isTerminal(_ error: Error) -> Bool {
        guard let api = error as? APIError else { return false }
        switch api {
        case .notConfigured, .unauthorized, .server(404, nil):
            return true
        case .server, .transport, .unreadable:
            return false
        }
    }
}

@Observable
final class ProblemStore {
    struct Entry: Equatable {
        var detail: ProblemDetail?
        var loading = false
        var loadError: String?
        var followUp = FixFollowUp()
    }

    private(set) var entries: [ProblemSubject: Entry] = [:]
    /// Older servers answer 404 with no JSON `"error"`.
    private(set) var unsupported = false
    /// Triggers VoiceOver announcement when a fix finishes.
    private(set) var lastAnnouncement: (id: UUID, text: String)?

    private var orders: [ProblemSubject: InOrder] = [:]
    private var fixTasks: [ProblemSubject: Task<Void, Never>] = [:]
    private let server: Connection
    private let services: ServicesStore
    private let actions: ActionsStore
    private let initialDelay: Duration
    private let pollInterval: Duration
    private let maxWait: TimeInterval
    private let staysFine: TimeInterval
    private let onSettled: (@MainActor () async -> Void)?

    init(
        server: Connection = AppSettings.shared.connection,
        services: ServicesStore = ServicesStore(),
        actions: ActionsStore = ActionsStore(),
        initialDelay: Duration = .seconds(3),
        pollInterval: Duration = .seconds(5),
        maxWait: TimeInterval = 90,
        staysFine: TimeInterval = 15,
        onSettled: (@MainActor () async -> Void)? = nil
    ) {
        self.server = server
        self.services = services
        self.actions = actions
        self.initialDelay = initialDelay
        self.pollInterval = pollInterval
        self.maxWait = maxWait
        self.staysFine = staysFine
        self.onSettled = onSettled
    }

    func entry(for subject: ProblemSubject) -> Entry {
        entries[subject] ?? Entry()
    }

    func isFixing(_ subject: ProblemSubject) -> Bool {
        entries[subject]?.followUp.isWorking ?? false
    }

    @MainActor
    func load(_ subject: ProblemSubject, manualRefresh: Bool = false) async {
        guard server.isConfigured else { return }
        var current = entries[subject] ?? Entry()
        if manualRefresh {
            current.followUp.resetForRefresh()
        }
        // Do not clobber a running fix or flash loading while follow-up polls are active.
        if current.followUp.isWorking && !manualRefresh {
            return
        }
        current.loading = true
        current.loadError = nil
        entries[subject] = current
        do {
            let number = orders[subject, default: InOrder()].ask()
            let detail = try await server.client.problem(kind: subject.kind, name: subject.name)
            unsupported = false
            var updated = entries[subject] ?? current
            if orders[subject, default: InOrder()].isNews(number) {
                updated.detail = detail
                updated.followUp.noticed(detail)
            }
            updated.loading = false
            updated.loadError = nil
            entries[subject] = updated
        } catch APIError.server(404, nil) {
            unsupported = true
            var updated = entries[subject] ?? current
            updated.loading = false
            updated.loadError = nil
            entries[subject] = updated
        } catch {
            guard !isCancellation(error) else {
                var updated = entries[subject] ?? current
                updated.loading = false
                entries[subject] = updated
                return
            }
            var updated = entries[subject] ?? current
            updated.loading = false
            updated.loadError = error.localizedDescription
            entries[subject] = updated
        }
    }

    /// Starts the chosen fix using ServicesStore or ActionsStore and follows up in the store
    /// so leaving the screen and returning preserves progress.
    @MainActor
    func applyFix(_ fix: ProblemFix, for subject: ProblemSubject) {
        guard fix.isRunnable else { return }
        var current = entries[subject] ?? Entry()
        guard current.followUp.start(fix) else { return }
        entries[subject] = current

        fixTasks[subject]?.cancel()
        fixTasks[subject] = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.fixTasks.removeValue(forKey: subject) }

            let trigger = await self.runFix(fix)
            guard !Task.isCancelled else { return }

            var state = self.entries[subject] ?? Entry()
            let shouldPoll = state.followUp.fixTriggered(
                succeeded: trigger.succeeded,
                uncertain: trigger.uncertain,
                error: trigger.error
            )
            self.entries[subject] = state

            if !shouldPoll {
                await self.refreshQuietly(subject)
                let cause = self.entries[subject]?.detail?.cause
                let spoken = [trigger.error, cause].compactMap { $0 }.filter { !$0.isEmpty }.first
                self.announce(spoken.map { "That didn't fix it. \($0)" } ?? "That didn't fix it")
                await self.onSettled?()
                return
            }

            try? await Task.sleep(for: self.initialDelay)
            guard !Task.isCancelled else { return }

            let pollStart = Date()
            while !Task.isCancelled {
                let result: Result<ProblemDetail, Error>
                do {
                    let number = self.orders[subject, default: InOrder()].ask()
                    let detail = try await self.server.client.problem(kind: subject.kind, name: subject.name)
                    guard self.orders[subject, default: InOrder()].isNews(number) else { continue }
                    self.unsupported = false
                    result = .success(detail)
                } catch {
                    if isCancellation(error) { return }
                    result = .failure(error)
                }

                var updated = self.entries[subject] ?? Entry()
                if case .success(let detail) = result {
                    updated.detail = detail
                    updated.loadError = nil
                }
                let decision = updated.followUp.receiveCheck(
                    result,
                    elapsed: Date().timeIntervalSince(pollStart),
                    // a monitor looks only once a minute, and the server asks it later still
                    maxWait: subject.kind == .service ? self.maxWait : self.maxWait * 2,
                    staysFine: self.staysFine
                )
                self.entries[subject] = updated

                switch decision {
                case .doneFixed:
                    self.announce("Working again")
                    await self.onSettled?()
                    return
                case .doneNotFixed:
                    let cause = updated.detail?.cause
                    let spoken = (cause?.isEmpty == false) ? "That didn't fix it. \(cause!)" : "That didn't fix it"
                    self.announce(spoken)
                    await self.onSettled?()
                    return
                case .continueWaiting:
                    try? await Task.sleep(for: self.pollInterval)
                }
            }
        }
    }

    @MainActor
    func waitForFix(_ subject: ProblemSubject) async {
        await fixTasks[subject]?.value
    }

    @MainActor
    private func refreshQuietly(_ subject: ProblemSubject) async {
        let number = orders[subject, default: InOrder()].ask()
        if let detail = try? await server.client.problem(kind: subject.kind, name: subject.name),
           orders[subject, default: InOrder()].isNews(number) {
            var updated = entries[subject] ?? Entry()
            updated.detail = detail
            updated.loadError = nil
            entries[subject] = updated
        }
    }

    @MainActor
    private func runFix(_ fix: ProblemFix) async -> (succeeded: Bool, uncertain: Bool, error: String?) {
        if let service = fix.service, !service.isEmpty {
            let outcome = await services.performRestart(service, reportAlert: false)
            switch outcome {
            case .succeeded:
                return (true, false, nil)
            case .lostAnswer:
                return (false, true, nil)
            case .failed(let message):
                return (false, false, message)
            case .busy:
                while services.restarting.contains(service), !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(200))
                }
                return (false, true, nil)
            }
        }

        if let actionID = fix.action, !actionID.isEmpty {
            let action = actions.actions.first { $0.id == actionID } ?? HomelabAction(
                id: actionID,
                label: fix.label,
                description: fix.detail.isEmpty ? nil : fix.detail,
                kind: "command",
                confirm: fix.confirm,
                quick: nil,
                group: nil,
                destructive: nil,
                available: true
            )
            await actions.runAndWait(action)
            if actions.uncertain.contains(actionID) || actions.lost.contains(actionID) {
                return (false, true, nil)
            }
            if let error = actions.errors[actionID] {
                return (false, false, error)
            }
            if let result = actions.results[actionID], result.state == .failed {
                return (false, false, result.error ?? "The action failed.")
            }
            return (true, false, nil)
        }

        return (false, false, "No fix action provided.")
    }

    @MainActor
    private func announce(_ text: String) {
        lastAnnouncement = (UUID(), text)
    }
}
