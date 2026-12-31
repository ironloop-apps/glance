import Foundation
@testable import Glance

/// Actions: running, following output, finishing, failing, refused, two at once, started elsewhere,
/// connection cut and resumed, stale list refreshes, and pinned actions on Home.
@MainActor
final class ActionsArea: Area {
    static let title = "Actions"

    // 0: normal start, 1: job already running elsewhere on server
    static let setup = [2]

    enum Do: Int, CaseIterable {
        case load, runAction, doubleTap, deliver, togglePin, startElsewhere, finishElsewhere, dismissNotice, openSheet
    }

    static let ops: [Op] = Do.allCases.map { d in
        switch d {
        case .load: Op(name: "load", weight: 14, a: 2, kind: "load")
        case .runAction: Op(name: "runAction", weight: 22, a: 7, b: 2, kind: "run", choosesFirst: true)
        case .doubleTap: Op(name: "doubleTap", weight: 8, a: 7, kind: "doubleTap")
        case .deliver: Op(name: "deliver", weight: 32, a: 7, b: 2, kind: "deliver")
        case .togglePin: Op(name: "togglePin", weight: 10, a: 6, kind: "pin")
        case .startElsewhere: Op(name: "startElsewhere", weight: 6, a: 5, kind: "elsewhere")
        case .finishElsewhere: Op(name: "finishElsewhere", weight: 8, a: 2, kind: "finishElsewhere")
        case .dismissNotice: Op(name: "dismissNotice", weight: 6, kind: "dismiss")
        case .openSheet: Op(name: "openSheet", weight: 4, a: 7, kind: "sheet")
        }
    }

    private struct ServerJob {
        var id: String
        var action: String
        var state: String
        var startedAt: Date
        var endedAt: Date?
        var tail: [String]
        var error: String?
        var unreadable = false
        var missing = false

        func dict() -> [String: Any] {
            var d: [String: Any] = [
                "id": id,
                "action": action,
                "state": state,
                "started_at": Net.stamp(startedAt),
                "tail": tail,
            ]
            if let endedAt { d["ended_at"] = Net.stamp(endedAt) }
            if let error { d["error"] = error }
            return d
        }
    }

    private static let actionSpecs: [(id: String, label: String, group: String?, quick: Bool)] = [
        ("host-uptime", "Check host agent", "Checks", false),
        ("backup-now", "Run backup now", "Backups", false),
        ("backup-weekly-retry", "Retry weekly backup", "Backups", false),
        ("filter-pause-5", "Pause filtering 5 min", "DNS filter", true),
        ("filter-resume", "Resume filtering", "DNS filter", true),
        ("index-refresh", "Refresh index", "Maintenance", false),
        ("ai-use-gemini", "AI: use Gemini", "AI", false),
    ]

    private var net = Net()
    private var store: ActionsStore!
    private var stage: Stage!
    private var wallAnchor = Date()
    private var seq = 0

    // Simulated server state
    private var filterPaused = false
    private var serverJobs: [ServerJob] = []
    private var jobCounter = 0

    // Truth
    private var pinnedTruth: [String]?
    private var announcedNotices: [UUID: String] = [:] // notice.id -> job/action summary
    private var actionRequestsSeen: [String: Int] = [:]
    private var loadTasks: [Task<Void, Never>] = []
    private var completedLoads = 0
    private var pendingExternalLoads = 0
    private var knownFinishedIDs: Set<String> = []
    private var unreadableIDs: Set<String> = []
    private var lostStartMeta: [String: (action: String, startedOnServer: Bool, hadOlderJob: Bool)] = [:]
    private var expectedActionsAvail: [String: Bool] = [:]
    private var actionsSnapshot: [Int: (actions: [[String: Any]], filterPaused: Bool)] = [:]
    private var jobsSnapshot: [Int: [[String: Any]]] = [:]
    private var actionsShownFlightID = 0
    private var jobsShownFlightID = 0
    private var expectedJobIDs: [String] = []
    private var actionsMisses = 0
    private var initialLoadDone = false

    init() {}

