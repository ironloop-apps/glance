import Foundation
@testable import Glance

/// Services and Home: restarts, stale lists, findings that come and go, SSE parser, routes, and
/// changing the server address while answers are on the way.
@MainActor
final class ServicesAndHomeArea: Area {
    static let title = "Services and Home"

    // 0: degraded service starts present, 1: starts healthy
    static let setup = [2]

    enum Do: Int, CaseIterable {
        case loadServices, loadHistory, restartService, changeServer, deliver, mutateStatus, checkFindings, checkStreamAndRoutes
    }

    static let ops: [Op] = Do.allCases.map { d in
        switch d {
        case .loadServices: Op(name: "loadServices", weight: 14, kind: "loadServices")
        case .loadHistory: Op(name: "loadHistory", weight: 8, kind: "loadHistory")
        case .restartService: Op(name: "restartService", weight: 14, a: 3, kind: "restart")
        case .changeServer: Op(name: "changeServer", weight: 14, kind: "changeServer")
        case .deliver: Op(name: "deliver", weight: 28, a: 4, b: 2, kind: "deliver")
        case .mutateStatus: Op(name: "mutateStatus", weight: 12, a: 6, b: 2, kind: "mutate")
        case .checkFindings: Op(name: "checkFindings", weight: 12, a: 4, kind: "findings")
        case .checkStreamAndRoutes: Op(name: "checkStreamAndRoutes", weight: 6, a: 4, kind: "stream")
        }
    }

    private struct ServerState {
        var host: String
        var degradedService = true
        var historySeq = 0
        var monitorDown = true
        var monitorPending = false
        var monitorMaintenance = false
        var backupFailed = false
        var backupPartialB2 = true
        var backupPartialSpareOnly = false
        var diskPercent = 0.62
        var hostDown = false
        var hostsError = false
        var oldSnapshot = false
        var aiUnavailable = false
        var aiQuotaUsed = 10.0
        var checkupUnseen: [AppFinding] = []
    }

    private var net = Net()
    private var stage: Stage!
    private var serverCounter = 1
    private var currentHost = "srv1.example.com"
    private var servers: [String: ServerState] = [:]

    private var services: ServicesStore!
    private var history: HistoryStore!
    private var actions: ActionsStore!
    private var sessionTasks: [Task<Void, Never>] = []
    private var oldStores: [(host: String, services: ServicesStore, history: HistoryStore, actions: ActionsStore)] = []
    private var serverMisses = 0
    private var tagCounter = 0
    private var explicitLoadTasks: [String: Task<Void, Never>] = [:]
    private var servicesSnapshots: [Int: (dict: [String: Any], degraded: Bool)] = [:]
    private var historySnapshots: [Int: (dict: [String: Any], seq: Int, degraded: Bool)] = [:]
    private var servicesShownFlightID = 0
    private var expectedServicesDegraded: Bool?
    private var historyShownFlightID = 0
    private var expectedHistoryVersion: (seq: Int, degraded: Bool)?

    init() {}

    func cleanup() {
        for t in sessionTasks { t.cancel() }
        sessionTasks.removeAll()
        net.uninstall()
    }

    private func servicesDict(for host: String) -> [String: Any] {
        let st = servers[host] ?? ServerState(host: host)
        return [
            "services": [
                [
                    "name": "scraper",
                    "state": "running",
                    "health": st.degradedService ? "unhealthy" : "healthy",
                    "status": st.degradedService ? "Up 3h (unhealthy)" : "Up 4s (healthy)",
                ],
                [
                    "name": "library",
                    "state": "running",
                    "health": "healthy",
                    "status": "Up 6h (healthy)",
                ],
                [
                    "name": "tag-\(host)",
                    "state": "running",
                    "health": "healthy",
                    "status": "Up 6h (healthy)",
                ],
            ]
        ]
    }

