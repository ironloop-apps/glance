import Foundation
import Observation

struct ActionGroup: Identifiable {
    let name: String
    let actions: [HomelabAction]

    var id: String { name }
    /// App installs are listed with the actions that build apps.
    var isApps: Bool { name.lowercased() == "apps" }
}

/// What the bar above the tabs says about a run that ended, or never began.
struct Notice: Equatable {
    let id = UUID()
    let action: String
    let state: JobState
    var uncertain = false

    var failed: Bool { state == .failed }
}

/// The output sheet: which action it follows. Runs of actions the server no
/// longer lists still need a title.
struct ShownRun: Identifiable {
    let id: String
    let title: String
}

@Observable
final class ActionsStore {
    private(set) var actions: [HomelabAction] = []
    private(set) var recent: [Job] = []
    private(set) var loaded = false
    private(set) var loadError: String?
    /// Why the list on screen is not the latest, after more than one miss.
    private(set) var stale: String?
    private var misses = 0
    /// Latest job of each action that is in flight, for progress on its row.
    private(set) var running: [String: Job?] = [:]
    /// Last finished run of each action this session, for its row.
    private(set) var results: [String: Job] = [:]
    /// Why an action could not be started or followed.
    private(set) var errors: [String: String] = [:]
    /// Actions whose run did start before contact was lost, so its output is still worth showing.
    private(set) var lost: Set<String> = []
    /// Actions whose start answer was lost or unreadable and not yet found in recent runs.
    private(set) var uncertain: Set<String> = []
    /// Earliest start time (`tapTime - 60s`) allowed when adopting a run for an uncertain action.
    private var uncertainSince: [String: Date] = [:]
    /// Runs already known at that tap: none of them is the one that was started.
    private var uncertainKnown: [String: Set<String>] = [:]
    /// The run that just ended; drives the haptic.
    private(set) var finished: Job?
    /// Counts runs that could not start, for the haptic.
    private(set) var refused = 0
    /// A result the bar above the tabs still has to show.
    private(set) var announced: Notice?
    /// Runs already told about, so none is told twice.
    private var told: Set<String> = []
    /// Runs already seen in this session, so an older one is never taken for a new start.
    private var knownJobIDs: Set<String> = []
    /// Running jobs whose per-job payload couldn't be read, so reloading doesn't loop on them.
    private var unreadableJobs: Set<String> = []
    /// Orders overlapping recent-job loads so an older answer never overwrites a newer one.
    private var recentSequence = 0
    private var order = InOrder()
    private var latestRecentSequence = 0
    /// Failures nobody has opened or closed yet, oldest first.
    private var unseen: [Notice] = []
    /// Running tasks by action ID, so callers such as ProblemStore can await completion.
    private var tasks: [String: Task<Void, Never>] = [:]
    /// The output sheet, on whatever tab is open.
    var shown: ShownRun? {
        didSet { if let shown { settleNotice(shown.id) } }
    }

    /// Actions on Home, in order. Nil until the first change: then the server's
    /// quick actions are used.
    private var pinnedIDs: [String]? {
        didSet { UserDefaults.standard.set(pinnedIDs, forKey: pinnedKey) }
    }
    /// Runs that ended before this were already shown, so a run that finished
    /// while the app was closed is announced once.
    private var seenUntil: Date {
        didSet { UserDefaults.standard.set(seenUntil, forKey: seenKey) }
    }

    // per server: another one has other actions and other runs
    private let pinnedKey: String
    private let seenKey: String
    let server: Connection
    private let recoverPolls: Int
    private let recoverInterval: Duration
    private let followInterval: Duration

    init(
        server: Connection = AppSettings.shared.connection,
        recoverPolls: Int = 3,
        recoverInterval: Duration = .seconds(3),
        followInterval: Duration = .seconds(2)
    ) {
        self.server = server
        self.recoverPolls = recoverPolls
        self.recoverInterval = recoverInterval
        self.followInterval = followInterval
        let defaults = UserDefaults.standard
        pinnedKey = "pinnedActions " + server.baseURL
        seenKey = "runsSeenUntil " + server.baseURL
        // builds before 100 kept one of each
        for (old, new) in [("pinnedActions", pinnedKey), ("runsSeenUntil", seenKey)] where server.isConfigured {
            guard let value = defaults.object(forKey: old) else { continue }
            defaults.set(value, forKey: new)
            defaults.removeObject(forKey: old)
        }
        pinnedIDs = defaults.stringArray(forKey: pinnedKey)
        let seen = defaults.object(forKey: seenKey) as? Date
        seenUntil = seen ?? Date()
        // or every launch would count as the first and announce nothing
        if seen == nil { UserDefaults.standard.set(seenUntil, forKey: seenKey) }
    }