    func cleanup() {
        for t in loadTasks { t.cancel() }
        loadTasks.removeAll()
        net.uninstall()
    }

    private func nextStamp(offset: TimeInterval = 0) -> Date {
        seq += 1
        return wallAnchor.addingTimeInterval(offset + Double(seq) * 0.01)
    }

    private func catalog() -> [HomelabAction] {
        Self.actionSpecs.map { spec in
            let avail: Bool
            if spec.id == "filter-pause-5" { avail = !filterPaused }
            else if spec.id == "filter-resume" { avail = filterPaused }
            else { avail = true }
            return HomelabAction(
                id: spec.id,
                label: spec.label,
                description: nil,
                kind: "command",
                confirm: false,
                quick: spec.quick,
                group: spec.group,
                destructive: nil,
                available: avail
            )
        }
    }

    private func catalogJSON() -> [[String: Any]] {
        Self.actionSpecs.map { spec in
            let avail: Bool
            if spec.id == "filter-pause-5" { avail = !filterPaused }
            else if spec.id == "filter-resume" { avail = filterPaused }
            else { avail = true }
            return [
                "id": spec.id,
                "label": spec.label,
                "kind": "command",
                "confirm": false,
                "quick": spec.quick,
                "group": spec.group ?? "Other",
                "available": avail,
            ]
        }
    }

    func play(_ s: Situation, on stage: Stage) async {
        self.stage = stage
        stage.begin(seed: 101)
        net.install(baseURL: "https://actions-\(stage.nextUUID().uuidString).example.com")
        net.onRequest = { [weak self] f in self?.captureRequest(f) }
        wallAnchor = Date()
        store = ActionsStore(recoverPolls: 2, recoverInterval: .zero, followInterval: .zero)
        actionsSnapshot = [:]
        jobsSnapshot = [:]
        actionsShownFlightID = 0
        jobsShownFlightID = 0
        expectedActionsAvail = [:]
        expectedJobIDs = []
        actionsMisses = 0

        // Old finished job well before launch
        serverJobs = [
            ServerJob(
                id: "j-old",
                action: "index-refresh",
                state: "succeeded",
                startedAt: nextStamp(offset: -3600),
                endedAt: nextStamp(offset: -3500),
                tail: ["done"]
            )
        ]
        if s.setup[0] == 1 {
            serverJobs.insert(
                ServerJob(
                    id: "j-ext-init",
                    action: "backup-now",
                    state: "running",
                    startedAt: nextStamp(offset: -10),
                    endedAt: nil,
                    tail: ["started elsewhere"]
                ),
                at: 0
            )
        }

        // Perform initial load cleanly so actions are populated
        net.autoRespond = { [weak self] f in
            guard let self else { return .failure(CancellationError()) }
            return self.autoReply(f)
        }
        await store.load()
        net.autoRespond = nil
        initialLoadDone = true
        checkCatalogRules()

        stage.say("Actions loaded\(s.setup[0] == 1 ? " with running job j-ext-init" : "")")
        for (i, step) in s.steps.enumerated() {
            stage.step = i
            stage.pass(5)
            await perform(step)
        }
        stage.step = s.steps.count
    }

    func finish() async {
        // Finish any still-running server jobs cleanly so follow loops terminate
        for i in serverJobs.indices where serverJobs[i].state == "running" {
            serverJobs[i].state = "succeeded"
            serverJobs[i].endedAt = nextStamp(offset: 10)
            serverJobs[i].tail.append("finished")
            serverJobs[i].unreadable = false
        }
        for i in serverJobs.indices { serverJobs[i].unreadable = false }
        net.autoRespond = { [weak self] f in
            guard let self else { return .failure(CancellationError()) }
            return self.autoReply(f)
        }
        for f in net.takeAll() {
            f.resume(with: autoReply(f))
        }
        for _ in 0..<25 {
            await net.pump(rounds: 4)
            for f in net.takeAll() { f.resume(with: autoReply(f)) }
            let anyRunning = Self.actionSpecs.contains { store.isRunning($0.id) }
            if !anyRunning && net.flights.isEmpty { break }
        }
        for t in loadTasks { await t.value }
        loadTasks.removeAll()
        await store.load()
        await net.pump(rounds: 4)
        for f in net.takeAll() { f.resume(with: autoReply(f)) }
        await net.pump(rounds: 4)
        net.autoRespond = nil
    }

