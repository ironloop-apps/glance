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
    let failed: Bool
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
    /// False until the server's recent list has answered at least once.
    private var hasLoadedRecent = false
    /// Running jobs whose per-job payload couldn't be read, so reloading doesn't loop on them.
    private var unreadableJobs: Set<String> = []
    /// Failures nobody has opened or closed yet, oldest first.
    private var unseen: [Notice] = []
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

    init(server: Connection = AppSettings.shared.connection) {
        self.server = server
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
        do {
            let before = Set(actions.filter { !$0.isAvailable }.map(\.id))
            actions = try await server.client.actions().actions
            // back on offer: a check mark from last time would read as "is on"
            for action in actions where action.isAvailable && before.contains(action.id) { results[action.id] = nil }
            loaded = true
            loadError = nil
            misses = 0
            stale = nil
        } catch {
            if isCancellation(error) { return }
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

    @MainActor
    private func loadRecent() async {
        // older servers have no such endpoint; the list is optional
        guard let list = try? await server.client.recentJobs() else { return }
        hasLoadedRecent = true
        recent = list.jobs
        knownJobIDs.formUnion(recent.map(\.id))
        // runs started before this launch, or from somewhere else
        for job in recent where job.isRunning && !isRunning(job.action) && !unreadableJobs.contains(job.id) {
            running.updateValue(job, forKey: job.action)
            // contact is back
            settle(job.action)
            Task { await follow(job) }
        }
        // a run that was lost has ended after all
        for job in recent where !job.isRunning && lost.contains(job.action) && results[job.action]?.id == job.id {
            unreadableJobs.remove(job.id)
            settle(job.action)
            results[job.action] = job
        }
        for job in recent.filter({ !$0.isRunning && ($0.endedAt ?? .distantPast) > seenUntil })
            .sorted(by: { ($0.endedAt ?? .distantPast) < ($1.endedAt ?? .distantPast) }) {
            announce(job)
        }
    }

    // MARK: Running

    /// Fires immediately and tracks the job in the background, so the tap never
    /// waits on the network and other actions stay usable.
    @MainActor
    func run(_ action: HomelabAction, showOutput: Bool = false) {
        guard !isRunning(action.id) else { return }
        running.updateValue(nil, forKey: action.id)
        settle(action.id)
        if showOutput { show(action.id) }
        let hadRecent = hasLoadedRecent
        let knownIDs = knownJobIDs
        Task {
            do {
                let job = try await server.client.run(action: action.id)
                knownJobIDs.insert(job.id)
                if job.action != action.id { running.removeValue(forKey: action.id) }
                running.updateValue(job, forKey: job.action)
                await follow(job)
            } catch APIError.transport(let message, let code) {
                if code?.isOffline == true {
                    running.removeValue(forKey: action.id)
                    failStart(action.id, with: message)
                    return
                }
                await loadRecent()
                if Task.isCancelled {
                    running.removeValue(forKey: action.id)
                    return
                }
                if let live = recent.filter({ $0.action == action.id && $0.isRunning && !unreadableJobs.contains($0.id) })
                    .max(by: { $0.startedAt < $1.startedAt }) {
                    running.updateValue(live, forKey: action.id)
                    await follow(live)
                    return
                }
                running.removeValue(forKey: action.id)
                if hadRecent,
                   let done = recent.filter({ $0.action == action.id && !$0.isRunning && !knownIDs.contains($0.id) })
                    .max(by: { $0.startedAt < $1.startedAt }) {
                    results[action.id] = done
                    finished = done
                    announce(done, followed: true)
                    return
                }
                failStart(action.id, with: "No answer from the server; it may have started.")
            } catch {
                running.removeValue(forKey: action.id)
                if !isCancellation(error) {
                    failStart(action.id, with: error.localizedDescription)
                }
            }
        }
    }

    func show(_ id: String) {
        shown = ShownRun(id: id, title: label(for: id))
    }

    /// Follows a run that is already in `running` until it ends.
    @MainActor
    private func follow(_ job: Job) async {
        knownJobIDs.insert(job.id)
        do {
            let done = try await settle(job) { [weak self] in
                self?.running.updateValue($0, forKey: job.action)
            }
            knownJobIDs.insert(done.id)
            running.removeValue(forKey: job.action)
            settle(job.action)
            results[job.action] = done
            finished = done
            announce(done, followed: true)
        } catch {
            running.removeValue(forKey: job.action)
            lost.insert(job.action)
            results[job.action] = job
            if case APIError.server(404, _) = error {
                errors[job.action] = "The server no longer knows this run, so how it ended is unknown."
            } else if case APIError.unreadable = error {
                unreadableJobs.insert(job.id)
                errors[job.action] = error.localizedDescription
            } else if !isCancellation(error) {
                errors[job.action] = "Lost contact with the server. The run may still be going."
            }
        }
        // what can be run may have changed, e.g. pausing makes room for resuming
        await load()
    }

    /// Polls until the job ends. A dropped connection is not a failed job, so a
    /// few errors in a row are tolerated.
    @MainActor
    private func settle(_ job: Job, update: (Job) -> Void) async throws -> Job {
        var current = job
        var failures = 0
        while current.isRunning {
            try await Task.sleep(for: .seconds(2))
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
        if shown?.id != action { show(Notice(action: action, failed: true)) }
        refused += 1
    }

    /// Nothing is wrong with this action any more.
    private func settle(_ action: String) {
        errors[action] = nil
        lost.remove(action)
    }

    /// A run followed to its end is always news; the server's clock may be behind this one's.
    private func announce(_ job: Job, followed: Bool = false) {
        let ended = job.endedAt ?? Date()
        guard followed || ended > seenUntil, told.insert(job.id).inserted else { return }
        seenUntil = max(seenUntil, ended)
        // already looking at it
        guard shown?.id != job.action else { return }
        show(Notice(action: job.action, failed: job.state == .failed))
    }

    /// A failure stays until it is opened or closed, and nothing pushes it aside.
    private func show(_ notice: Notice) {
        unseen.removeAll { $0.action == notice.action }
        if notice.failed { unseen.append(notice) }
        announced = unseen.first ?? notice
        guard !notice.failed, announced == notice else { return }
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