    private func historyDict(for host: String) -> [String: Any] {
        let st = servers[host] ?? ServerState(host: host)
        return [
            "events": [
                [
                    "at": Net.stamp(stage.serverNow.addingTimeInterval(-600)),
                    "kind": "service",
                    "name": "event-\(host)",
                    "from": "seq-\(st.historySeq)",
                    "to": st.degradedService ? "broken" : "fine",
                ]
            ]
        ]
    }

    func play(_ s: Situation, on stage: Stage) async {
        self.stage = stage
        stage.begin(seed: 613)
        serverCounter = 1
        currentHost = "srv1.example.com"
        net.install(baseURL: "https://\(currentHost)", apiKey: "k1")
        net.onRequest = { [weak self] f in self?.captureRequest(f) }
        var initState = ServerState(host: currentHost)
        initState.degradedService = s.setup[0] == 0
        initState.monitorDown = s.setup[0] == 0
        servers = [currentHost: initState]
        oldStores = []
        serverMisses = 0
        explicitLoadTasks = [:]
        servicesSnapshots = [:]
        historySnapshots = [:]
        servicesShownFlightID = 0
        expectedServicesDegraded = nil
        historyShownFlightID = 0
        expectedHistoryVersion = nil

        services = ServicesStore(server: AppSettings.shared.connection)
        history = HistoryStore(server: AppSettings.shared.connection)
        actions = ActionsStore(server: AppSettings.shared.connection, recoverPolls: 1, recoverInterval: .zero, followInterval: .zero)

        // Initial load succeeds cleanly so ServicesStore starts `.loaded`
        net.autoRespond = { [weak self] f in
            guard let self else { return .failure(CancellationError()) }
            return self.autoReply(f)
        }
        await services.load()
        await history.load()
        await actions.load()
        net.autoRespond = nil

        stage.say("Connected to \(currentHost)")
        for (i, step) in s.steps.enumerated() {
            stage.step = i
            stage.pass(10)
            await perform(step)
        }
        stage.step = s.steps.count
    }

    func finish() async {
        net.autoRespond = { [weak self] f in
            guard let self else { return .failure(CancellationError()) }
            return self.autoReply(f)
        }
        for f in net.takeAll() {
            f.resume(with: autoReply(f))
        }
        for _ in 0..<20 {
            await net.pump(rounds: 3)
            if services.restarting.isEmpty && net.flights.isEmpty { break }
        }
        for t in sessionTasks { await t.value }
        sessionTasks.removeAll()
        await services.load()
        await history.load()
        await actions.load()
        net.autoRespond = nil
    }

    func checkEnd() {
        checkNoOldServerDataShown()
        stage.check("services.settled", services.restarting.isEmpty,
                    "Once all restart answers arrive, no service stays restarting",
                    expected: "empty restarting", got: "\(services.restarting)")
        stage.check("services.settledStale", services.stale == nil,
                    "Once a good services refresh arrives at the end, the stale warning clears",
                    expected: "nil stale", got: services.stale ?? "nil")
        if let st = servers[currentHost], case .loaded(let list) = services.state {
            let gotDegraded = list.first { $0.name == "scraper" }?.health == "unhealthy"
            stage.check("services.matchesServer", gotDegraded == st.degradedService,
                        "Services list matches the server once settled",
                        expected: "degraded=\(st.degradedService)", got: "degraded=\(gotDegraded)")
            let ev = history.events.first
            let expectedTo = st.degradedService ? "broken" : "fine"
            stage.check("history.matchesServer",
                        ev?.name == "event-\(currentHost)" && ev?.from == "seq-\(st.historySeq)" && ev?.to == expectedTo,
                        "History matches the server once settled",
                        expected: "seq-\(st.historySeq)/\(expectedTo)",
                        got: "\(ev?.from ?? "nil")/\(ev?.to ?? "nil")")
        }
    }