    // MARK: Reading

    func isRunning(_ id: String) -> Bool { running.keys.contains(id) }

    /// The run in flight, else the newest one known for this action.
    func latest(_ id: String) -> Job? {
        if let now = running[id] ?? nil { return now }
        return ([results[id]].compactMap { $0 } + recent.filter { $0.action == id })
            .max { $0.startedAt < $1.startedAt }
    }

    func label(for id: String) -> String {
        actions.first { $0.id == id }?.label ?? id
    }

    /// The AI tab does this job, and shows what each choice has left.
    private func hasOwnTab(_ action: HomelabAction) -> Bool { action.id.hasPrefix("ai-") }

    /// What the Actions tab lists.
    var listed: [HomelabAction] { actions.filter { !hasOwnTab($0) && $0.isAvailable } }

    /// Server order decides both the group order and the order inside one.
    var groups: [ActionGroup] {
        var order: [String] = []
        var byName: [String: [HomelabAction]] = [:]
        for action in listed {
            let name = action.group ?? "Other"
            if byName[name] == nil { order.append(name) }
            byName[name, default: []].append(action)
        }
        return order.map { ActionGroup(name: $0, actions: byName[$0] ?? []) }
    }

    var backupActions: [HomelabAction] {
        actions.filter { ($0.group ?? "").localizedCaseInsensitiveContains("backup") }
    }

    /// What Home shows of them now.
    var pinned: [HomelabAction] { allPinned.filter(\.isAvailable) }

    private var allPinned: [HomelabAction] {
        guard let pinnedIDs else { return actions.filter { $0.quick ?? false } }
        return pinnedIDs.compactMap { id in actions.first { $0.id == id } }
    }

    func isPinned(_ id: String) -> Bool { allPinned.contains { $0.id == id } }

    func togglePin(_ id: String) {
        // keep pins of actions that are missing right now, e.g. from an old server
        var ids = pinnedIDs ?? allPinned.map(\.id)
        if let index = ids.firstIndex(of: id) { ids.remove(at: index) } else { ids.append(id) }
        pinnedIDs = ids
    }

    /// The newest run in flight, for the bar above the tabs.
    var barAction: String? {
        running.max { ($0.value?.startedAt ?? .distantFuture) < ($1.value?.startedAt ?? .distantFuture) }?.key
    }

    var barVisible: Bool { !running.isEmpty || announced != nil }

    // MARK: Loading

    @MainActor
    func load() async {
        guard server.isConfigured else { return }
        let number = order.ask()
        do {
            let latest = try await server.client.actions().actions
            // also an old answer says that the server is there
            misses = 0
            stale = nil
            guard order.isNews(number) else { return }
            let before = Set(actions.filter { !$0.isAvailable }.map(\.id))
            // set only when it changed, or everything showing it is worked out again on each refresh
            if latest != actions { actions = latest }
            // back on offer: a check mark from last time would read as "is on"
            for action in actions where action.isAvailable && before.contains(action.id) { results[action.id] = nil }
            loaded = true
            loadError = nil
        } catch {
            if isCancellation(error) || !order.isCurrent(number) { return }
            misses += 1
            let message: String
            if case APIError.server(404, _) = error {
                message = "This server has no actions."
            } else {
                message = error.localizedDescription
            }
            if !loaded {
                loadError = message
            } else if misses >= 2 {
                stale = message
            }
            return
        }
        await loadRecent()
    }

    private enum RecentLoad {
        case loaded, failed, unsupported
    }