    func checkEnd() {
        for spec in Self.actionSpecs {
            stage.check("actions.finishedNotRunning", !store.isRunning(spec.id),
                        "Once all jobs finish and answers arrive, no action remains running",
                        expected: "\(spec.id) not running", got: "still running")
        }
        stage.check("actions.settledStale", store.stale == nil,
                    "Once a good actions refresh arrives at the end, the stale warning clears",
                    expected: "nil stale", got: store.stale ?? "nil")
        stage.check("actions.matchesServer", store.actions == catalog(),
                    "Actions list matches the server once settled",
                    expected: "\(catalog().map { "\($0.id):\($0.isAvailable)" })",
                    got: "\(store.actions.map { "\($0.id):\($0.isAvailable)" })")
        for id in knownFinishedIDs {
            if let job = serverJobs.first(where: { $0.id == id }), !job.missing,
               let res = store.results[job.action], res.id == id {
                let expectedState = (JobState(rawValue: job.state) ?? .unknown).rawValue
                stage.check("actions.finalStateMatches", res.state.rawValue == expectedState,
                            "A finished run keeps its final state on its action",
                            expected: expectedState, got: res.state.rawValue)
            }
        }
        checkCatalogRules()
    }

    private func captureRequest(_ f: Flight) {
        if f.method == "GET", f.path == "/api/v1/actions" {
            actionsSnapshot[f.id] = (catalogJSON(), filterPaused)
        } else if f.method == "GET", f.path == "/api/v1/jobs" {
            jobsSnapshot[f.id] = serverJobs.filter { !$0.missing }.map { $0.dict() }
        }
    }

    private func autoReply(_ f: Flight) -> NetResult {
        if f.method == "GET", f.path == "/api/v1/actions" {
            let snap = actionsSnapshot[f.id]
            let list = snap?.actions ?? catalogJSON()
            let paused = snap?.filterPaused ?? filterPaused
            actionsMisses = 0
            if f.id > actionsShownFlightID {
                actionsShownFlightID = f.id
                expectedActionsAvail = [
                    "filter-pause-5": !paused,
                    "filter-resume": paused,
                ]
            }
            return Net.json(["actions": list])
        }
        if f.method == "GET", f.path == "/api/v1/jobs" {
            let jobs = jobsSnapshot[f.id] ?? serverJobs.filter { !$0.missing }.map { $0.dict() }
            if f.id > jobsShownFlightID {
                jobsShownFlightID = f.id
                expectedJobIDs = jobs.compactMap { $0["id"] as? String }
            }
            return Net.json(["jobs": jobs])
        }
        if f.method == "GET", f.path.hasPrefix("/api/v1/jobs/") {
            let id = String(f.path.dropFirst("/api/v1/jobs/".count))
            guard let job = serverJobs.first(where: { $0.id == id }), !job.missing else {
                return Net.text(404, "unknown job")
            }
            if job.unreadable { return .success((Data("{}".utf8), 200)) }
            return Net.json(job.dict())
        }
        if f.method == "POST", f.path.hasPrefix("/api/v1/actions/") {
            let actionID = String(f.path.dropFirst("/api/v1/actions/".count))
            let job = createServerJob(action: actionID, state: "succeeded", offset: 0, endedOffset: 10)
            return Net.json(job.dict())
        }
        return Net.text(404, "not here")
    }

    @discardableResult
    private func createServerJob(action: String, state: String = "running", offset: TimeInterval = 0, endedOffset: TimeInterval? = nil) -> ServerJob {
        jobCounter += 1
        let job = ServerJob(
            id: "j-\(jobCounter)",
            action: action,
            state: state,
            startedAt: nextStamp(offset: offset),
            endedAt: endedOffset.map { nextStamp(offset: $0) },
            tail: ["starting \(action)"],
            error: state == "failed" ? "failed on server" : nil
        )
        serverJobs.insert(job, at: 0)
        if state == "succeeded", action.hasPrefix("filter-") {
            filterPaused = action != "filter-resume"
        }
        return job
    }