    private func captureRequest(_ f: Flight) {
        guard f.method == "GET" else { return }
        if f.path == "/api/v1/services" {
            let degraded = servers[f.host]?.degradedService ?? true
            servicesSnapshots[f.id] = (servicesDict(for: f.host), degraded)
        } else if f.path == "/api/v1/house/history" {
            let st = servers[f.host] ?? ServerState(host: f.host)
            historySnapshots[f.id] = (historyDict(for: f.host), st.historySeq, st.degradedService)
        }
    }

    private func autoReply(_ f: Flight) -> NetResult {
        if f.path == "/api/v1/services" {
            let snap = servicesSnapshots[f.id]
            if f.host == currentHost {
                serverMisses = 0
                if f.id > servicesShownFlightID {
                    servicesShownFlightID = f.id
                    expectedServicesDegraded = snap?.degraded ?? (servers[f.host]?.degradedService ?? true)
                }
            }
            return Net.json(snap?.dict ?? servicesDict(for: f.host))
        }
        if f.path == "/api/v1/house/history" {
            let snap = historySnapshots[f.id]
            if f.host == currentHost, f.id > historyShownFlightID {
                historyShownFlightID = f.id
                let st = servers[f.host] ?? ServerState(host: f.host)
                expectedHistoryVersion = (snap?.seq ?? st.historySeq, snap?.degraded ?? st.degradedService)
            }
            return Net.json(snap?.dict ?? historyDict(for: f.host))
        }
        if f.path == "/api/v1/actions" { return Net.json(["actions": [["id": "act-\(f.host)", "label": "Run", "kind": "command"]]]) }
        if f.path == "/api/v1/jobs" { return Net.json(["jobs": []]) }
        if f.method == "POST", f.path.hasSuffix("/restart") {
            let parts = f.path.split(separator: "/").map(String.init)
            let name = parts.count > 3 ? parts[3] : "scraper"
            if name == "library" { return Net.text(502, "docker: no answer within 10s") }
            servers[f.host]?.degradedService = false
            servers[f.host]?.historySeq += 1
            return .success((Data(), 204))
        }
        return Net.text(404, "not here")
    }

