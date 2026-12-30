import Foundation
@testable import Glance

/// Problems: opening one, fixing it, "Working again" only after 15 seconds without trouble,
/// trouble coming back, another problem opened meanwhile, refused fixes, and older servers.
@MainActor
final class ProblemsArea: Area {
    static let title = "Problems"

    // 0: normal server, 1: older server (404 plain)
    static let setup = [2]

    enum Do: Int, CaseIterable {
        case openProblem, manualRefresh, applyFix, doubleFix, deliver, serverStateChange,
             followUpCheck, toggleOlderServer
    }

    static let ops: [Op] = Do.allCases.map { d in
        switch d {
        case .openProblem: Op(name: "openProblem", weight: 18, a: 3, kind: "open", choosesFirst: true)
        case .manualRefresh: Op(name: "manualRefresh", weight: 8, a: 3, kind: "refresh")
        case .applyFix: Op(name: "applyFix", weight: 18, a: 3, b: 2, kind: "fix", choosesFirst: true)
        case .doubleFix: Op(name: "doubleFix", weight: 6, a: 3, kind: "doubleFix")
        case .deliver: Op(name: "deliver", weight: 28, a: 5, b: 2, kind: "deliver")
        case .serverStateChange: Op(name: "serverStateChange", weight: 12, a: 3, b: 3, kind: "stateChange")
        case .followUpCheck: Op(name: "followUpCheck", weight: 16, a: 4, b: 5, kind: "followUp")
        case .toggleOlderServer: Op(name: "toggleOlderServer", weight: 4, a: 2, kind: "older")
        }
    }

    private static let subjects: [ProblemSubject] = [
        ProblemSubject(kind: .service, name: "scraper"),
        ProblemSubject(kind: .backup, name: "weekly"),
        ProblemSubject(kind: .service, name: "library"),
    ]

    private var net = Net()
    private var services: ServicesStore!
    private var actions: ActionsStore!
    private var store: ProblemStore!
    private var stage: Stage!

    // Server state
    private var olderServer = false
    private var missingSubject = false
    private var states: [ProblemSubject: ProblemState] = [:]
    private var loadTasks: [Task<Void, Never>] = []
    private var explicitLoadTasks: [String: Task<Void, Never>] = [:]
    private var tagCounter = 0
    private var problemSnapshot: [Int: (subject: ProblemSubject, state: ProblemState, older: Bool)] = [:]
    private var shownAskID: [ProblemSubject: Int] = [:]
    private var shownByHand: [ProblemSubject: Bool] = [:]
    private var shownDetailState: [ProblemSubject: ProblemState] = [:]

    // Simulated FixFollowUp machine for exact 15s staysFine & trouble-coming-back rules
    private var followUp = FixFollowUp()
    private var followUpStart: TimeInterval = 0
    private var fineSinceSim: TimeInterval? = nil
    private var followUpEnded = false

    init() {}

    func cleanup() {
        for t in loadTasks { t.cancel() }
        loadTasks.removeAll()
        net.uninstall()
    }

    func play(_ s: Situation, on stage: Stage) async {
        self.stage = stage
        stage.begin(seed: 203)
        net.install(baseURL: "https://problems-\(stage.nextUUID().uuidString).example.com")
        net.onRequest = { [weak self] f in self?.captureRequest(f) }
        services = ServicesStore()
        actions = ActionsStore(recoverPolls: 1, recoverInterval: .zero, followInterval: .zero)
        store = ProblemStore(
            services: services,
            actions: actions,
            initialDelay: .zero,
            pollInterval: .zero,
            maxWait: 5.0,
            staysFine: 0
        )
        olderServer = s.setup[0] == 1
        missingSubject = false
        for sub in Self.subjects { states[sub] = .broken }
        explicitLoadTasks = [:]
        problemSnapshot = [:]
        shownAskID = [:]
        shownByHand = [:]
        shownDetailState = [:]
        followUp = FixFollowUp()
        followUpStart = stage.seconds
        fineSinceSim = nil
        followUpEnded = false

        // Pre-load actions and services cleanly so ServicesStore is `.loaded` (avoids 1s retry sleep)
        net.autoRespond = { [weak self] f in
            guard let self else { return .failure(CancellationError()) }
            return self.autoReply(f)
        }
        await services.load()
        await actions.load()
        net.autoRespond = nil

        stage.say("3 problems ready\(olderServer ? " (older server)" : "")")
        for (i, step) in s.steps.enumerated() {
            stage.step = i
            stage.pass(2)
            await perform(step)
        }
        stage.step = s.steps.count
    }