    @MainActor @discardableResult
    private func loadRecent() async -> RecentLoad {
        recentSequence += 1
        let sequence = recentSequence
        let list: JobList
        do {
            list = try await server.client.recentJobs()
        } catch APIError.server(404, _) {
            return .unsupported
        } catch {
            return .failed
        }
        guard sequence > latestRecentSequence else { return .loaded }
        latestRecentSequence = sequence
        let priorKnown = knownJobIDs
        if list.jobs != recent { recent = list.jobs }
        knownJobIDs.formUnion(recent.map(\.id))

        let runningByAction = Dictionary(
            recent.filter(\.isRunning).map { ($0.action, $0) },
            uniquingKeysWith: { a, b in a.startedAt >= b.startedAt ? a : b }
        )
        let finishedByID = Dictionary(
            recent.filter { !$0.isRunning }.map { ($0.id, $0) },
            uniquingKeysWith: { a, _ in a }
        )

        // unreadable jobs that /jobs still lists as running keep the action blocked
        for (action, current) in running {
            guard let tracked = current, unreadableJobs.contains(tracked.id) else { continue }
            if let live = runningByAction[action], live.id == tracked.id {
                track(live)
                results[action] = live
            } else if let done = finishedByID[tracked.id] {
                running.removeValue(forKey: action)
                unreadableJobs.remove(done.id)
                if predatesUncertainStart(done) {
                    told.insert(done.id)
                    continue
                }
                settle(action)
                results[action] = done
                finished = done
                announce(done, followed: true)
            } else {
                running.removeValue(forKey: action)
            }
        }

        // runs started before this launch, or from somewhere else
        for job in recent where job.isRunning && !isRunning(job.action) && !told.contains(job.id) {
            if predatesUncertainStart(job) {
                // another run of it is going: the button stays blocked, the open question stays open
                running.updateValue(job, forKey: job.action)
                if unreadableJobs.contains(job.id) {
                    Task { await followViaRecent(job) }
                } else {
                    Task { await follow(job) }
                }
                continue
            }
            if unreadableJobs.contains(job.id) {
                if uncertain.remove(job.action) != nil {
                    uncertainSince.removeValue(forKey: job.action)
                    uncertainKnown.removeValue(forKey: job.action)
                    errors[job.action] = nil
                }
                running.updateValue(job, forKey: job.action)
                lost.insert(job.action)
                results[job.action] = job
                if errors[job.action] == nil {
                    errors[job.action] = APIError.unreadable.errorDescription
                }
                Task { await followViaRecent(job) }
            } else {
                running.updateValue(job, forKey: job.action)
                // contact is back
                settle(job.action)
                Task { await follow(job) }
            }
        }

        // an uncertain start has appeared already finished
        for job in recent.filter({ !$0.isRunning }).sorted(by: { $0.startedAt > $1.startedAt }) {
            guard uncertain.contains(job.action),
                  !(uncertainKnown[job.action] ?? priorKnown).contains(job.id),
                  job.startedAt >= (uncertainSince[job.action] ?? .distantFuture) else { continue }
            unreadableJobs.remove(job.id)
            settle(job.action)
            results[job.action] = job
            finished = job
            announce(job, followed: true)
        }

        // a run that was lost has ended after all
        for job in recent where !job.isRunning && lost.contains(job.action) && results[job.action]?.id == job.id {
            unreadableJobs.remove(job.id)
            settle(job.action)
            results[job.action] = job
            finished = job
            announce(job, followed: true)
        }
        // a later tap can have taken the note away that it was lost; what became of that tap stays open
        for job in recent where !job.isRunning && !isRunning(job.action) {
            if let shown = results[job.action], shown.id == job.id, shown.isRunning { results[job.action] = job }
        }
        for job in recent.filter({ !$0.isRunning && !isRunning($0.action) && ($0.endedAt ?? .distantPast) > seenUntil })
            .sorted(by: { ($0.endedAt ?? .distantPast) < ($1.endedAt ?? .distantPast) }) {
            // the end of an older run must not replace "may have started"
            if predatesUncertainStart(job) { continue }
            announce(job)
        }
        return .loaded
    }

    // MARK: Running