    private func perform(_ s: Step) async {
        switch Do(rawValue: s.op) {
        case .loadServices:
            let svcStore = services!
            tagCounter += 1
            let tag = "svc-\(tagCounter)"
            let t = Net.$requestTag.withValue(tag) {
                Task { @MainActor in
                    await svcStore.load()
                }
            }
            explicitLoadTasks[tag] = t
            sessionTasks.append(t)
            await net.waitUntil { self.net.flights.contains { $0.tag == tag } }
            stage.say("refreshes services on \(currentHost)")

        case .loadHistory:
            let histStore = history!
            tagCounter += 1
            let tag = "hist-\(tagCounter)"
            let t = Net.$requestTag.withValue(tag) {
                Task { @MainActor in
                    _ = await histStore.load()
                }
            }
            explicitLoadTasks[tag] = t
            sessionTasks.append(t)
            await net.waitUntil { self.net.flights.contains { $0.tag == tag } }
            stage.say("refreshes history on \(currentHost)")

        case .restartService:
            let names = ["scraper", "library", "dns"]
            let name = names[s.a % names.count]
            let svcStore = services!
            let busyBefore = svcStore.restarting.contains(name) || svcStore.recentlyRestarted(name)
            let flightsBefore = net.flights.count
            if busyBefore {
                let outcome = await svcStore.performRestart(name, reportAlert: true)
                stage.check("services.busyNoRequest", outcome == .busy && net.flights.count == flightsBefore,
                            "Restarting a service that is already restarting or recently restarted returns busy without sending",
                            expected: "busy, no request", got: "\(outcome)")
                stage.say("tries restarting \(name) while busy (ignored)")
            } else {
                let t = Task { @MainActor in _ = await svcStore.performRestart(name, reportAlert: true) }
                sessionTasks.append(t)
                await net.waitUntil { self.net.flights.contains { $0.method == "POST" && $0.path.hasSuffix("/restart") } }
                stage.say("restarts service \(name) on \(currentHost)")
            }

        case .changeServer:
            // Cancel current UI tasks (mirrors ConnectedRoot.id(starts) & .task cancellation)
            for t in sessionTasks { t.cancel() }
            sessionTasks.removeAll()
            oldStores.append((currentHost, services, history, actions))

            serverCounter += 1
            currentHost = "srv\(serverCounter).example.com"
            net.allowedHosts.insert(currentHost)
            servers[currentHost] = ServerState(host: currentHost)
            let conn = Connection(baseURL: "  \(currentHost)/ ", apiKey: " k\(serverCounter) ", sideloadURL: "", sideloadKey: "")
            AppSettings.shared.apply(conn)
            stage.check("home.connectionTrimmed",
                        conn.baseURL == "https://\(currentHost)" && conn.apiKey == "k\(serverCounter)",
                        "Spaces and trailing slashes around a pasted server address are cleaned up",
                        expected: "https://\(currentHost)", got: conn.baseURL)

            services = ServicesStore(server: AppSettings.shared.connection)
            history = HistoryStore(server: AppSettings.shared.connection)
            actions = ActionsStore(server: AppSettings.shared.connection, recoverPolls: 1, recoverInterval: .zero, followInterval: .zero)
            serverMisses = 0
            servicesShownFlightID = 0
            expectedServicesDegraded = nil
            historyShownFlightID = 0
            expectedHistoryVersion = nil

            // Immediately start initial load on the new server
            let newSvc = services!
            let newHist = history!
            tagCounter += 1
            let svcTag = "svc-\(tagCounter)"
            tagCounter += 1
            let histTag = "hist-\(tagCounter)"
            let t1 = Net.$requestTag.withValue(svcTag) {
                Task { @MainActor in
                    await newSvc.load()
                }
            }
            let t2 = Net.$requestTag.withValue(histTag) {
                Task { @MainActor in
                    _ = await newHist.load()
                }
            }
            explicitLoadTasks[svcTag] = t1
            explicitLoadTasks[histTag] = t2
            sessionTasks.append(contentsOf: [t1, t2])
            await net.waitUntil { self.net.flights.contains { $0.tag == svcTag } && self.net.flights.contains { $0.tag == histTag } }
            checkNoOldServerDataShown()
            stage.say("changes server address in Settings to \(currentHost)")

        case .deliver:
            await deliverNext(mode: s.a, pickLast: s.b == 1)

        case .mutateStatus:
            mutateStatus(choice: s.a, on: s.b == 0)

        case .checkFindings:
            checkFindingsRules(mode: s.a)

        case .checkStreamAndRoutes:
            checkStreamAndRoutes(choice: s.a)

        case .none:
            break
        }
    }