    private func perform(_ s: Step) async {
        switch Do(rawValue: s.op) {
        case .load:
            let asked = Set(net.flights.map(\.id))
            pendingExternalLoads += 1
            let t = Task { @MainActor in
                await store.load()
                self.pendingExternalLoads -= 1
                self.completedLoads += 1
            }
            loadTasks.append(t)
            // this one, not one from before: otherwise two can leave in the wrong order
            await net.waitUntil { self.net.flights.contains { $0.path == "/api/v1/actions" && !asked.contains($0.id) } }
            stage.say("requests action and job list")

        case .runAction:
            let spec = Self.actionSpecs[s.a % 6] // exclude ai-use-gemini from regular runs
            guard let action = store.actions.first(where: { $0.id == spec.id }), action.isAvailable else { return }
            let wasRunning = store.isRunning(action.id)
            let prevNotice = store.announced
            let runningCountBefore = Self.actionSpecs.filter { store.isRunning($0.id) }.count
            store.run(action, showOutput: s.b == 1)
            if !wasRunning {
                await net.waitUntil { self.net.flights.contains { $0.method == "POST" && $0.path == "/api/v1/actions/\(action.id)" } }
                stage.check("actions.startsRunning", store.isRunning(action.id),
                            "Starting an available action marks it running right away",
                            expected: "running", got: "not running")
                if runningCountBefore >= 1 {
                    let nowRunning = Self.actionSpecs.filter { store.isRunning($0.id) }.count
                    stage.check("actions.twoAtOnce", nowRunning >= 2 && store.barVisible,
                                "Two different actions can run at the same time",
                                expected: ">= 2 running", got: "\(nowRunning)")
                }
                if let prev = prevNotice, prev.state != .succeeded, s.b == 0 {
                    // Newer news of the same action may take its place.
                    stage.check("actions.failureNotPushedAside", store.announced?.action == prev.action,
                                "A failure or unknown notice stays until opened or dismissed",
                                expected: prev.action, got: store.announced?.action ?? "nil")
                }
            } else {
                await net.pump()
            }
            stage.say("taps \(action.id)\(s.b == 1 ? " (with output sheet)" : "")")

        case .doubleTap:
            let spec = Self.actionSpecs[s.a % 6]
            guard let action = store.actions.first(where: { $0.id == spec.id }), store.isRunning(action.id) else { return }
            let postsBefore = net.flights.filter { $0.method == "POST" && $0.path == "/api/v1/actions/\(action.id)" }.count
            store.run(action, showOutput: false)
            await net.pump()
            let postsAfter = net.flights.filter { $0.method == "POST" && $0.path == "/api/v1/actions/\(action.id)" }.count
            stage.check("actions.noDoubleStart", postsAfter == postsBefore,
                        "Tapping an already running action never starts a second run",
                        expected: "\(postsBefore) POSTs", got: "\(postsAfter) POSTs")
            stage.say("taps \(action.id) again while running (ignored)")

        case .deliver:
            await deliverNext(mode: s.a, pickLast: s.b == 1)

        case .togglePin:
            let id = Self.actionSpecs[s.a % 6].id
            var ids = pinnedTruth ?? store.actions.filter { $0.quick ?? false }.map(\.id)
            if let idx = ids.firstIndex(of: id) { ids.remove(at: idx) } else { ids.append(id) }
            pinnedTruth = ids
            store.togglePin(id)
            checkCatalogRules()
            stage.say("toggles Home pin for \(id)")

        case .startElsewhere:
            let spec = Self.actionSpecs[s.a % 6]
            let job = createServerJob(action: spec.id, state: "running", offset: 1)
            stage.say("another client starts \(spec.id) (\(job.id))")

        case .finishElsewhere:
            guard let idx = serverJobs.firstIndex(where: { $0.state == "running" }) else { return }
            let ok = s.a == 0
            serverJobs[idx].state = ok ? "succeeded" : "failed"
            serverJobs[idx].endedAt = nextStamp(offset: 10)
            serverJobs[idx].tail.append(ok ? "all done" : "command failed")
            if !ok { serverJobs[idx].error = "exit 1" }
            if ok, serverJobs[idx].action.hasPrefix("filter-") {
                filterPaused = serverJobs[idx].action != "filter-resume"
            }
            stage.say("\(serverJobs[idx].id) finishes on server (\(serverJobs[idx].state))")

        case .dismissNotice:
            guard store.announced != nil else { return }
            store.dismissAnnouncement()
            stage.say("dismisses announcement bar")

        case .openSheet:
            let id = Self.actionSpecs[s.a % 6].id
            store.show(id)
            stage.say("opens output sheet for \(id)")

        case .none:
            break
        }
        checkNoticeInvariants()
    }

