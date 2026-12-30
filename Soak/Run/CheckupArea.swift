import Foundation
@testable import Glance

/// App check-up: decisions made quickly one after another, refused ones, the list changing underneath,
/// unseen tracking, and older servers.
@MainActor
final class CheckupArea: Area {
    static let title = "Check-up"

    // 0: normal server, 1: older server
    static let setup = [2]

    enum Do: Int, CaseIterable {
        case load, decide, decideClosed, setMode, setNotify, markSeen, mutateList, loadDetail, deliver, toggleOlderServer
    }

    static let ops: [Op] = Do.allCases.map { d in
        switch d {
        case .load: Op(name: "load", weight: 14, kind: "load")
        case .decide: Op(name: "decide", weight: 22, a: 4, b: 3, kind: "decide", choosesFirst: true)
        case .decideClosed: Op(name: "decideClosed", weight: 6, kind: "closed")
        case .setMode: Op(name: "setMode", weight: 10, a: 4, kind: "mode")
        case .setNotify: Op(name: "setNotify", weight: 8, a: 2, kind: "notify")
        case .markSeen: Op(name: "markSeen", weight: 8, kind: "seen")
        case .mutateList: Op(name: "mutateList", weight: 12, a: 5, b: 4, kind: "mutate")
        case .loadDetail: Op(name: "loadDetail", weight: 6, a: 5, kind: "detail")
        case .deliver: Op(name: "deliver", weight: 28, a: 4, b: 2, kind: "deliver")
        case .toggleOlderServer: Op(name: "toggleOlderServer", weight: 4, kind: "older")
        }
    }

    private struct ServerFinding {
        var id: String
        var app: String
        var area: String
        var title: String
        var kind: String
        var serious: Bool
        var state: String
        var foundAt: Date
        var hasFix: Bool

        func dict() -> [String: Any] {
            [
                "id": id,
                "app": app,
                "area": area,
                "title": title,
                "kind": kind,
                "serious": serious,
                "state": state,
                "foundAt": Net.stamp(foundAt),
                "hasFix": hasFix,
            ]
        }
    }

    private var net = Net()
    private var store: CheckupStore!
    private var stage: Stage!

    private var serverMode = "even"
    private var serverNotify = true
    private var serverFindings: [ServerFinding] = []
    private var olderServer = false
    private var foundAtSeq = 0
    private var checkupConfirmations = 0
    private var checkupShownFlightID = 0
    private var expectedCheckup: (mode: String, notify: Bool, findings: [(id: String, state: String, foundAt: Date)])?
    private var checkupSnapshots: [Int: (dict: [String: Any], older: Bool, mode: String, notify: Bool, findings: [ServerFinding], confirmations: Int)] = [:]
    private var explicitLoadTasks: [String: Task<Void, Never>] = [:]
    private var tagCounter = 0
    private var loadTasks: [Task<Void, Never>] = []
    private var seenMarks: Set<String> = []
    private var hasMarkedSeen = false

    init() {}

    func cleanup() {
        for t in loadTasks { t.cancel() }
        loadTasks.removeAll()
        net.uninstall()
    }

    private func nextFoundAt(offset: TimeInterval = 0) -> Date {
        foundAtSeq += 1
        // Always advance whole seconds so seenMark ("id <Int(foundAt)>") never collides on re-found items
        return stage.serverNow.addingTimeInterval(offset + Double(foundAtSeq) * 2.0)
    }

    private func checkupDict() -> [String: Any] {
        [
            "mode": serverMode,
            "modes": [
                ["id": "off", "name": "Off"],
                ["id": "easy", "name": "Easy"],
                ["id": "even", "name": "Even"],
                ["id": "wild", "name": "Wild"],
            ],
            "state": serverMode == "off" ? "off" : "asleep",
            "line": "Waiting",
            "notify": serverNotify,
            "looked": 10,
            "total": 20,
            "findings": serverFindings.map { $0.dict() },
        ]
    }