    private func deliverNext(mode: Int, pickLast: Bool) async {
        guard let flight = pickLast ? net.takeLast() : net.takeFirst() else { return }
        let isOldServer = flight.host != currentHost

        if flight.path == "/api/v1/services" {
            let snap = servicesSnapshots[flight.id]
            let explicitTask = flight.tag.flatMap { explicitLoadTasks.removeValue(forKey: $0) }
            if isOldServer {
                // Old server answer arrives late after server address was changed!
                flight.resume(with: Net.json(snap?.dict ?? servicesDict(for: flight.host)))
                await net.pump()
                checkNoOldServerDataShown()
                stage.say("late services answer from old \(flight.host) arrives (ignored by new server)")
                return
            }
            if mode == 3 {
                if case .loaded = services.state {
                    // one asked for before the list that is shown says nothing any more
                    if flight.id > servicesShownFlightID { serverMisses += 1 }
                    flight.resume(with: .failure(APIError.transport("The request timed out.", .timedOut)))
                    if let explicitTask { await explicitTask.value } else { await net.pump() }
                    if explicitTask != nil {
                        if serverMisses == 0 {
                            stage.check("home.oldMissIgnored", services.stale == nil,
                                        "A refresh asked for before the shown list says nothing when it fails",
                                        expected: "nil stale", got: services.stale ?? "nil")
                        } else if serverMisses == 1 {
                            stage.check("home.oneMissNotStale", services.stale == nil,
                                        "One missed services refresh does not mark the list stale",
                                        expected: "nil stale", got: services.stale ?? "nil")
                        } else if serverMisses >= 2 {
                            stage.check("home.twoMissesStale", services.stale != nil,
                                        "Two consecutive missed services refreshes show a stale warning",
                                        expected: "non-nil stale", got: "nil")
                        }
                    }
                    stage.say("services refresh fails (\(serverMisses) miss(es))")
                } else {
                    serverMisses = 0
                    let snapDegraded = snap?.degraded ?? (servers[flight.host]?.degradedService ?? true)
                    flight.resume(with: Net.json(snap?.dict ?? servicesDict(for: flight.host)))
                    if let explicitTask { await explicitTask.value } else { await net.pump() }
                    if flight.id > servicesShownFlightID {
                        servicesShownFlightID = flight.id
                        expectedServicesDegraded = snapDegraded
                    }
                    stage.say("delivers initial services for \(flight.host)")
                }
            } else {
                let stale = flight.id < servicesShownFlightID
                let snapDegraded = snap?.degraded ?? (servers[flight.host]?.degradedService ?? true)
                serverMisses = 0
                flight.resume(with: Net.json(snap?.dict ?? servicesDict(for: flight.host)))
                if let explicitTask { await explicitTask.value } else { await net.pump() }
                if explicitTask != nil {
                    stage.check("home.recoveryClearsStale", services.stale == nil,
                                "A successful refresh clears any stale warning",
                                expected: "nil stale", got: services.stale ?? "nil")
                }
                if stale {
                    if let expected = expectedServicesDegraded, case .loaded(let list) = services.state {
                        let gotDegraded = list.first { $0.name == "scraper" }?.health == "unhealthy"
                        stage.check("services.staleLoadIgnored", gotDegraded == expected,
                                    "An older services answer never replaces a newer one",
                                    expected: "degraded=\(expected)", got: "degraded=\(gotDegraded)")
                    }
                } else {
                    servicesShownFlightID = flight.id
                    expectedServicesDegraded = snapDegraded
                }
                stage.say("delivers services for \(flight.host)\(stale ? " (stale)" : "")")
            }
            return
        }

        if flight.path == "/api/v1/house/history" {
            let snap = historySnapshots[flight.id]
            let explicitTask = flight.tag.flatMap { explicitLoadTasks.removeValue(forKey: $0) }
            if isOldServer {
                flight.resume(with: Net.json(snap?.dict ?? historyDict(for: flight.host)))
                await net.pump()
                checkNoOldServerDataShown()
                stage.say("late history answer from old \(flight.host) arrives")
                return
            }
            let stale = flight.id < historyShownFlightID
            let st = servers[flight.host] ?? ServerState(host: flight.host)
            let snapSeq = snap?.seq ?? st.historySeq
            let snapDegraded = snap?.degraded ?? st.degradedService
            flight.resume(with: Net.json(snap?.dict ?? historyDict(for: flight.host)))
            if let explicitTask { await explicitTask.value } else { await net.pump() }
            if stale {
                if let expected = expectedHistoryVersion {
                    let ev = history.events.first
                    let expectedTo = expected.degraded ? "broken" : "fine"
                    stage.check("history.staleLoadIgnored",
                                ev?.from == "seq-\(expected.seq)" && ev?.to == expectedTo,
                                "An older history answer never replaces a newer one",
                                expected: "seq-\(expected.seq)/\(expectedTo)",
                                got: "\(ev?.from ?? "nil")/\(ev?.to ?? "nil")")
                }
            } else {
                historyShownFlightID = flight.id
                expectedHistoryVersion = (snapSeq, snapDegraded)
            }
            checkNoOldServerDataShown()
            stage.say("delivers history for \(flight.host)\(stale ? " (stale)" : "")")
            return
        }

        if flight.method == "POST", flight.path.hasSuffix("/restart") {
            let parts = flight.path.split(separator: "/").map(String.init)
            let name = parts.count > 3 ? parts[3] : "scraper"
            if isOldServer {
                flight.resume(with: .success((Data(), 204)))
                await net.pump()
                checkNoOldServerDataShown()
                stage.say("late restart reply from old \(flight.host) arrives")
                return
            }
            let existingIDs = Set(net.flights.map(\.id))
            if name == "library" || mode == 1 {
                flight.resume(with: Net.text(502, "docker: no answer within 10s"))
                await settleNewFollowUps(excluding: existingIDs, host: currentHost, until: { !self.services.restarting.contains(name) })
                stage.check("services.restartRefusedAlert", services.lastError != nil && services.errorTitle == "Restart failed",
                            "A refused service restart sets the Restart failed alert",
                            expected: "Restart failed error", got: "\(services.errorTitle): \(services.lastError ?? "nil")")
                stage.say("restart \(name) refused (502)")
            } else if mode == 2 {
                let now = stage.serverNow
                flight.resume(with: .failure(APIError.transport("The connection was lost.", .networkConnectionLost)))
                await settleNewFollowUps(excluding: existingIDs, host: currentHost, until: { !self.services.restarting.contains(name) })
                // Check 90s cooldown using simulated clock (ServicesStore sets restartedAt to Date())
                let realNow = Date()
                stage.check("services.lostRestartCooldown",
                            services.recentlyRestarted(name, now: realNow.addingTimeInterval(85))
                                && !services.recentlyRestarted(name, now: realNow.addingTimeInterval(95)),
                            "A restart with a lost answer blocks retrying for 90 seconds",
                            expected: "true at +85s, false at +95s",
                            got: "\(services.recentlyRestarted(name, now: realNow.addingTimeInterval(85))) / \(services.recentlyRestarted(name, now: realNow.addingTimeInterval(95)))")
                _ = now
                stage.say("restart \(name) answer lost (90s cooldown)")
            } else {
                servers[currentHost]?.degradedService = false
                servers[currentHost]?.historySeq += 1
                flight.resume(with: .success((Data(), 204)))
                await settleNewFollowUps(excluding: existingIDs, host: currentHost, until: { !self.services.restarting.contains(name) })
                stage.say("restart \(name) succeeded")
            }
            return
        }

        flight.resume(with: autoReply(flight))
        await net.pump()
    }