    func finish() async {
        // Move any still-broken problems under active fix to fine so polling finishes cleanly
        for sub in Self.subjects where store.isFixing(sub) {
            states[sub] = .fine
        }
        net.autoRespond = { [weak self] f in
            guard let self else { return .failure(CancellationError()) }
            return self.autoReply(f)
        }
        for f in net.takeAll() {
            f.resume(with: autoReply(f))
        }
        for _ in 0..<25 {
            await net.pump(rounds: 4)
            let anyFixing = Self.subjects.contains { store.isFixing($0) }
            if !anyFixing && net.flights.isEmpty { break }
        }
        for t in loadTasks { await t.value }
        loadTasks.removeAll()
        for sub in Self.subjects {
            await store.load(sub, manualRefresh: false)
        }
        net.autoRespond = nil
    }

    func checkEnd() {
        for sub in Self.subjects {
            stage.check("problem.settled", !store.isFixing(sub),
                        "Once all answers arrive, no problem fix remains stuck working",
                        expected: "not fixing \(sub.name)", got: "still fixing")
            if !olderServer {
                stage.check("problem.matchesServer", store.entry(for: sub).detail?.state == states[sub],
                            "Once all answers arrive, problem state matches the server",
                            expected: "\(states[sub]?.rawValue ?? "nil")",
                            got: "\(store.entry(for: sub).detail?.state.rawValue ?? "nil")")
            }
        }
        let fineSince = ProblemDetail(
            kind: .service, name: "scraper", state: .fine,
            since: stage.serverNow.addingTimeInterval(-300), timesThisWeek: 3
        ).sinceLine(now: stage.serverNow, calendar: stage.calendar)
        stage.check("problem.fineNoSinceLine", fineSince == nil,
                    "A problem that is fine never shows a since line",
                    expected: "nil", got: fineSince ?? "nil")
    }

    private func captureRequest(_ f: Flight) {
        guard f.method == "GET", f.path == "/api/v1/house/problem" else { return }
        let kind = ProblemSubject.Kind(rawValue: f.query["kind"] ?? "") ?? .service
        let name = f.query["name"] ?? "scraper"
        let sub = ProblemSubject(kind: kind, name: name)
        problemSnapshot[f.id] = (sub, states[sub] ?? .broken, olderServer)
    }

    private func detailDict(for sub: ProblemSubject, state override: ProblemState? = nil) -> [String: Any] {
        let st = override ?? states[sub] ?? .broken
        let fixes: [[String: Any]]
        if sub.kind == .service {
            fixes = [["service": sub.name, "label": "Restart \(sub.name)", "detail": "", "recommended": true, "confirm": true]]
        } else {
            fixes = [["action": "backup-weekly-retry", "label": "Retry weekly backup", "detail": "", "recommended": true, "confirm": true]]
        }
        return [
            "kind": sub.kind.rawValue,
            "name": sub.name,
            "state": st.rawValue,
            "title": st == .fine ? "\(sub.name) is fine" : "\(sub.name) needs attention",
            "cause": st == .fine ? "Passing checks." : "Worker stalled.",
            "confidence": "sure",
            "fixes": st == .fine ? [] : fixes,
        ]
    }

    private func autoReply(_ f: Flight) -> NetResult {
        if f.path == "/api/v1/services" {
            return Net.json(["services": [["name": "scraper", "state": "running"], ["name": "library", "state": "running"]]])
        }
        if f.path == "/api/v1/actions" {
            return Net.json(["actions": [["id": "backup-weekly-retry", "label": "Retry weekly backup", "kind": "command", "confirm": true]]])
        }
        if f.path == "/api/v1/jobs" {
            return Net.json(["jobs": []])
        }
        if f.path == "/api/v1/house/problem" {
            let snap = problemSnapshot[f.id]
            if snap?.older ?? olderServer { return Net.text(404, "404 page not found") }
            let kind = ProblemSubject.Kind(rawValue: f.query["kind"] ?? "") ?? .service
            let name = f.query["name"] ?? "scraper"
            let sub = snap?.subject ?? ProblemSubject(kind: kind, name: name)
            let st = snap?.state ?? (states[sub] ?? .broken)
            if f.id > shownAskID[sub, default: 0] {
                shownAskID[sub] = f.id
                shownDetailState[sub] = st
            }
            return Net.json(detailDict(for: sub, state: st))
        }
        if f.method == "POST", f.path.hasSuffix("/restart") {
            let parts = f.path.split(separator: "/").map(String.init)
            let name = parts.count > 3 ? parts[3] : "scraper"
            if name == "library" { return Net.text(502, "docker down") }
            states[ProblemSubject(kind: .service, name: name)] = .fine
            return .success((Data(), 204))
        }
        if f.method == "POST", f.path.hasPrefix("/api/v1/actions/") {
            let id = String(f.path.dropFirst("/api/v1/actions/".count))
            let now = Net.stamp(Date())
            states[ProblemSubject(kind: .backup, name: "weekly")] = .fine
            return Net.json(["id": "j-fix-\(id)", "action": id, "state": "succeeded", "started_at": now, "ended_at": now])
        }
        return Net.text(404, "not here")
    }