    private func deliverNext(mode: Int, pickLast: Bool) async {
        guard let flight = pickLast ? net.takeLast() : net.takeFirst() else { return }
        let prevNotice = store.announced

        if flight.method == "GET", flight.path == "/api/v1/actions" {
            let loadsBefore = completedLoads
            if mode == 5 {
                // one asked for before the list that is shown says nothing any more
                if flight.id > actionsShownFlightID { actionsMisses += 1 }
                flight.resume(with: .failure(APIError.transport("The request timed out.", .timedOut)))
                if pendingExternalLoads > 0 {
                    await net.waitUntil { self.completedLoads > loadsBefore }
                } else {
                    await net.pump()
                }
                if initialLoadDone {
                    if actionsMisses == 0 {
                        stage.check("actions.oldMissIgnored", store.stale == nil,
                                    "A refresh asked for before the shown list says nothing when it fails",
                                    expected: "nil stale", got: store.stale ?? "nil")
                    } else if actionsMisses == 1 {
                        stage.check("actions.oneMissNotStale", store.stale == nil,
                                    "One missed actions refresh does not mark the list stale",
                                    expected: "nil stale", got: store.stale ?? "nil")
                    } else if actionsMisses >= 2 {
                        stage.check("actions.twoMissesStale", store.stale != nil,
                                    "Two consecutive missed actions refreshes show a stale warning",
                                    expected: "non-nil stale", got: "nil")
                    }
                }
                stage.say("actions refresh times out")
            } else {
                let beforeJobs = Set(net.flights.filter { $0.path == "/api/v1/jobs" }.map(\.id))
                let wasPauseAvail = store.actions.first { $0.id == "filter-pause-5" }?.isAvailable ?? true
                let wasResumeAvail = store.actions.first { $0.id == "filter-resume" }?.isAvailable ?? false
                let snap = actionsSnapshot[flight.id]
                let stale = flight.id < actionsShownFlightID
                let snapPaused = snap?.filterPaused ?? filterPaused
                actionsMisses = 0
                flight.resume(with: Net.json(["actions": snap?.actions ?? catalogJSON()]))
                if stale {
                    if pendingExternalLoads > 0 {
                        await net.waitUntil { self.completedLoads > loadsBefore }
                    } else {
                        await net.pump()
                    }
                } else {
                    await net.waitUntil { self.net.flights.contains { !beforeJobs.contains($0.id) && $0.path == "/api/v1/jobs" } || self.completedLoads > loadsBefore }
                }
                stage.check("actions.recoveryClearsStale", store.stale == nil,
                            "A successful actions refresh clears any stale warning",
                            expected: "nil stale", got: store.stale ?? "nil")
                if stale {
                    let gotPause = store.actions.first { $0.id == "filter-pause-5" }?.isAvailable
                    let gotResume = store.actions.first { $0.id == "filter-resume" }?.isAvailable
                    stage.check("actions.staleLoadIgnored",
                                gotPause == expectedActionsAvail["filter-pause-5"] && gotResume == expectedActionsAvail["filter-resume"],
                                "An older actions answer never replaces a newer one",
                                expected: "pause=\(String(describing: expectedActionsAvail["filter-pause-5"])) resume=\(String(describing: expectedActionsAvail["filter-resume"]))",
                                got: "pause=\(String(describing: gotPause)) resume=\(String(describing: gotResume))")
                } else {
                    actionsShownFlightID = flight.id
                    expectedActionsAvail = [
                        "filter-pause-5": !snapPaused,
                        "filter-resume": snapPaused,
                    ]
                    if !wasPauseAvail, !snapPaused {
                        stage.check("actions.reappearedClearsResult", store.results["filter-pause-5"] == nil,
                                    "When an action becomes available again, its old result is cleared",
                                    expected: "nil", got: "\(String(describing: store.results["filter-pause-5"]))")
                    }
                    if !wasResumeAvail, snapPaused {
                        stage.check("actions.reappearedClearsResult", store.results["filter-resume"] == nil,
                                    "When an action becomes available again, its old result is cleared",
                                    expected: "nil", got: "\(String(describing: store.results["filter-resume"]))")
                    }
                }
                checkCatalogRules()
                stage.say("delivers actions list\(stale ? " (stale)" : "")")
            }
            return
        }

        if flight.method == "GET", flight.path == "/api/v1/jobs" {
            let loadsBefore = completedLoads
            if mode == 5 {
                flight.resume(with: .failure(APIError.transport("The request timed out.", .timedOut)))
                if pendingExternalLoads > 0 {
                    await net.waitUntil { self.completedLoads > loadsBefore }
                } else {
                    await net.pump()
                }
                stage.say("recent jobs refresh times out")
            } else {
                // Capture runs already known finished before this refresh
                let runningBefore = Set(Self.actionSpecs.map(\.id).filter { store.isRunning($0) })
                let finishedBefore = store.results
                let snapJobs = jobsSnapshot[flight.id] ?? serverJobs.filter { !$0.missing }.map { $0.dict() }
                let stale = flight.id < jobsShownFlightID
                flight.resume(with: Net.json(["jobs": snapJobs]))
                if pendingExternalLoads > 0 {
                    await net.waitUntil { self.completedLoads > loadsBefore }
                } else {
                    await net.pump()
                }
                if stale {
                    stage.check("actions.staleRecentIgnored", store.recent.map(\.id) == expectedJobIDs,
                                "An older recent jobs list never replaces a newer one",
                                expected: "\(expectedJobIDs)", got: "\(store.recent.map(\.id))")
                } else {
                    jobsShownFlightID = flight.id
                    expectedJobIDs = snapJobs.compactMap { $0["id"] as? String }
                }
                for actionID in runningBefore {
                    if let done = finishedBefore[actionID], !done.isRunning {
                        // A stale running list from an earlier load must never put a finished run back as active
                        if !serverJobs.contains(where: { $0.action == actionID && $0.state == "running" && $0.id != done.id }) {
                            stage.check("actions.staleLoadNoResurrect", (store.running[actionID] ?? nil)?.id != done.id,
                                        "An older job list never brings a finished run back as running",
                                        expected: "not running \(done.id)", got: "resurrected")
                        }
                    }
                }
                for job in serverJobs where !job.missing && job.state != "running" {
                    if store.results[job.action]?.id == job.id { knownFinishedIDs.insert(job.id) }
                }
                stage.say("delivers recent jobs\(stale ? " (stale)" : "")")
            }
            return
        }

        if flight.method == "POST", flight.path.hasPrefix("/api/v1/actions/") {
            let actionID = String(flight.path.dropFirst("/api/v1/actions/".count))
            switch mode % 7 {
            case 0, 1:
                let job = createServerJob(action: actionID, state: "running")
                flight.resume(with: Net.json(job.dict()))
                await net.waitUntil { (self.store.running[actionID] ?? nil)?.id == job.id }
                stage.say("\(actionID) starts as \(job.id)")
            case 2:
                let job = createServerJob(action: actionID, state: "succeeded", offset: 0, endedOffset: 10)
                knownFinishedIDs.insert(job.id)
                flight.resume(with: Net.json(job.dict()))
                await net.waitUntil { !self.store.isRunning(actionID) && self.store.results[actionID]?.id == job.id }
                stage.check("actions.finishedNotRunning", !store.isRunning(actionID) && store.results[actionID]?.id == job.id,
                            "A run that finishes at once is no longer running",
                            expected: "not running, result \(job.id)", got: "running=\(store.isRunning(actionID))")
                stage.say("\(actionID) finishes at once (\(job.id))")
            case 3:
                flight.resume(with: Net.text(502, "Host agent unreachable: connection refused"))
                await net.waitUntil { !self.store.isRunning(actionID) && self.store.errors[actionID] != nil }
                stage.check("actions.refusedNotRunning", !store.isRunning(actionID) && store.errors[actionID] != nil,
                            "A refused action stops running and says why",
                            expected: "not running with error", got: "running=\(store.isRunning(actionID))")
                stage.say("\(actionID) refused (502)")
            case 4:
                flight.resume(with: .failure(APIError.transport("Could not connect to the server.", .cannotConnectToHost)))
                await net.waitUntil { !self.store.isRunning(actionID) && self.store.errors[actionID] != nil }
                stage.check("actions.refusedNotRunning", !store.isRunning(actionID) && !store.uncertain.contains(actionID),
                            "An offline refusal does not wait or look uncertain",
                            expected: "not running, not uncertain", got: "running=\(store.isRunning(actionID))")
                stage.say("\(actionID) offline refusal")
            case 5:
                // Lost answer where server DID NOT start it (with a pre-existing stale job on server)
                let stale = createServerJob(action: actionID, state: "running", offset: -120)
                lostStartMeta[stale.id] = (actionID, false, true)
                flight.resume(with: .failure(APIError.transport("The request timed out.", .timedOut)))
                await net.waitUntil { self.net.flights.contains { $0.path == "/api/v1/jobs" } || !self.store.isRunning(actionID) }
                stage.say("\(actionID) start timed out (only old job \(stale.id) exists)")
            default:
                // Lost answer where server DID start it
                let job = createServerJob(action: actionID, state: "running", offset: 0)
                lostStartMeta[job.id] = (actionID, true, false)
                flight.resume(with: .success((Data("{}".utf8), 200)))
                await net.waitUntil { self.net.flights.contains { $0.path == "/api/v1/jobs" } || !self.store.isRunning(actionID) }
                stage.say("\(actionID) start unreadable, server actually started \(job.id)")
            }
            if let prev = prevNotice, prev.state != .succeeded, prev.action != actionID, store.shown?.id != prev.action {
                if store.shown?.id != actionID || store.announced != nil {
                    if store.announced?.state == .succeeded {
                        stage.check("actions.failureNotPushedAside", false,
                                    "A succeeded run never pushes aside an unacknowledged failure notice",
                                    expected: prev.action, got: store.announced?.action ?? "nil")
                    }
                }
            }
            return
        }

        if flight.method == "GET", flight.path.hasPrefix("/api/v1/jobs/") {
            let id = String(flight.path.dropFirst("/api/v1/jobs/".count))
            guard let idx = serverJobs.firstIndex(where: { $0.id == id }) else {
                flight.resume(with: Net.text(404, "unknown job"))
                await net.pump()
                return
            }
            switch mode % 6 {
            case 0:
                serverJobs[idx].tail.append("step \(serverJobs[idx].tail.count) done")
                flight.resume(with: Net.json(serverJobs[idx].dict()))
                await net.waitUntil { (self.store.running[serverJobs[idx].action] ?? nil)?.tail?.count == serverJobs[idx].tail.count }
                stage.say("\(id) reports progress")
            case 1, 2:
                let ok = mode % 6 == 1
                if serverJobs[idx].state == "running" {
                    serverJobs[idx].state = ok ? "succeeded" : "failed"
                    serverJobs[idx].endedAt = nextStamp(offset: 10)
                    serverJobs[idx].tail.append(ok ? "all done" : "offsite failed")
                    if !ok { serverJobs[idx].error = "exit 1" }
                    if ok, serverJobs[idx].action.hasPrefix("filter-") {
                        filterPaused = serverJobs[idx].action != "filter-resume"
                    }
                }
                knownFinishedIDs.insert(id)
                let act = serverJobs[idx].action
                let expectedState = (JobState(rawValue: serverJobs[idx].state) ?? .unknown).rawValue
                flight.resume(with: Net.json(serverJobs[idx].dict()))
                await net.waitUntil { !self.store.isRunning(act) }
                if !lostStartMeta.keys.contains(id) || lostStartMeta[id]?.hadOlderJob == false {
                    stage.check("actions.finishedNotRunning", !store.isRunning(act) && store.results[act]?.id == id,
                                "A followed run that finished is no longer running",
                                expected: "not running, \(id)", got: "running=\(store.isRunning(act))")
                    if store.results[act]?.id == id {
                        stage.check("actions.finalStateMatches", store.results[act]?.state.rawValue == expectedState,
                                    "A finished run keeps its final state on its action",
                                    expected: expectedState, got: store.results[act]?.state.rawValue ?? "nil")
                    }
                }
                stage.say("\(id) finishes (\(serverJobs[idx].state))")
            case 3:
                flight.resume(with: .failure(APIError.transport("The connection was lost.", .networkConnectionLost)))
                await net.pump()
                stage.say("connection dropped while following \(id)")
            case 4:
                unreadableIDs.insert(id)
                let act = serverJobs[idx].action
                flight.resume(with: .success((Data("{}".utf8), 200)))
                await net.waitUntil { self.store.errors[act] != nil }
                stage.say("\(id) payload unreadable")
            default:
                // Unknown state that has ended
                if serverJobs[idx].state == "running" {
                    serverJobs[idx].state = "weird-done"
                    serverJobs[idx].endedAt = nextStamp(offset: 10)
                }
                let act = serverJobs[idx].action
                flight.resume(with: Net.json(serverJobs[idx].dict()))
                await net.waitUntil { !self.store.isRunning(act) }
                stage.check("actions.endedUnknownStops", !store.isRunning(act),
                            "A run in an unknown state with an end time stops running",
                            expected: "not running", got: "still running")
                stage.say("\(id) ends with unknown state")
            }
            return
        }

        flight.resume(with: Net.text(404, "not here"))
        await net.pump()
    }

