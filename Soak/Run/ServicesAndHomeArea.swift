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
    private var completedLoads = 0
    private var explicitServiceFlightIDs: Set<Int> = []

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
        [
            "events": [
                ["at": Net.stamp(stage.serverNow.addingTimeInterval(-600)), "kind": "service", "name": "event-\(host)", "from": "fine", "to": "broken"]
            ]
        ]
    }

    func play(_ s: Situation, on stage: Stage) async {
        self.stage = stage
        stage.begin(seed: 613)
        serverCounter = 1
        currentHost = "srv1.example.com"
        net.install(baseURL: "https://\(currentHost)", apiKey: "k1")
        var initState = ServerState(host: currentHost)
        initState.degradedService = s.setup[0] == 0
        initState.monitorDown = s.setup[0] == 0
        servers = [currentHost: initState]
        oldStores = []
        serverMisses = 0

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
        net.autoRespond = nil
    }

    func checkEnd() {
        checkNoOldServerDataShown()
        stage.check("services.settled", services.restarting.isEmpty,
                    "Once all restart answers arrive, no service stays restarting",
                    expected: "empty restarting", got: "\(services.restarting)")
    }

    private func autoReply(_ f: Flight) -> NetResult {
        if f.path == "/api/v1/services" { return Net.json(servicesDict(for: f.host)) }
        if f.path == "/api/v1/house/history" { return Net.json(historyDict(for: f.host)) }
        if f.path == "/api/v1/actions" { return Net.json(["actions": [["id": "act-\(f.host)", "label": "Run", "kind": "command"]]]) }
        if f.path == "/api/v1/jobs" { return Net.json(["jobs": []]) }
        if f.method == "POST", f.path.hasSuffix("/restart") {
            let parts = f.path.split(separator: "/").map(String.init)
            let name = parts.count > 3 ? parts[3] : "scraper"
            if name == "library" { return Net.text(502, "docker: no answer within 10s") }
            servers[f.host]?.degradedService = false
            return .success((Data(), 204))
        }
        return Net.text(404, "not here")
    }

    private func perform(_ s: Step) async {
        switch Do(rawValue: s.op) {
        case .loadServices:
            let svcStore = services!
            let before = Set(net.flights.map(\.id))
            let t = Task { @MainActor in
                await svcStore.load()
                self.completedLoads += 1
            }
            sessionTasks.append(t)
            await net.waitUntil { self.net.flights.contains { !before.contains($0.id) && $0.path == "/api/v1/services" } }
            for f in net.flights where !before.contains(f.id) && f.path == "/api/v1/services" {
                explicitServiceFlightIDs.insert(f.id)
            }
            stage.say("refreshes services on \(currentHost)")

        case .loadHistory:
            let histStore = history!
            let t = Task { @MainActor in
                _ = await histStore.load()
                self.completedLoads += 1
            }
            sessionTasks.append(t)
            await net.waitUntil { self.net.flights.contains { $0.path == "/api/v1/house/history" } }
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

            // Immediately start initial load on the new server
            let newSvc = services!
            let newHist = history!
            let before = Set(net.flights.map(\.id))
            let t1 = Task { @MainActor in
                await newSvc.load()
                self.completedLoads += 1
            }
            let t2 = Task { @MainActor in
                _ = await newHist.load()
                self.completedLoads += 1
            }
            sessionTasks.append(contentsOf: [t1, t2])
            await net.waitUntil { self.net.flights.contains { !before.contains($0.id) && $0.host == self.currentHost && $0.path == "/api/v1/services" } }
            for f in net.flights where !before.contains(f.id) && f.path == "/api/v1/services" {
                explicitServiceFlightIDs.insert(f.id)
            }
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
            let isExplicit = explicitServiceFlightIDs.remove(flight.id) != nil
            if isOldServer {
                // Old server answer arrives late after server address was changed!
                flight.resume(with: Net.json(servicesDict(for: flight.host)))
                await net.pump()
                checkNoOldServerDataShown()
                stage.say("late services answer from old \(flight.host) arrives (ignored by new server)")
                return
            }
            let loadsBefore = completedLoads
            if mode == 3 {
                if case .loaded = services.state {
                    serverMisses += 1
                    flight.resume(with: .failure(APIError.transport("The request timed out.", .timedOut)))
                    if isExplicit {
                        await net.waitUntil { self.completedLoads > loadsBefore }
                    } else {
                        await net.pump()
                    }
                    if isExplicit {
                        if serverMisses == 1 {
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
                    flight.resume(with: Net.json(servicesDict(for: flight.host)))
                    if isExplicit {
                        await net.waitUntil { self.completedLoads > loadsBefore }
                    } else {
                        await net.pump()
                    }
                    stage.say("delivers initial services for \(flight.host)")
                }
            } else {
                serverMisses = 0
                flight.resume(with: Net.json(servicesDict(for: flight.host)))
                if isExplicit {
                    await net.waitUntil { self.completedLoads > loadsBefore }
                    stage.check("home.recoveryClearsStale", services.stale == nil,
                                "A successful refresh clears any stale warning",
                                expected: "nil stale", got: services.stale ?? "nil")
                } else {
                    await net.pump()
                }
                stage.say("delivers services for \(flight.host)")
            }
            return
        }

        if flight.path == "/api/v1/house/history" {
            let loadsBefore = completedLoads
            flight.resume(with: Net.json(historyDict(for: flight.host)))
            await net.waitUntil { self.completedLoads > loadsBefore }
            checkNoOldServerDataShown()
            stage.say("delivers history for \(flight.host)")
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
            if name == "library" || mode == 1 {
                flight.resume(with: Net.text(502, "docker: no answer within 10s"))
                await net.waitUntil { self.net.flights.contains { $0.path == "/api/v1/services" && $0.host == self.currentHost } }
                for f in net.takeAll() where f.host == currentHost { f.resume(with: autoReply(f)) }
                await net.waitUntil { !self.services.restarting.contains(name) }
                serverMisses = 0
                stage.check("services.restartRefusedAlert", services.lastError != nil && services.errorTitle == "Restart failed",
                            "A refused service restart sets the Restart failed alert",
                            expected: "Restart failed error", got: "\(services.errorTitle): \(services.lastError ?? "nil")")
                stage.say("restart \(name) refused (502)")
            } else if mode == 2 {
                let now = stage.serverNow
                flight.resume(with: .failure(APIError.transport("The connection was lost.", .networkConnectionLost)))
                await net.waitUntil { self.net.flights.contains { $0.path == "/api/v1/services" && $0.host == self.currentHost } }
                for f in net.takeAll() where f.host == currentHost { f.resume(with: autoReply(f)) }
                await net.waitUntil { !self.services.restarting.contains(name) }
                serverMisses = 0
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
                flight.resume(with: .success((Data(), 204)))
                await net.waitUntil { self.net.flights.contains { $0.path == "/api/v1/services" && $0.host == self.currentHost } }
                for f in net.takeAll() where f.host == currentHost { f.resume(with: autoReply(f)) }
                await net.waitUntil { !self.services.restarting.contains(name) }
                serverMisses = 0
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

    private func mutateStatus(choice: Int, on: Bool) {
        var st = servers[currentHost] ?? ServerState(host: currentHost)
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