    private func perform(_ s: Step) async {
        let sub = Self.subjects[s.a % Self.subjects.count]
        switch Do(rawValue: s.op) {
        case .openProblem:
            let other = Self.subjects[(s.a + 1) % Self.subjects.count]
            let otherBefore = store.entry(for: other)
            let wasFixing = store.isFixing(sub)
            tagCounter += 1
            let tag = "prob-\(tagCounter)"
            let t = Net.$requestTag.withValue(tag) {
                Task { @MainActor in
                    await store.load(sub, manualRefresh: false)
                }
            }
            if !wasFixing { explicitLoadTasks[tag] = t }
            loadTasks.append(t)
            if !wasFixing {
                await net.waitUntil { self.net.flights.contains { $0.tag == tag } }
            } else {
                await net.pump()
            }
            if wasFixing {
                stage.check("problem.reopenPreservesFix", store.isFixing(sub),
                            "Opening a problem again while its fix is running keeps the fix going",
                            expected: "still fixing", got: "stopped")
            }
            stage.check("problem.twoProblemsIndependent", store.entry(for: other) == otherBefore,
                        "Opening one problem does not disturb another problem's state",
                        expected: "unchanged", got: "changed")
            stage.say("opens problem \(sub.name)")

        case .manualRefresh:
            tagCounter += 1
            let tag = "prob-\(tagCounter)"
            let t = Net.$requestTag.withValue(tag) {
                Task { @MainActor in
                    await store.load(sub, manualRefresh: true)
                }
            }
            explicitLoadTasks[tag] = t
            loadTasks.append(t)
            await net.waitUntil { self.net.flights.contains { $0.tag == tag } }
            stage.say("refreshes problem \(sub.name)")

        case .applyFix:
            let fix: ProblemFix = sub.kind == .service
                ? ProblemFix(service: sub.name, label: "Restart \(sub.name)", recommended: true, confirm: true)
                : ProblemFix(action: "backup-weekly-retry", label: "Retry weekly backup", recommended: true, confirm: true)
            let wasFixing = store.isFixing(sub)
            let other = Self.subjects[(s.a + 1) % Self.subjects.count]
            let otherBefore = store.entry(for: other)
            let beforeFlights = Set(net.flights.map(\.id))
            store.applyFix(fix, for: sub)
            if !wasFixing {
                await net.waitUntil { self.net.flights.contains { !beforeFlights.contains($0.id) } }
                stage.check("problem.startsFixing", store.isFixing(sub),
                            "Applying a fix starts working on that problem",
                            expected: "fixing", got: "not fixing")
            } else {
                await net.pump()
            }
            stage.check("problem.twoProblemsIndependent", store.entry(for: other) == otherBefore,
                        "Starting a fix on one problem does not disturb another problem",
                        expected: "unchanged", got: "changed")
            stage.say("applies fix to \(sub.name)")

        case .doubleFix:
            guard store.isFixing(sub) else { return }
            let postsBefore = net.flights.filter { $0.method == "POST" }.count
            let fix = ProblemFix(service: sub.name, label: "Restart \(sub.name)", recommended: true, confirm: true)
            store.applyFix(fix, for: sub)
            await net.pump()
            let postsAfter = net.flights.filter { $0.method == "POST" }.count
            stage.check("problem.doubleStartBlocked", postsAfter == postsBefore,
                        "Starting a fix twice while already working is ignored",
                        expected: "\(postsBefore) POSTs", got: "\(postsAfter) POSTs")
            stage.say("taps fix again while \(sub.name) is still working (ignored)")

        case .deliver:
            await deliverNext(mode: s.a, pickLast: s.b == 1)

        case .serverStateChange:
            let options: [ProblemState] = [.broken, .warning, .fine]
            let newState = options[s.b % options.count]
            states[sub] = newState
            stage.say("\(sub.name) becomes \(newState.rawValue) on server")

        case .followUpCheck:
            runFollowUpStep(outcome: s.a, waitIdx: s.b)

        case .toggleOlderServer:
            if s.a == 0 {
                olderServer.toggle()
                // Changing server capability models pointing Glance at another server (fresh stores)
                for f in net.takeAll() { f.cancel() }
                for t in loadTasks { t.cancel() }
                loadTasks.removeAll()
                services = ServicesStore()
                actions = ActionsStore(recoverPolls: 1, recoverInterval: .zero, followInterval: .zero)
                store = ProblemStore(services: services, actions: actions, initialDelay: .zero, pollInterval: .zero, maxWait: 5.0, staysFine: 0)
                explicitLoadTasks.removeAll()
                problemSnapshot.removeAll()
                shownAskID.removeAll()
                shownDetailState.removeAll()
                net.autoRespond = { [weak self] f in
                    guard let self else { return .failure(CancellationError()) }
                    return self.autoReply(f)
                }
                await services.load()
                await actions.load()
                net.autoRespond = nil
                stage.say(olderServer ? "switches to an older server (404)" : "switches to a server supporting problem details")
            } else {
                missingSubject.toggle()
                stage.say(missingSubject ? "server reports 404 JSON error" : "server restores problem")
            }

        case .none:
            break
        }
    }