    func play(_ s: Situation, on stage: Stage) async {
        self.stage = stage
        stage.begin(seed: 511)
        net.install(baseURL: "https://checkup-\(stage.nextUUID().uuidString).example.com")
        net.onRequest = { [weak self] f in self?.captureRequest(f) }
        store = CheckupStore()
        olderServer = s.setup[0] == 1
        serverMode = "even"
        serverNotify = true
        checkupConfirmations = 0
        checkupShownFlightID = 0
        expectedCheckup = nil
        checkupSnapshots = [:]
        explicitLoadTasks = [:]
        foundAtSeq = 0
        seenMarks = []
        hasMarkedSeen = false
        serverFindings = [
            ServerFinding(id: "s1", app: "Tasks", area: "Reminders", title: "Undo removes two", kind: "Lost data", serious: true, state: "new", foundAt: nextFoundAt(offset: -3600), hasFix: true),
            ServerFinding(id: "f2", app: "Reader", area: "Library", title: "Sort skips empty", kind: "Wrong result", serious: false, state: "new", foundAt: nextFoundAt(offset: -3600), hasFix: true),
            ServerFinding(id: "f3", app: "Reader", area: "Search", title: "Empty search spins", kind: "Stuck screen", serious: false, state: "new", foundAt: nextFoundAt(offset: -3600), hasFix: false),
            ServerFinding(id: "f4", app: "Tasks", area: "Lists", title: "Closed fix", kind: "Wrong result", serious: false, state: "done", foundAt: nextFoundAt(offset: -86400), hasFix: true),
        ]

        net.autoRespond = { [weak self] f in
            guard let self else { return .failure(CancellationError()) }
            return self.autoReply(f)
        }
        await store.load()
        net.autoRespond = nil

        stage.say("Check-up loaded\(olderServer ? " (older server)" : "")")
        for (i, step) in s.steps.enumerated() {
            stage.step = i
            stage.pass(2)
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
        for _ in 0..<40 {
            await net.pump(rounds: 4)
            let ids = Set(["s1", "f2", "f3", "f4"]).union(store.checkup?.findings.map(\.id) ?? [])
            let anyChanging = store.isChanging(CheckupStore.modeKey) || store.isChanging(CheckupStore.notifyKey)
                || ids.contains { store.isChanging($0) }
            if !anyChanging && net.flights.isEmpty { break }
        }
        for t in loadTasks { await t.value }
        loadTasks.removeAll()
        await store.load()
        net.autoRespond = nil
    }

    func checkEnd() {
        stage.check("checkup.settled", !store.isChanging(CheckupStore.modeKey) && !store.isChanging(CheckupStore.notifyKey),
                    "Once all answers arrive, check-up mode and notification switches are idle",
                    expected: "idle", got: "still changing")
        if olderServer {
            stage.check("checkup.olderServer", store.unsupported && store.checkup == nil && store.unseen.isEmpty,
                        "An older server marks check-up unsupported with no findings",
                        expected: "unsupported, nil checkup, 0 unseen", got: "unsupported=\(store.unsupported) unseen=\(store.unseen.count)")
        } else if let checkup = store.checkup {
            stage.check("checkup.modeAndNotifyMatch", store.mode == serverMode && store.notify == serverNotify,
                        "Check-up mode and notify match the server once settled",
                        expected: "\(serverMode)/\(serverNotify)", got: "\(store.mode)/\(store.notify)")
            for f in checkup.findings {
                stage.check("checkup.noPendingLeft", !store.isChanging(f.id),
                            "No finding stays pending once all answers arrive",
                            expected: "not changing \(f.id)", got: "still changing")
            }
            stage.check("checkup.findingsMatchServer",
                        checkup.findings.map { "\($0.id):\($0.state)" } == serverFindings.map { "\($0.id):\($0.state)" },
                        "Check-up findings match the server once settled",
                        expected: "\(serverFindings.map { "\($0.id):\($0.state)" })",
                        got: "\(checkup.findings.map { "\($0.id):\($0.state)" })")
            for (id, reason) in store.refusals where id != CheckupStore.modeKey && id != CheckupStore.notifyKey {
                let stillDecidable = serverFindings.first(where: { $0.id == id }).map {
                    [CheckupStore.new, CheckupStore.wanted, CheckupStore.notWanted].contains($0.state)
                } ?? false
                stage.check("checkup.listChangeClearsRefusal", stillDecidable,
                            "When a finding changes to closed or disappears, its old refusal clears",
                            expected: "nil refusal for \(id)", got: reason)
            }
            if hasMarkedSeen {
                for sf in serverFindings where sf.state == CheckupStore.new {
                    let mark = "\(sf.id) \(Int(sf.foundAt.timeIntervalSince1970))"
                    if !seenMarks.contains(mark) {
                        stage.check("checkup.unseenTracksNewAndRefound", store.unseen.contains(where: { $0.id == sf.id }),
                                    "New or re-found check-up findings stay unseen until marked seen",
                                    expected: "\(sf.id) in unseen", got: "missing from unseen")
                    }
                }
            }
        }
    }

    private func captureRequest(_ f: Flight) {
        guard f.method == "GET", f.path == "/api/v1/checkup" else { return }
        checkupSnapshots[f.id] = (checkupDict(), olderServer, serverMode, serverNotify, serverFindings, checkupConfirmations)
    }

    private func autoReply(_ f: Flight) -> NetResult {
        if f.method == "GET", f.path == "/api/v1/checkup" {
            if let snap = checkupSnapshots[f.id] {
                if snap.older {
                    expectedCheckup = nil
                    return Net.text(404, "404 page not found")
                }
                if snap.confirmations == checkupConfirmations, f.id > checkupShownFlightID {
                    checkupShownFlightID = f.id
                    expectedCheckup = (snap.mode, snap.notify, snap.findings.map { ($0.id, $0.state, $0.foundAt) })
                    if hasMarkedSeen {
                        let currentMarks = Set(snap.findings.map { "\($0.id) \(Int($0.foundAt.timeIntervalSince1970))" })
                        seenMarks = seenMarks.intersection(currentMarks)
                    }
                }
                return Net.json(snap.dict)
            }
            if olderServer {
                expectedCheckup = nil
                return Net.text(404, "404 page not found")
            }
            return Net.json(checkupDict())
        }
        if olderServer { return Net.text(404, "404 page not found") }
        if f.method == "GET", f.path.hasPrefix("/api/v1/checkup/") {
            let id = String(f.path.dropFirst("/api/v1/checkup/".count))
            if serverFindings.contains(where: { $0.id == id }) {
                return Net.json(["id": id, "what": "Detail for \(id)", "see": ["Step 1"], "good": true])
            }
            return Net.json(["error": "This finding is no longer there."], code: 410)
        }
        if f.method == "POST", f.path == "/api/v1/checkup" {
            if f.body["finding"] as? String == "f3" {
                return Net.json(["error": "The list could not be saved."], code: 502)
            }
            applyServerChange(f.body)
            checkupConfirmations += 1
            expectedCheckup = (serverMode, serverNotify, serverFindings.map { ($0.id, $0.state, $0.foundAt) })
            return Net.json(checkupDict())
        }
        return Net.text(404, "not here")
    }

    private func applyServerChange(_ body: [String: Any]) {
        if let m = body["mode"] as? String { serverMode = m }
        if let n = body["notify"] as? Bool { serverNotify = n }
        if let id = body["finding"] as? String, let want = body["want"] as? String,
           let idx = serverFindings.firstIndex(where: { $0.id == id }),
           [CheckupStore.new, CheckupStore.wanted, CheckupStore.notWanted].contains(serverFindings[idx].state) {
            serverFindings[idx].state = ["yes": CheckupStore.wanted, "no": CheckupStore.notWanted][want] ?? CheckupStore.new
        }
    }

    private func perform(_ s: Step) async {
        switch Do(rawValue: s.op) {
        case .load:
            tagCounter += 1
            let tag = "chk-\(tagCounter)"
            let t = Net.$requestTag.withValue(tag) {
                Task { @MainActor in
                    _ = await store.load()
                }
            }
            explicitLoadTasks[tag] = t
            loadTasks.append(t)
            await net.waitUntil { self.net.flights.contains { $0.tag == tag } }
            stage.say("reloads check-up list")

        case .decide:
            guard let findings = store.checkup?.findings.filter({ CheckupStore.canDecide($0) }), !findings.isEmpty else { return }
            let finding = findings[s.a % findings.count]
            let wants: [Bool?] = [true, false, nil]
            let choice = wants[s.b % wants.count]
            let wasChanging = store.isChanging(finding.id)
            let beforeState = store.state(of: finding)
            let beforePending = store.pendingWant(for: finding.id)
            let alreadyQueued = net.flights.contains { $0.method == "POST" && $0.path == "/api/v1/checkup" && ($0.body["finding"] as? String) == finding.id }
            let postsBefore = net.flights.filter { $0.method == "POST" && $0.path == "/api/v1/checkup" && ($0.body["finding"] as? String) == finding.id }.count
            store.want(finding, choice)
            await net.pump()
            if wasChanging {
                let postsAfter = net.flights.filter { $0.method == "POST" && $0.path == "/api/v1/checkup" && ($0.body["finding"] as? String) == finding.id }.count
                stage.check("checkup.secondTapWhileSavingIgnored",
                            store.pendingWant(for: finding.id) == beforePending && (!alreadyQueued || postsAfter == postsBefore),
                            "A second decision on a finding while saving is ignored",
                            expected: beforePending ?? "nil", got: store.pendingWant(for: finding.id) ?? "nil")
                stage.say("taps decision on \(finding.id) while already saving (ignored)")
            } else if CheckupStore.targetState(for: choice) == beforeState {
                let postsAfter = net.flights.filter { $0.method == "POST" && $0.path == "/api/v1/checkup" && ($0.body["finding"] as? String) == finding.id }.count
                stage.check("checkup.sameStateNoOp", !store.isChanging(finding.id) && postsAfter == postsBefore,
                            "Choosing the state a finding already has sends nothing",
                            expected: "no flight", got: "\(postsAfter - postsBefore) new")
                stage.say("taps same state on \(finding.id) (no-op)")
            } else {
                stage.check("checkup.decisionWaitsForServer",
                            store.state(of: finding) == beforeState && store.isChanging(finding.id),
                            "Finding decisions wait for the server before changing state",
                            expected: "\(beforeState), changing", got: "\(store.state(of: finding)), changing=\(store.isChanging(finding.id))")
                stage.say("chooses \(choice.map { $0 ? "Want it" : "Not wanted" } ?? "Decide later") on \(finding.id)")
            }

        case .decideClosed:
            guard let closed = store.checkup?.findings.first(where: { !CheckupStore.canDecide($0) && !store.isChanging($0.id) }) else { return }
            let postsBefore = net.flights.filter { $0.method == "POST" && $0.path == "/api/v1/checkup" && ($0.body["finding"] as? String) == closed.id }.count
            store.want(closed, true)
            await net.pump()
            let postsAfter = net.flights.filter { $0.method == "POST" && $0.path == "/api/v1/checkup" && ($0.body["finding"] as? String) == closed.id }.count
            stage.check("checkup.closedFindingNotDecidable", !store.isChanging(closed.id) && postsAfter == postsBefore,
                        "Already fixed or changed findings cannot be decided",
                        expected: "ignored", got: "started change")
            stage.say("tries deciding closed finding \(closed.id) (ignored)")

        case .setMode:
            guard !olderServer else { return }
            let modes = ["off", "easy", "even", "wild"]
            let m = modes[s.a % modes.count]
            store.setMode(m)
            await net.pump()
            stage.check("checkup.modeOptimistic", store.mode == m,
                        "Check-up mode updates at once when tapped",
                        expected: m, got: store.mode)
            stage.say("sets check-up mode to \(m)")

        case .setNotify:
            guard !olderServer else { return }
            let on = s.a == 0
            store.setNotify(on)
            await net.pump()
            stage.check("checkup.notifyOptimistic", store.notify == on,
                        "Morning message switch moves at once when tapped",
                        expected: "\(on)", got: "\(store.notify)")
            stage.say("sets morning message to \(on)")

        case .markSeen:
            store.markSeen()
            hasMarkedSeen = true
            if let list = store.checkup?.findings {
                seenMarks = Set(list.map { "\($0.id) \(Int($0.foundAt.timeIntervalSince1970))" })
            }
            stage.check("checkup.markSeenClearsUnseen", store.unseen.isEmpty,
                        "Marking findings seen leaves no unseen findings",
                        expected: "0 unseen", got: "\(store.unseen.count)")
            stage.say("marks current check-up findings as seen")

        case .mutateList:
            mutateServerFindings(mode: s.a, idx: s.b)

        case .loadDetail:
            let ids = ["s1", "f2", "f3", "f4", "missing"]
            let id = ids[s.a % ids.count]
            let t = Task { @MainActor in await store.loadDetail(id) }
            loadTasks.append(t)
            await net.pump()
            stage.say("requests detail for \(id)")

        case .deliver:
            await deliverNext(mode: s.a, pickLast: s.b == 1)

        case .toggleOlderServer:
            olderServer.toggle()
            stage.say(olderServer ? "server becomes older (404)" : "server supports check-up")

        case .none:
            break
        }
    }

    private func mutateServerFindings(mode: Int, idx: Int) {
        switch mode % 5 {
        case 0:
            // Mark a finding done or gone
            guard !serverFindings.isEmpty else { return }
            let i = idx % serverFindings.count
            serverFindings[i].state = idx % 2 == 0 ? CheckupStore.done : CheckupStore.gone
            stage.say("finding \(serverFindings[i].id) becomes \(serverFindings[i].state) on server")
        case 1:
            // Remove a non-f3 finding
            if let i = serverFindings.firstIndex(where: { $0.id != "f3" }) {
                let removed = serverFindings.remove(at: i)
                stage.say("finding \(removed.id) removed from server")
            }
        case 2:
            // Add a backdated finding (earlier foundAt than existing ones!)
            foundAtSeq += 1
            let id = "late-\(foundAtSeq)"
            let earlier = stage.serverNow.addingTimeInterval(-86_400 - Double(foundAtSeq) * 10)
            serverFindings.append(ServerFinding(id: id, app: "Tasks", area: "Sync", title: "Backdated \(id)", kind: "Wrong result", serious: false, state: "new", foundAt: earlier, hasFix: true))
            stage.say("new finding \(id) added with earlier timestamp")
        case 3:
            // Re-find "s1" with a fresh foundAt (new occurrence of same id!)
            let freshAt = nextFoundAt(offset: 100)
            if let i = serverFindings.firstIndex(where: { $0.id == "s1" }) {
                serverFindings[i].state = CheckupStore.new
                serverFindings[i].foundAt = freshAt
            } else {
                serverFindings.insert(ServerFinding(id: "s1", app: "Tasks", area: "Reminders", title: "Undo removes two", kind: "Lost data", serious: true, state: "new", foundAt: freshAt, hasFix: true), at: 0)
            }
            stage.say("finding s1 found anew on server")
        default:
            // Ensure f3 is present so refusal scenarios remain reachable
            if !serverFindings.contains(where: { $0.id == "f3" }) {
                serverFindings.append(ServerFinding(id: "f3", app: "Reader", area: "Search", title: "Empty search spins", kind: "Stuck screen", serious: false, state: "new", foundAt: nextFoundAt(offset: -3600), hasFix: false))
                stage.say("f3 restored on server")
            }
        }
    }

    private func deliverNext(mode: Int, pickLast: Bool) async {
        guard let flight = pickLast ? net.takeLast() : net.takeFirst() else { return }

        if flight.method == "GET", flight.path == "/api/v1/checkup" {
            let snap = checkupSnapshots[flight.id]
            let isOlder = snap?.older ?? olderServer
            let stale = (snap.map { $0.confirmations < checkupConfirmations } ?? false) || flight.id < checkupShownFlightID
            let explicitTask = flight.tag.flatMap { explicitLoadTasks.removeValue(forKey: $0) }
            if isOlder {
                flight.resume(with: Net.text(404, "404 page not found"))
                if let explicitTask { await explicitTask.value } else { await net.pump() }
                expectedCheckup = nil
                if olderServer, (snap?.confirmations ?? checkupConfirmations) == checkupConfirmations {
                    stage.check("checkup.olderServer", store.unsupported && store.checkup == nil && store.unseen.isEmpty,
                                "An older server marks check-up unsupported with no findings",
                                expected: "unsupported, nil checkup, 0 unseen", got: "unsupported=\(store.unsupported)")
                }
                stage.say("check-up load gets 404 from older server")
            } else if mode == 3 {
                flight.resume(with: .failure(APIError.transport("The request timed out.", .timedOut)))
                if let explicitTask { await explicitTask.value } else { await net.pump() }
                stage.say("check-up load times out")
            } else {
                flight.resume(with: Net.json(snap?.dict ?? checkupDict()))
                if let explicitTask { await explicitTask.value } else { await net.pump() }
                if stale {
                    if let expected = expectedCheckup, let got = store.checkup {
                        let gotSummary = got.findings.map { "\($0.id):\($0.state):\(Int($0.foundAt.timeIntervalSince1970))" }
                        let expSummary = expected.findings.map { "\($0.id):\($0.state):\(Int($0.foundAt.timeIntervalSince1970))" }
                        stage.check("checkup.staleLoadIgnored",
                                    got.mode == expected.mode && got.notify == expected.notify && gotSummary == expSummary,
                                    "A check-up reload asked before a newer answer never overwrites the newer state",
                                    expected: "\(expected.mode)/\(expected.notify)/\(expSummary.count)",
                                    got: "\(got.mode)/\(got.notify)/\(gotSummary.count)")
                    }
                } else {
                    checkupShownFlightID = flight.id
                    let snapFindings = snap?.findings ?? serverFindings
                    expectedCheckup = (
                        snap?.mode ?? serverMode,
                        snap?.notify ?? serverNotify,
                        snapFindings.map { ($0.id, $0.state, $0.foundAt) }
                    )
                    if hasMarkedSeen {
                        let currentMarks = Set(snapFindings.map { "\($0.id) \(Int($0.foundAt.timeIntervalSince1970))" })
                        seenMarks = seenMarks.intersection(currentMarks)
                    }
                }
                stage.say("delivers check-up list\(stale ? " (stale)" : "")")
            }
            return
        }

        if flight.method == "GET", flight.path.hasPrefix("/api/v1/checkup/") {
            let id = String(flight.path.dropFirst("/api/v1/checkup/".count))
            if olderServer {
                flight.resume(with: Net.text(404, "404 page not found"))
            } else if serverFindings.contains(where: { $0.id == id }) {
                flight.resume(with: Net.json(["id": id, "what": "Detail for \(id)", "see": ["Step 1"], "good": true]))
            } else {
                flight.resume(with: Net.json(["error": "This finding is no longer there."], code: 410))
            }
            await net.pump()
            stage.say("delivers check-up detail for \(id)")
            return
        }

        if flight.method == "POST", flight.path == "/api/v1/checkup" {
            if olderServer {
                flight.resume(with: Net.text(404, "404 page not found"))
                await net.pump()
                return
            }
            let fid = flight.body["finding"] as? String
            let existingIDs = Set(net.flights.map(\.id))
            func checkupSettled() -> Bool {
                if let fid { return !self.store.isChanging(fid) }
                return !self.store.isChanging(CheckupStore.modeKey) && !self.store.isChanging(CheckupStore.notifyKey)
            }
            if fid == "f3" || mode == 1 {
                let want = flight.body["want"] as? String
                let wantTarget = want.flatMap { ["yes": CheckupStore.wanted, "no": CheckupStore.notWanted][$0] ?? CheckupStore.new }
                let serverAlreadyMatches = fid.flatMap { id in serverFindings.first { $0.id == id }?.state } == wantTarget
                flight.resume(with: Net.json(["error": "The list could not be saved."], code: 502))
                await settleNewFollowUps(excluding: existingIDs, until: checkupSettled)
                if let fid, !store.isChanging(fid), !serverAlreadyMatches {
                    let current = store.checkup?.findings.first { $0.id == fid }
                    let expectedServer = serverFindings.first { $0.id == fid }?.state
                    if let current, let expectedServer, CheckupStore.canDecide(current) {
                        stage.check("checkup.refusedStaysOpen",
                                    store.state(of: current) == expectedServer && store.refusals[fid] != nil && !store.unsure.contains(fid),
                                    "A refused finding decision stays unchanged and says why without marking unsure",
                                    expected: "\(expectedServer), refusal, not unsure",
                                    got: "\(store.state(of: current)), refusal=\(store.refusals[fid] ?? "nil"), unsure=\(store.unsure.contains(fid))")
                    }
                }
                stage.say("check-up decision refused (502)")
            } else if mode == 2 {
                // Lost answer: server applied the change (if finding is still decidable), client gets timeout and reconciles on load
                let wasDecidable = fid.flatMap { id in serverFindings.first(where: { $0.id == id }) }
                    .map { [CheckupStore.new, CheckupStore.wanted, CheckupStore.notWanted].contains($0.state) } ?? false
                applyServerChange(flight.body)
                flight.resume(with: .failure(APIError.transport("The request timed out.", .timedOut)))
                await settleNewFollowUps(excluding: existingIDs, until: checkupSettled)
                if let fid, wasDecidable {
                    stage.check("checkup.lostReconciles", store.refusals[fid] == nil && !store.unsure.contains(fid),
                                "When a lost decision actually reached the server, reloading clears refusal and unsure",
                                expected: "cleared", got: "refusal=\(store.refusals[fid] ?? "nil") unsure=\(store.unsure.contains(fid))")
                }
                stage.say("check-up decision answer lost (reconciled)")
            } else {
                applyServerChange(flight.body)
                checkupConfirmations += 1
                expectedCheckup = (serverMode, serverNotify, serverFindings.map { ($0.id, $0.state, $0.foundAt) })
                flight.resume(with: Net.json(checkupDict()))
                await net.waitUntil { checkupSettled() }
                stage.say("check-up change confirmed")
            }
            return
        }

        flight.resume(with: Net.text(404, "not here"))
        await net.pump()
    }

    private func settleNewFollowUps(excluding existingIDs: Set<Int>, until done: () -> Bool) async {
        let deadline = ContinuousClock.now + .milliseconds(30)
        while !done(), ContinuousClock.now < deadline {
            for f in net.flights where !existingIDs.contains(f.id) && !f.isSettled {
                f.resume(with: autoReply(f))
            }
            net.prune()
            await Task.yield()
            try? await Task.sleep(for: .microseconds(100))
        }
    }
}