    /// Fires immediately and tracks the job in the background, so the tap never
    /// waits on the network and other actions stay usable.
    @MainActor
    func run(_ action: HomelabAction, showOutput: Bool = false) {
        guard !isRunning(action.id) else { return }
        let tapTime = Date()
        let cutoff = tapTime.addingTimeInterval(-60)
        running.updateValue(nil, forKey: action.id)
        settle(action.id)
        if showOutput { show(action.id) }
        let knownIDs = knownJobIDs
        let task = Task { @MainActor in
            defer { tasks.removeValue(forKey: action.id) }
            do {
                let job = try await server.client.run(action: action.id)
                knownJobIDs.insert(job.id)
                if job.action != action.id {
                    running.removeValue(forKey: action.id)
                    guard !isRunning(job.action) else { return }
                }
                running.updateValue(job, forKey: job.action)
                await follow(job)
            } catch APIError.transport(let message, let code) {
                if code?.isOffline == true {
                    running.removeValue(forKey: action.id)
                    failStart(action.id, with: message)
                    return
                }
                await recoverStart(
                    action.id,
                    cutoff: cutoff,
                    knownIDs: knownIDs,
                    showOutput: showOutput,
                    message: "No answer from the server; it may have started."
                )
            } catch APIError.server(let status, nil) where [502, 503, 504].contains(status) {
                // no words of its own: a gateway in front of the server gave up, and the request may have got through
                await recoverStart(
                    action.id,
                    cutoff: cutoff,
                    knownIDs: knownIDs,
                    showOutput: showOutput,
                    message: "No answer from the server; it may have started."
                )
            } catch APIError.unreadable {
                await recoverStart(
                    action.id,
                    cutoff: cutoff,
                    knownIDs: knownIDs,
                    showOutput: showOutput,
                    message: "The server's answer wasn't understood; it may have started."
                )
            } catch {
                running.removeValue(forKey: action.id)
                if isCancellation(error) {
                    if showOutput, shown?.id == action.id { shown = nil }
                } else {
                    failStart(action.id, with: error.localizedDescription)
                }
            }
        }
        tasks[action.id] = task
    }

    /// Starts the action if needed and waits until its tracked run completes.
    @MainActor
    func runAndWait(_ action: HomelabAction) async {
        if !isRunning(action.id) {
            run(action, showOutput: false)
        }
        await tasks[action.id]?.value
        while isRunning(action.id), !Task.isCancelled {
            try? await Task.sleep(for: followInterval)
        }
    }

    @MainActor
    private func recoverStart(
        _ actionID: String,
        cutoff: Date,
        knownIDs: Set<String>,
        showOutput: Bool,
        message: String
    ) async {
        for attempt in 0...recoverPolls {
            if attempt > 0 {
                try? await Task.sleep(for: recoverInterval)
                if Task.isCancelled {
                    running.removeValue(forKey: actionID)
                    if showOutput, shown?.id == actionID { shown = nil }
                    return
                }
            }
            let recentStatus = await loadRecent()
            if Task.isCancelled {
                running.removeValue(forKey: actionID)
                if showOutput, shown?.id == actionID { shown = nil }
                return
            }
            if let live = recent.filter({
                $0.action == actionID && $0.isRunning && !knownIDs.contains($0.id) && $0.startedAt >= cutoff && !unreadableJobs.contains($0.id)
            }).max(by: { $0.startedAt < $1.startedAt }) {
                running.updateValue(live, forKey: actionID)
                await follow(live)
                return
            }
            if let done = recent.filter({
                $0.action == actionID && !$0.isRunning && !knownIDs.contains($0.id) && $0.startedAt >= cutoff
            }).max(by: { $0.startedAt < $1.startedAt }) {
                running.removeValue(forKey: actionID)
                results[actionID] = done
                finished = done
                announce(done, followed: true)
                return
            }
            if recentStatus == .unsupported { break }
        }
        running.removeValue(forKey: actionID)
        markUncertain(actionID, cutoff: cutoff, knownIDs: knownIDs, with: message)
    }

    func show(_ id: String) {
        shown = ShownRun(id: id, title: label(for: id))
    }

    /// Written only when it changed: every row and tile reads `running`, and is worked out again, with its open menu.
    @MainActor
    private func track(_ job: Job) {
        if let known = running[job.action], known == job { return }
        running.updateValue(job, forKey: job.action)
    }

    /// Follows a run that is already in `running` until it ends.
    @MainActor
    private func follow(_ job: Job) async {
        knownJobIDs.insert(job.id)
        do {
            let done = try await settle(job) { [weak self] in
                self?.track($0)
            }
            knownJobIDs.insert(done.id)
            running.removeValue(forKey: job.action)
            if predatesUncertainStart(done) {
                told.insert(done.id)
            } else {
                settle(job.action)
                results[job.action] = done
                finished = done
                announce(done, followed: true)
            }
        } catch {
            if predatesUncertainStart(job) {
                if case APIError.unreadable = error {
                    unreadableJobs.insert(job.id)
                    await followViaRecent(job)
                } else {
                    running.removeValue(forKey: job.action)
                }
                await load()
                return
            }
            if case APIError.unreadable = error {
                unreadableJobs.insert(job.id)
                lost.insert(job.action)
                results[job.action] = job
                errors[job.action] = error.localizedDescription
                await followViaRecent(job)
                await load()
                return
            }
            running.removeValue(forKey: job.action)
            lost.insert(job.action)
            results[job.action] = job
            if case APIError.server(404, _) = error {
                errors[job.action] = "The server no longer knows this run, so how it ended is unknown."
            } else if !isCancellation(error) {
                errors[job.action] = "Lost contact with the server. The run may still be going."
            }
        }
        // what can be run may have changed, e.g. pausing makes room for resuming
        await load()
    }