    private func checkNoOldServerDataShown() {
        for old in oldStores where old.host != currentHost {
            if case .loaded(let list) = services.state {
                stage.check("home.oldServerIgnoredAfterSwitch", !list.contains(where: { $0.name == "tag-\(old.host)" }),
                            "Nothing from the old server is shown after changing the server address",
                            expected: "no data from \(old.host)", got: "found tag-\(old.host)")
            }
            stage.check("home.oldHistoryIgnoredAfterSwitch", !history.events.contains(where: { $0.name == "event-\(old.host)" }),
                        "No history from the old server is shown after changing the server address",
                        expected: "no events from \(old.host)", got: "found event-\(old.host)")
            stage.check("home.oldStoreCancelledCleanly", old.services.stale == nil || old.services.server.baseURL == "https://\(old.host)",
                        "Old stores stay with the old server and never query the new one",
                        expected: old.host, got: old.services.server.baseURL)
        }
    }

    private func settleNewFollowUps(excluding existingIDs: Set<Int>, host: String, until done: () -> Bool) async {
        var turns = 0
        while !done(), turns < 300 {
            turns += 1
            for f in net.flights where !existingIDs.contains(f.id) && f.host == host && !f.isSettled {
                f.resume(with: autoReply(f))
            }
            net.prune()
            await Task.yield()
            try? await Task.sleep(for: .microseconds(100))
        }
    }