    private func deliverNext(mode: Int, pickLast: Bool) async {
        guard let flight = pickLast ? net.takeLast() : net.takeFirst() else { return }

        if flight.path == "/api/v1/house/problem" {
            let snap = problemSnapshot[flight.id]
            let kind = ProblemSubject.Kind(rawValue: flight.query["kind"] ?? "") ?? .service
            let name = flight.query["name"] ?? "scraper"
            let sub = snap?.subject ?? ProblemSubject(kind: kind, name: name)
            let wasFixedPhase: Bool = {
                if case .fixed = store.entry(for: sub).followUp.phase { return true }
                return false
            }()
            let explicitTask = flight.tag.flatMap { explicitLoadTasks.removeValue(forKey: $0) }
            if snap?.older ?? olderServer {
                flight.resume(with: Net.text(404, "404 page not found"))
                if let explicitTask {
                    await explicitTask.value
                    stage.check("problem.plain404Unsupported", store.unsupported && store.entry(for: sub).loadError == nil,
                                "A 404 without a JSON error marks an older server unsupported",
                                expected: "unsupported true, nil error", got: "unsupported=\(store.unsupported)")
                } else {
                    await net.pump()
                }
                stage.say("problem load gets 404 from older server")
                return
            }
            if missingSubject && mode == 4 {
                flight.resume(with: Net.json(["error": "No such service."], code: 404))
                if let explicitTask {
                    await explicitTask.value
                    stage.check("problem.json404NotUnsupported", !store.unsupported && store.entry(for: sub).loadError == "No such service.",
                                "A 404 with a JSON error is not treated as an older server",
                                expected: "unsupported false, No such service.",
                                got: "unsupported=\(store.unsupported), loadError=\(store.entry(for: sub).loadError ?? "nil")")
                } else {
                    await net.pump()
                }
                stage.say("problem load gets 404 JSON error")
                return
            }
            let st = snap?.state ?? (states[sub] ?? .broken)
            let stale = flight.id < shownAskID[sub, default: 0]
            flight.resume(with: Net.json(detailDict(for: sub, state: st)))
            if let explicitTask {
                await explicitTask.value
            } else {
                // Polling check inside applyFix: wait until it finishes (if fine) or schedules next check
                let beforeCount = net.flights.count
                await net.waitUntil { !self.store.isFixing(sub) || self.net.flights.count > beforeCount }
            }
            // Of two that leave in the same moment, as a fix's own look and a tap can, nobody knows the first.
            let byHand = explicitTask != nil && !store.isFixing(sub)
            defer { shownByHand[sub] = byHand }
            if stale, !(byHand && shownByHand[sub] == true) {
                shownDetailState[sub] = store.entry(for: sub).detail?.state
            } else if stale {
                stage.check("problem.staleLoadIgnored", store.entry(for: sub).detail?.state == shownDetailState[sub],
                            "An older problem detail answer never replaces a newer one",
                            expected: "\(shownDetailState[sub]?.rawValue ?? "nil")",
                            got: "\(store.entry(for: sub).detail?.state.rawValue ?? "nil")")
            } else {
                shownAskID[sub] = flight.id
                shownDetailState[sub] = st
                if wasFixedPhase && !store.isFixing(sub) && st != .fine {
                    let stillFixed: Bool = {
                        if case .fixed = store.entry(for: sub).followUp.phase { return true }
                        return false
                    }()
                    stage.check("problem.noticedClearsFixed", !stillFixed,
                                "It must not say Working again once trouble comes back",
                                expected: "not fixed", got: "still fixed")
                }
            }
            stage.say("delivers problem \(sub.name) (\(st.rawValue))\(stale ? " (stale)" : "")")
            return
        }

        if flight.method == "POST", flight.path.hasSuffix("/restart") {
            let parts = flight.path.split(separator: "/").map(String.init)
            let name = parts.count > 3 ? parts[3] : "scraper"
            let sub = ProblemSubject(kind: .service, name: name)
            let existingIDs = Set(net.flights.map(\.id))
            switch mode % 3 {
            case 0:
                states[sub] = .fine
                flight.resume(with: .success((Data(), 204)))
                await settleNewFollowUps(excluding: existingIDs, until: { !self.store.isFixing(sub) || self.net.flights.contains { !existingIDs.contains($0.id) && $0.path == "/api/v1/house/problem" } })
                stage.say("restart \(name) succeeds")
            case 1:
                flight.resume(with: Net.text(502, "Docker not answering"))
                await settleNewFollowUps(excluding: existingIDs, drainProblemQuietly: true, until: { !self.store.isFixing(sub) })
                let isNotFixed: Bool = {
                    if case .notFixed = store.entry(for: sub).followUp.phase { return true }
                    return false
                }()
                stage.check("problem.refusedFixNotFixed", !store.isFixing(sub) && isNotFixed,
                            "A refused fix stops working and says it did not fix it",
                            expected: "notFixed", got: "\(store.entry(for: sub).followUp.phase)")
                stage.say("restart \(name) refused (502)")
            default:
                flight.resume(with: .failure(APIError.transport("The request timed out.", .timedOut)))
                await settleNewFollowUps(excluding: existingIDs, until: { !self.store.isFixing(sub) || self.net.flights.contains { !existingIDs.contains($0.id) && $0.path == "/api/v1/house/problem" } })
                stage.say("restart \(name) answer lost")
            }
            return
        }

        if flight.method == "POST", flight.path.hasPrefix("/api/v1/actions/") {
            let id = String(flight.path.dropFirst("/api/v1/actions/".count))
            let sub = ProblemSubject(kind: .backup, name: "weekly")
            let existingIDs = Set(net.flights.map(\.id))
            if mode % 2 == 0 {
                let now = Net.stamp(Date())
                states[sub] = .fine
                flight.resume(with: Net.json(["id": "j-\(id)", "action": id, "state": "succeeded", "started_at": now, "ended_at": now]))
                await settleNewFollowUps(excluding: existingIDs, until: { !self.store.isFixing(sub) || self.net.flights.contains { !existingIDs.contains($0.id) && $0.path == "/api/v1/house/problem" } })
                stage.say("fix action \(id) succeeds")
            } else {
                flight.resume(with: Net.text(502, "host agent unreachable"))
                await settleNewFollowUps(excluding: existingIDs, drainProblemQuietly: true, until: { !self.store.isFixing(sub) })
                let isNotFixed: Bool = {
                    if case .notFixed = store.entry(for: sub).followUp.phase { return true }
                    return false
                }()
                stage.check("problem.refusedFixNotFixed", !store.isFixing(sub) && isNotFixed,
                            "A refused fix action stops working and reports notFixed",
                            expected: "notFixed", got: "\(store.entry(for: sub).followUp.phase)")
                stage.say("fix action \(id) refused")
            }
            return
        }

        flight.resume(with: autoReply(flight))
        await net.pump()
    }