    private func checkCatalogRules() {
        stage.check("actions.noAIInListed", !store.listed.contains { $0.id.hasPrefix("ai-") },
                    "AI actions stay on the AI tab, not in Actions",
                    expected: "no ai-* in listed", got: "\(store.listed.map(\.id))")
        stage.check("actions.onlyAvailableListed", store.listed.allSatisfy(\.isAvailable),
                    "Unavailable actions are not shown in the Actions list",
                    expected: "all available", got: "\(store.listed.filter { !$0.isAvailable }.map(\.id))")
        stage.check("actions.onlyAvailablePinned", store.pinned.allSatisfy(\.isAvailable),
                    "Unavailable actions are not shown in Quick actions on Home",
                    expected: "all available", got: "\(store.pinned.filter { !$0.isAvailable }.map(\.id))")
        if let pinnedTruth {
            let expectedPinned = pinnedTruth.filter { id in store.actions.first(where: { $0.id == id })?.isAvailable == true }
            stage.check("actions.pinsMatch", store.pinned.map(\.id) == expectedPinned,
                        "Home pins reflect what the person pinned in order",
                        expected: "\(expectedPinned)", got: "\(store.pinned.map(\.id))")
        }
    }

    private func checkNoticeInvariants() {
        if let a = store.announced, a.state != .running {
            let key = "\(a.action)|\(a.state.rawValue)|\(a.uncertain)"
            if let prev = announcedNotices[a.id] {
                _ = prev
            } else {
                announcedNotices[a.id] = key
            }
        }
    }
}