    @MainActor
    private func followViaRecent(_ job: Job) async {
        func stopTracking() {
            if (running[job.action] ?? nil)?.id == job.id {
                running.removeValue(forKey: job.action)
            }
        }
        var misses = 0
        while (running[job.action] ?? nil)?.id == job.id {
            if Task.isCancelled {
                stopTracking()
                return
            }
            let status = await loadRecent()
            if Task.isCancelled {
                stopTracking()
                return
            }
            switch status {
            case .loaded:
                misses = 0
                guard (running[job.action] ?? nil)?.id == job.id,
                      let updated = recent.first(where: { $0.id == job.id }),
                      updated.isRunning else { return }
            case .unsupported:
                stopTracking()
                return
            case .failed:
                misses += 1
                if misses >= 15 {
                    stopTracking()
                    return
                }
            }
            try? await Task.sleep(for: followInterval)
        }
    }

    /// Polls until the job ends. A dropped connection is not a failed job, so a
    /// few errors in a row are tolerated.
    @MainActor
    private func settle(_ job: Job, update: (Job) -> Void) async throws -> Job {
        var current = job
        var failures = 0
        while current.isRunning {
            try await Task.sleep(for: followInterval)
            do {
                current = try await server.client.job(id: job.id)
                failures = 0
                update(current)
            } catch {
                failures += 1
                if case APIError.server(404, _) = error { throw error }
                if case APIError.unreadable = error { throw error }
                if failures >= 15 || isCancellation(error) { throw error }
            }
        }
        return current
    }

    // MARK: Results

    @MainActor
    private func failStart(_ action: String, with message: String) {
        errors[action] = message
        if shown?.id != action { show(Notice(action: action, state: .failed)) }
        refused += 1
    }

    @MainActor
    private func markUncertain(_ action: String, cutoff: Date, knownIDs: Set<String>, with message: String) {
        uncertain.insert(action)
        uncertainSince[action] = cutoff
        uncertainKnown[action] = knownIDs
        errors[action] = message
        if shown?.id != action { show(Notice(action: action, state: .unknown, uncertain: true)) }
    }

    /// Nothing is wrong with this action any more.
    private func settle(_ action: String) {
        errors[action] = nil
        lost.remove(action)
        uncertain.remove(action)
        uncertainSince.removeValue(forKey: action)
        uncertainKnown.removeValue(forKey: action)
    }

    /// True for a run that began before a tap whose outcome is still unknown, so it can't be that tap's run.
    private func predatesUncertainStart(_ job: Job) -> Bool {
        guard uncertain.contains(job.action), let since = uncertainSince[job.action] else { return false }
        return job.startedAt < since
    }

    /// A run followed to its end is always news; the server's clock may be behind this one's.
    private func announce(_ job: Job, followed: Bool = false) {
        let ended = job.endedAt ?? Date()
        guard followed || ended > seenUntil, told.insert(job.id).inserted else { return }
        seenUntil = max(seenUntil, ended)
        // already looking at it
        guard shown?.id != job.action else { return }
        show(Notice(action: job.action, state: job.state))
    }

    /// A failure or unknown result stays until it is opened or closed, and nothing pushes it aside.
    private func show(_ notice: Notice) {
        unseen.removeAll { $0.action == notice.action }
        if notice.state != .succeeded { unseen.append(notice) }
        announced = unseen.first ?? notice
        guard notice.state == .succeeded, announced == notice else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(8))
            if announced == notice { announced = nil }
        }
    }

    private func settleNotice(_ action: String) {
        unseen.removeAll { $0.action == action }
        if announced?.action == action || announced == nil { announced = unseen.first }
    }

    func dismissAnnouncement() {
        if let announced { settleNotice(announced.action) }
    }
}