    private func settleNewFollowUps(excluding existingIDs: Set<Int>, drainProblemQuietly: Bool = false, until done: () -> Bool) async {
        let deadline = ContinuousClock.now + .milliseconds(30)
        var quietRounds = 0
        while ContinuousClock.now < deadline {
            var didWork = false
            for f in net.flights where !existingIDs.contains(f.id) && !f.isSettled {
                if drainProblemQuietly || f.path != "/api/v1/house/problem" || !done() {
                    f.resume(with: autoReply(f))
                    didWork = true
                }
            }
            net.prune()
            if done() && !didWork {
                quietRounds += 1
                if quietRounds >= 3 { break }
            } else {
                quietRounds = 0
            }
            await Task.yield()
            try? await Task.sleep(for: .microseconds(100))
        }
    }

    private func runFollowUpStep(outcome: Int, waitIdx: Int) {
        let fix = ProblemFix(service: "scraper", label: "Restart scraper", recommended: true, confirm: true)
        if !followUp.isWorking || followUpEnded {
            followUp = FixFollowUp()
            followUp.start(fix)
            followUp.fixTriggered(succeeded: true, uncertain: false, error: nil)
            followUpStart = stage.seconds
            fineSinceSim = nil
            followUpEnded = false
            stage.say("starts 15s follow-up watch")
            return
        }

        let deltas: [TimeInterval] = [3, 5, 10, 15, 45]
        let delta = deltas[waitIdx % deltas.count]
        stage.pass(delta)
        let elapsed = stage.seconds - followUpStart

        switch outcome % 4 {
        case 0:
            // Fine
            let since = fineSinceSim ?? elapsed
            fineSinceSim = since
            let continuousFine = elapsed - since
            let decision = followUp.receiveCheck(.success(ProblemDetail(state: .fine)), elapsed: elapsed, maxWait: 90, staysFine: 15)
            if continuousFine < 15 {
                stage.check("problem.noPrematureFixed", decision != .doneFixed && followUp.phase != .fixed(fix),
                            "Working again is only shown after 15 seconds without trouble",
                            expected: "continueWaiting before 15s", got: "\(decision)")
            } else {
                stage.check("problem.fixedAfter15s", decision == .doneFixed && followUp.phase == .fixed(fix) && !followUp.isWorking,
                            "After 15 seconds without trouble, it shows Working again",
                            expected: "doneFixed", got: "\(decision)")
                followUpEnded = true
            }
            stage.say("follow-up check at +\(Int(elapsed))s: fine (continuous \(Int(continuousFine))s)")

        case 1:
            // Broken
            let hadFine = fineSinceSim != nil
            fineSinceSim = nil
            let decision = followUp.receiveCheck(.success(ProblemDetail(state: .broken)), elapsed: elapsed, maxWait: 90, staysFine: 15)
            if elapsed < 90 {
                stage.check("problem.troubleResetsTimer", decision == .continueWaiting,
                            "Trouble coming back resets the 15-second watch",
                            expected: "continueWaiting", got: "\(decision)")
            } else {
                stage.check("problem.notFixedAfterWait", decision == .doneNotFixed,
                            "If trouble persists past maxWait, follow-up reports not fixed",
                            expected: "doneNotFixed", got: "\(decision)")
                followUpEnded = true
            }
            stage.say("follow-up check at +\(Int(elapsed))s: broken\(hadFine ? " (reset 15s timer)" : "")")

        case 2:
            // Warning (gets maxWait * 2 = 180s)
            fineSinceSim = nil
            let decision = followUp.receiveCheck(.success(ProblemDetail(state: .warning)), elapsed: elapsed, maxWait: 90, staysFine: 15)
            if elapsed >= 90 && elapsed < 180 {
                stage.check("problem.warningGetsDoubleWait", decision == .continueWaiting,
                            "A service still starting gets twice the usual wait before giving up",
                            expected: "continueWaiting", got: "\(decision)")
            } else if elapsed >= 180 {
                followUpEnded = true
            }
            stage.say("follow-up check at +\(Int(elapsed))s: warning")

        default:
            // Transient error
            let decision = followUp.receiveCheck(.failure(APIError.transport("timed out", .timedOut)), elapsed: elapsed, maxWait: 90, staysFine: 15)
            if elapsed >= 90 { followUpEnded = true }
            _ = decision
            stage.say("follow-up check at +\(Int(elapsed))s: timeout")
        }
    }
}