    private func mutateStatus(choice: Int, on: Bool) {
        var st = servers[currentHost] ?? ServerState(host: currentHost)
        st.historySeq += 1
        switch choice % 6 {
        case 0: st.degradedService = on
        case 1: st.monitorDown = on; st.monitorMaintenance = !on && choice > 5
        case 2: st.backupPartialB2 = on; st.backupPartialSpareOnly = !on
        case 3: st.diskPercent = on ? 0.98 : 0.60
        case 4: st.hostsError = on
        default: st.oldSnapshot = on
        }
        servers[currentHost] = st
        stage.say("updates Home status conditions on \(currentHost)")
    }

    private func checkFindingsRules(mode: Int) {
        let now = stage.serverNow
        let st = servers[currentHost] ?? ServerState(host: currentHost)
        let generatedAt = st.oldSnapshot ? now.addingTimeInterval(-20 * 60) : now
        let degraded = st.degradedService
            ? [Service(name: "scraper", state: "running", health: "unhealthy", status: "unhealthy", image: nil, project: nil, createdAt: nil, cpuPercent: nil, memUsage: nil, memLimit: nil)]
            : []
        let monState = st.monitorMaintenance ? "maintenance" : (st.monitorPending ? "pending" : (st.monitorDown ? "down" : "up"))
        let monitors = [Monitor(name: "Scraper", up: !st.monitorDown, state: monState)]
        let dests: [String: String] = st.backupPartialB2
            ? ["proton": "ok", "b2": "failed"]
            : (st.backupPartialSpareOnly ? ["proton": "failed", "b2": "ok"] : ["nas": "ok", "b2": "ok"])
        let weeklyResult: BackupResult = (st.backupPartialB2 || st.backupPartialSpareOnly) ? .partial : .ok
        let status = Status(
            generatedAt: generatedAt,
            backup: Backup(
                last: nil,
                jobs: [BackupRun(job: "weekly", startedAt: now.addingTimeInterval(-3600), durationS: 60, result: weeklyResult, snapshotId: nil, destinations: dests, addedPrimary: nil, addedB2: nil)],
                history: [],
                nextRun: nil,
                error: nil
            ),
            services: Services(total: 10, running: st.degradedService ? 9 : 10, degraded: degraded, error: nil),
            system: SystemInfo(uptimeS: 1000, load1: 0.2, load5: 0.2, memTotal: 1000, memUsed: 400, disks: [Disk(mount: "storage", size: 1000, free: UInt64((1.0 - st.diskPercent) * 1000))], error: nil),
            uptime: Uptime(total: 1, up: st.monitorDown ? 0 : 1, monitors: monitors, error: nil),
            renewals: nil,
            hosts: [HostSystem(name: "nas", status: st.hostDown ? "down" : "up", cpuPercent: 10, memPercent: 20, diskPercent: 20, uptimeS: 100, load1: nil, tempC: nil)],
            hostsError: st.hostsError ? "Can't read hosts" : nil
        )
        let aiStatus = AIStatus(
            provider: "gemini",
            choices: [
                AIChoice(
                    id: "gemini", label: "Gemini", available: !st.aiUnavailable, model: "flash",
                    detail: st.aiUnavailable ? "Offline" : nil, today: 1,
                    quota: [AIQuota(label: "Week", usedPercent: st.aiQuotaUsed, resetsAt: now.addingTimeInterval(3600), background: nil)],
                    accounts: nil
                )
            ]
        )
        let minor = AppFinding(id: "c1", app: "Reader", area: "Search", title: "Minor", kind: "Glitch", serious: false, state: "new", foundAt: now, hasFix: false)
        let major = AppFinding(id: "c2", app: "Tasks", area: "Sync", title: "Major", kind: "Lost data", serious: true, state: "new", foundAt: now, hasFix: true)
        let checkupUnseen = mode == 0 ? [minor, major] : []

        let found = Findings.all(in: status, ai: aiStatus, checkup: checkupUnseen, now: now)

        // Sorted by level
        for i in found.indices.dropFirst() {
            stage.check("findings.sortedByLevel", found[i - 1].level <= found[i].level,
                        "Home findings are ordered broken, then warning, then note",
                        expected: "non-decreasing level", got: "\(found[i - 1].level) before \(found[i].level)")
        }
        // Service + monitor merged
        if st.degradedService && st.monitorDown && !st.monitorMaintenance {
            stage.check("findings.serviceAndMonitorMerged",
                        found.contains { $0.id == "service-scraper" } && !found.contains { $0.id == "monitor-Scraper" },
                        "A degraded service and its down monitor are shown as one problem, not two",
                        expected: "service-scraper only", got: "\(found.map(\.id))")
        }
        // Maintenance monitor ignored
        if st.monitorMaintenance && !st.degradedService {
            stage.check("findings.maintenanceIgnored", !found.contains { $0.id == "monitor-Scraper" },
                        "A monitor in maintenance is not listed as a problem",
                        expected: "absent", got: "\(found.map(\.id))")
        }
        // Only B2 partial counts
        if st.backupPartialSpareOnly && !st.backupPartialB2 {
            stage.check("findings.onlyB2PartialCounts", !found.contains { $0.id == "backup-weekly" },
                        "A partial backup missing only a spare copy is not a problem on Home",
                        expected: "no backup-weekly finding", got: "\(found.map(\.id))")
        } else if st.backupPartialB2 {
            stage.check("findings.b2PartialBroken", found.first { $0.id == "backup-weekly" }?.level == .broken,
                        "A partial backup missing B2 is a broken finding on Home",
                        expected: "broken", got: "\(String(describing: found.first { $0.id == "backup-weekly" }?.level))")
        }
        // hostsError is a quiet note
        if st.hostsError {
            stage.check("findings.hostsErrorNote", found.first { $0.id == "hosts-error" }?.level == .note,
                        "Unreadable machine data is a quiet note, not a problem",
                        expected: "note", got: "\(String(describing: found.first { $0.id == "hosts-error" }?.level))")
        }
        // Serious checkup finding leads
        if mode == 0, let checkupNote = found.first(where: { $0.id == "checkup" }) {
            stage.check("findings.checkupSeriousLead", checkupNote.level == .note && checkupNote.detail == "Major",
                        "New check-up findings appear as a note led by a serious finding",
                        expected: "note with detail Major", got: "\(checkupNote.level) \(checkupNote.detail)")
        }
        stage.say("checks Home findings (\(found.count) items)")
    }

    private func checkStreamAndRoutes(choice: Int) {
        var parser = StreamParser()
        switch choice % 3 {
        case 0:
            let e1 = parser.feed("event: job")
            let e2 = parser.feed(#"data: {"id":"j1"}"#)
            let e3 = parser.feed("")
            let ok: Bool = {
                if case .other = e1, case .other = e2, case .other = e3 { return true }
                return false
            }()
            stage.check("stream.namedEventsSafe", ok,
                        "Named non-status SSE events are safely ignored without error",
                        expected: ".other", got: "not .other")
        case 1:
            let json = String(decoding: (try? JSONSerialization.data(withJSONObject: SampleData.object(SampleData.json))) ?? Data(), as: UTF8.self)
            _ = parser.feed("event: status")
            let ev = parser.feed("data: " + json)
            let isStatus: Bool = { if case .status = ev { return true }; return false }()
            stage.check("stream.statusDecodes", isStatus,
                        "A valid status SSE line decodes into a status update",
                        expected: ".status", got: "\(ev)")
        default:
            let bad = URL(string: "glance://problem/service/foo%2Fbar")
            let nested = URL(string: "glance://action/a/b")
            stage.check("route.rejectsBadPaths",
                        bad.flatMap(Route.init) == nil && nested.flatMap(Route.init) == nil,
                        "Deep links reject nested or slash-encoded paths",
                        expected: "nil", got: "parsed")
        }
        stage.say("checks SSE stream parser and deep link routes")
    }
}
