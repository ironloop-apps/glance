import Foundation
@testable import Glance

/// AI and background work: switches turned on and off quickly, refused switches, stale reloads,
/// lost answers, and older servers.
@MainActor
final class AIAndBackgroundArea: Area {
    static let title = "AI and background work"

    // 0: normal server, 1: older server (404 on background & bookpool)
    static let setup = [2]

    enum Do: Int, CaseIterable {
        case loadAll, moveAccount, toggleAccount, setBGMode, toggleBGKind, setBGFirst,
             togglePool, deliver, toggleOlderServer
    }

    static let ops: [Op] = Do.allCases.map { d in
        switch d {
        case .loadAll: Op(name: "loadAll", weight: 12, a: 3, kind: "load")
        case .moveAccount: Op(name: "moveAccount", weight: 14, a: 4, b: 5, kind: "order")
        case .toggleAccount: Op(name: "toggleAccount", weight: 16, a: 4, kind: "account")
        case .setBGMode: Op(name: "setBGMode", weight: 12, a: 4, kind: "bgMode")
        case .toggleBGKind: Op(name: "toggleBGKind", weight: 20, a: 4, kind: "bgToggle", choosesFirst: true)
        case .setBGFirst: Op(name: "setBGFirst", weight: 8, a: 4, kind: "bgFirst")
        case .togglePool: Op(name: "togglePool", weight: 10, kind: "pool")
        case .deliver: Op(name: "deliver", weight: 28, a: 4, b: 2, kind: "deliver")
        case .toggleOlderServer: Op(name: "toggleOlderServer", weight: 4, kind: "older")
        }
    }

    private var net = Net()
    private var ai: AIStore!
    private var bg: BackgroundStore!
    private var pool: BookPoolStore!
    private var stage: Stage!

    // Server state
    private static let accounts = ["gemini/pro", "gemini/trial", "claude/plan", "gemini/pro-claude"]
    private static let accountsOn = ["gemini/pro": true, "gemini/trial": false, "claude/plan": true, "gemini/pro-claude": true]
    private var serverOrder = accounts
    private var serverAccounts = accountsOn
    private var serverBGMode = "even"
    private var serverBGWork: [String: Bool] = ["recaps": true, "second": true, "spoilers": true, "timeline": false]
    private var serverBGFirst = ""
    private var serverPoolOn = false
    private var olderServer = false
    private var serverRevision = 0

    // Truth tracking
    private var loadTasks: [Task<Void, Never>] = []
    private var explicitLoadTasks: [String: Task<Void, Never>] = [:]
    private var tagCounter = 0
    private var aiSnapshots: [Int: (dict: [String: Any], order: [String], accounts: [String: Bool], confirmations: Int)] = [:]
    private var bgSnapshots: [Int: (dict: [String: Any], older: Bool, mode: String, first: String, work: [String: Bool], confirmations: Int)] = [:]
    private var poolSnapshots: [Int: (dict: [String: Any], older: Bool, on: Bool, changes: Int)] = [:]
    private var aiConfirmations = 0
    private var bgConfirmations = 0
    private var aiShownFlightID = 0
    private var bgShownFlightID = 0
    private var expectedAIOrder = accounts
    private var expectedAIAccounts = accountsOn
    private var expectedBGState: (mode: String, first: String, work: [String: Bool])? = (
        "even", "", ["recaps": true, "second": true, "spoilers": true, "timeline": false]
    )
    private var poolChanges = 0
    /// The newest pool request answered so far: an older one shows nothing any more.
    private var poolShownFlightID = 0
    private var expectedFinalBGWork: [String: Bool] = [:]
    private var expectedFinalBGMode = "even"
    private var expectedFinalBGFirst = ""
    private var expectedFinalPool: Bool? = false

    init() {}

    func cleanup() {
        for t in loadTasks { t.cancel() }
        loadTasks.removeAll()
        net.uninstall()
    }

    private func aiDict() -> [String: Any] {
        let answers = serverOrder.first { serverAccounts[$0] == true }
        return [
            "provider": "gemini",
            "choices": [
                ["id": "gemini", "label": "Gemini", "available": true, "model": "flash", "detail": "", "today": 2, "quota": []],
                ["id": "claude", "label": "Claude", "available": true, "model": "strong", "detail": "", "today": 0, "quota": []],
            ],
            "order": serverOrder.map { key -> [String: Any] in
                ["key": key, "label": key, "signedIn": true, "on": serverAccounts[key] ?? true, "inUse": key == answers, "quota": []]
            },
        ]
    }

    private func matches(_ order: [String], _ on: [String: Bool]) -> Bool {
        ai.status?.order?.map(\.id) == order && ai.status?.order?.allSatisfy { $0.on == on[$0.id] } == true
    }

    private var shown: String { ai.status?.order?.map { "\($0.id)=\($0.on)" }.joined(separator: " ") ?? "nil" }

    private func bgDict() -> [String: Any] {
        let names = [("recaps", "Recaps"), ("second", "Second"), ("spoilers", "Spoilers"), ("timeline", "Timeline")]
        let work = names.map { id, name -> [String: Any] in
            [
                "id": id,
                "name": name,
                "on": serverBGWork[id] ?? false,
                "first": serverBGFirst == id,
                "canLead": true,
            ]
        }
        return [
            "mode": serverBGMode,
            "line": "Active",
            "modes": [
                ["id": "off", "name": "Off"],
                ["id": "easy", "name": "Easy"],
                ["id": "even", "name": "Even"],
                ["id": "wild", "name": "Wild"],
            ],
            "work": work,
        ]
    }

    private func poolDict() -> [String: Any] {
        ["on": serverPoolOn, "count": 9412, "line": serverPoolOn ? "9,412 novels to choose from" : "Off, 9,412 novels kept"]
    }

    func play(_ s: Situation, on stage: Stage) async {
        self.stage = stage
        stage.begin(seed: 409)
        net.install(baseURL: "https://ai-\(stage.nextUUID().uuidString).example.com")
        net.onRequest = { [weak self] f in self?.captureRequest(f) }
        ai = AIStore()
        bg = BackgroundStore()
        pool = BookPoolStore()

        serverOrder = Self.accounts
        serverAccounts = Self.accountsOn
        serverBGMode = "even"
        serverBGWork = ["recaps": true, "second": true, "spoilers": true, "timeline": false]
        serverBGFirst = ""
        serverPoolOn = false
        olderServer = s.setup[0] == 1
        serverRevision = 1
        explicitLoadTasks = [:]
        aiSnapshots = [:]
        bgSnapshots = [:]
        poolSnapshots = [:]
        aiConfirmations = 0
        bgConfirmations = 0
        aiShownFlightID = 0
        bgShownFlightID = 0
        expectedAIOrder = serverOrder
        expectedAIAccounts = serverAccounts
        expectedBGState = (serverBGMode, serverBGFirst, serverBGWork)
        poolChanges = 0
        poolShownFlightID = 0

        net.autoRespond = { [weak self] f in
            guard let self else { return .failure(CancellationError()) }
            return self.autoReply(f)
        }
        await ai.load()
        await bg.load()
        await pool.load()
        net.autoRespond = nil

        stage.say("AI & Background loaded\(olderServer ? " (older server)" : "")")
        for (i, step) in s.steps.enumerated() {
            stage.step = i
            stage.pass(2)
            await perform(step)
        }
        stage.step = s.steps.count
    }

    /// A change the server refused leaves its reason on the page, unless a newer one took its place
    /// or things are as asked for all the same, as after off, refused, and on again.
    private func checkReason(_ flight: Flight, _ what: String) {
        let key = "\(flight.body["provider"] as? String ?? "")/\(flight.body["account"] as? String ?? "")"
        let told = what == "order"
            ? ai.orderRefusal != nil || ai.newOrder != nil || flight.body["order"] as? [String] == serverOrder
            : ai.refusals[key] != nil || ai.turning[key] != nil || flight.body["on"] as? Bool == serverAccounts[key]
        stage.check("ai.refusalSaysWhy", told, "A change of the AI accounts that was refused says why",
                    expected: "a reason", got: "none")
    }

    func finish() async {
        // Record what un-refused switches wanted? No, settle everything through server cleanly,
        // then check UI state matches server state when not olderServer.
        net.autoRespond = { [weak self] f in
            guard let self else { return .failure(CancellationError()) }
            return self.autoReply(f)
        }
        for f in net.takeAll() {
            f.resume(with: autoReply(f))
        }
        for _ in 0..<30 {
            await net.pump(rounds: 4)
            let bgBusy = bg.changingMode || bg.changingFirst || (bg.work?.work.contains { bg.isChanging($0) } ?? false)
            if !ai.isChanging && !bgBusy && !pool.isChanging && net.flights.isEmpty { break }
        }
        for t in loadTasks { await t.value }
        loadTasks.removeAll()
        await ai.load()
        await bg.load()
        await pool.load()
        net.autoRespond = nil
        expectedFinalBGWork = serverBGWork
        expectedFinalBGMode = serverBGMode
        expectedFinalBGFirst = serverBGFirst
        expectedFinalPool = olderServer ? nil : serverPoolOn
    }

    func checkEnd() {
        stage.check("ai.settled", !ai.isChanging && ai.newOrder == nil && ai.turning.isEmpty,
                    "Once all answers arrive, no AI switch remains in flight",
                    expected: "idle", got: "order=\(ai.newOrder ?? []) turning=\(ai.turning)")
        stage.check("ai.matchesServer", matches(serverOrder, serverAccounts) && ai.accounts.map(\.id) == serverOrder,
                    "The AI accounts, their order and their switches match the server once settled",
                    expected: "\(serverOrder) \(serverAccounts)", got: shown)
        stage.check("bg.settled", !bg.changingMode && !bg.changingFirst && !(bg.work?.work.contains { bg.isChanging($0) } ?? false),
                    "Once all answers arrive, no background switch remains in flight",
                    expected: "idle", got: "still changing")
        stage.check("pool.settled", !pool.isChanging,
                    "Once all answers arrive, book pool switch is idle",
                    expected: "false", got: "true")

        if olderServer {
            stage.check("bg.olderServer", bg.unsupported && bg.work == nil && bg.loadError == nil,
                        "An older server shows no background work and no error",
                        expected: "unsupported, nil work, nil error", got: "unsupported=\(bg.unsupported)")
            stage.check("pool.olderServer", pool.pool == nil,
                        "An older server has no book pool row",
                        expected: "nil", got: "present")
        } else {
            stage.check("bg.matchesServer", bg.mode == expectedFinalBGMode && bg.first == expectedFinalBGFirst,
                        "Background mode and first choice match the server once settled",
                        expected: "\(expectedFinalBGMode)/\(expectedFinalBGFirst)", got: "\(bg.mode)/\(bg.first)")
            for kind in bg.work?.work ?? [] {
                stage.check("bg.kindMatchesServer", bg.isOn(kind) == (expectedFinalBGWork[kind.id] ?? kind.on),
                            "Background switches match the server once settled",
                            expected: "\(kind.id)=\(expectedFinalBGWork[kind.id] ?? false)", got: "\(bg.isOn(kind))")
            }
            stage.check("pool.matchesServer", pool.isOn == expectedFinalPool,
                        "Book pool switch matches the server once settled",
                        expected: "\(String(describing: expectedFinalPool))", got: "\(pool.isOn)")
        }
    }

    /// What the server makes of a change to the accounts. One switch it never turns.
    private func apply(_ f: Flight) -> Bool {
        if f.path == "/api/v1/ai/order" {
            serverOrder = f.body["order"] as? [String] ?? serverOrder
        } else {
            let key = "\(f.body["provider"] as? String ?? "")/\(f.body["account"] as? String ?? "")"
            if key == "claude/plan" { return false }
            serverAccounts[key] = f.body["on"] as? Bool ?? true
        }
        serverRevision += 1
        return true
    }

    private func confirm() {
        aiConfirmations += 1
        expectedAIOrder = serverOrder
        expectedAIAccounts = serverAccounts
    }

    private func captureRequest(_ f: Flight) {
        guard f.method == "GET" else { return }
        if f.path == "/api/v1/ai" {
            aiSnapshots[f.id] = (aiDict(), serverOrder, serverAccounts, aiConfirmations)
        } else if f.path == "/api/v1/ai/background" {
            bgSnapshots[f.id] = (bgDict(), olderServer, serverBGMode, serverBGFirst, serverBGWork, bgConfirmations)
        } else if f.path == "/api/v1/bookpool" {
            poolSnapshots[f.id] = (poolDict(), olderServer, serverPoolOn, poolChanges)
        }
    }

    private func autoReply(_ f: Flight) -> NetResult {
        if f.path == "/api/v1/ai" {
            if f.method == "GET", let snap = aiSnapshots[f.id] {
                if snap.confirmations == aiConfirmations, f.id > aiShownFlightID {
                    aiShownFlightID = f.id
                    expectedAIOrder = snap.order
                    expectedAIAccounts = snap.accounts
                }
                return Net.json(snap.dict)
            }
            return Net.json(aiDict())
        }
        if f.method == "POST", f.path == "/api/v1/ai/order" || f.path == "/api/v1/ai/account" {
            guard apply(f) else { return Net.json(["error": "Couldn't save that."], code: 500) }
            confirm()
            return Net.json(aiDict())
        }
        if f.path == "/api/v1/ai/background" {
            if f.method == "GET", let snap = bgSnapshots[f.id] {
                if snap.older {
                    expectedBGState = nil
                    return Net.text(404, "404 page not found")
                }
                if snap.confirmations == bgConfirmations, f.id > bgShownFlightID {
                    bgShownFlightID = f.id
                    expectedBGState = (snap.mode, snap.first, snap.work)
                }
                return Net.json(snap.dict)
            }
            if olderServer {
                expectedBGState = nil
                return Net.text(404, "404 page not found")
            }
            if f.method == "POST" {
                if f.body["work"] as? String == "timeline" {
                    return Net.json(["error": "the book server is not answering"], code: 502)
                }
                applyBGChange(f.body)
                serverRevision += 1
                bgConfirmations += 1
                expectedBGState = (serverBGMode, serverBGFirst, serverBGWork)
            }
            return Net.json(bgDict())
        }
        if f.path == "/api/v1/bookpool" {
            if f.method == "GET", let snap = poolSnapshots[f.id] {
                if snap.older { return Net.text(404, "404 page not found") }
                return Net.json(snap.dict)
            }
            if olderServer { return Net.text(404, "404 page not found") }
            if f.method == "POST", let on = f.body["on"] as? Bool {
                serverPoolOn = on
                serverRevision += 1
            }
            return Net.json(poolDict())
        }
        return Net.text(404, "not here")
    }

    private func applyBGChange(_ body: [String: Any]) {
        if let m = body["mode"] as? String { serverBGMode = m }
        if let w = body["work"] as? String, let on = body["on"] as? Bool { serverBGWork[w] = on }
        if let first = body["first"] as? String { serverBGFirst = first }
    }

    private func perform(_ s: Step) async {
        switch Do(rawValue: s.op) {
        case .loadAll:
            tagCounter += 1
            let tag = "aibg-\(tagCounter)"
            let choice = s.a % 3
            let t = Net.$requestTag.withValue(tag) {
                Task { @MainActor in
                    switch choice {
                    case 0: _ = await ai.load()
                    case 1: _ = await bg.load()
                    default: _ = await pool.load()
                    }
                }
            }
            explicitLoadTasks[tag] = t
            loadTasks.append(t)
            await net.waitUntil { self.net.flights.contains { $0.tag == tag } }
            stage.say("starts reload of \(choice == 0 ? "AI" : choice == 1 ? "background" : "book pool")")

        case .moveAccount:
            let list = ai.accounts.map(\.id)
            guard !list.isEmpty else { return }
            let from = s.a % list.count, to = s.b % (list.count + 1)
            var want = list
            want.insert(want.remove(at: from), at: to > from ? to - 1 : to)
            ai.move(from: [from], to: to)
            stage.check("ai.orderMovesAtOnce", ai.accounts.map(\.id) == want,
                        "Dragging an AI account moves it at once",
                        expected: "\(want)", got: "\(ai.accounts.map(\.id))")
            await net.pump(rounds: 1)
            stage.say("moves AI account \(from) to \(to)")

        case .toggleAccount:
            let list = ai.accounts
            guard !list.isEmpty else { return }
            let account = list[s.a % list.count]
            let on = !ai.isOn(account)
            ai.turn(account, on: on)
            stage.check("ai.switchOptimisticAccount", ai.isOn(account) == on,
                        "Turning an AI account switch moves the switch at once",
                        expected: "\(on)", got: "\(ai.isOn(account))")
            await net.pump(rounds: 1)
            stage.say("toggles AI account \(account.id) to \(on)")

        case .setBGMode:
            guard !olderServer else { return }
            let modes = ["off", "easy", "even", "wild"]
            let m = modes[s.a % modes.count]
            bg.setMode(m, lasting: m == "wild" ? "1h" : nil)
            await net.pump(rounds: 1)
            stage.check("bg.optimisticImmediate", bg.mode == m,
                        "Changing background mode shows at once",
                        expected: m, got: bg.mode)
            stage.say("sets background mode to \(m)")

        case .toggleBGKind:
            guard let work = bg.work?.work, !work.isEmpty else { return }
            let kind = work[s.a % work.count]
            let target = !bg.isOn(kind)
            bg.turn(kind, on: target)
            await net.pump(rounds: 1)
            stage.check("bg.optimisticImmediate", bg.isOn(kind) == target,
                        "Turning a background switch moves it at once",
                        expected: "\(target)", got: "\(bg.isOn(kind))")
            stage.say("toggles background \(kind.id) to \(target)")

        case .setBGFirst:
            guard !olderServer else { return }
            let firsts = ["", "recaps", "second", "spoilers"]
            let first = firsts[s.a % firsts.count]
            bg.putFirst(first)
            await net.pump(rounds: 1)
            stage.check("bg.optimisticImmediate", bg.first == first,
                        "Choosing which background work goes first shows at once",
                        expected: first, got: bg.first)
            stage.say("puts \(first.isEmpty ? "none" : first) first")

        case .togglePool:
            guard !olderServer, !pool.isChanging, pool.pool != nil else { return }
            let target = !pool.isOn
            poolChanges += 1
            pool.turn(on: target)
            await net.waitUntil { self.net.flights.contains { $0.method == "POST" && $0.path == "/api/v1/bookpool" } }
            stage.check("pool.optimisticImmediate", pool.isOn == target,
                        "Turning the book pool switch moves it at once",
                        expected: "\(target)", got: "\(pool.isOn)")
            stage.say("toggles book pool to \(target)")

        case .deliver:
            await deliverNext(mode: s.a, pickLast: s.b == 1)

        case .toggleOlderServer:
            olderServer.toggle()
            stage.say(olderServer ? "server becomes older (404)" : "server supports background & pool")

        case .none:
            break
        }
    }

    private func deliverNext(mode: Int, pickLast: Bool) async {
        guard let flight = pickLast ? net.takeLast() : net.takeFirst() else { return }

        if flight.method == "GET", flight.path == "/api/v1/ai" {
            let snap = aiSnapshots[flight.id]
            let stale = (snap.map { $0.confirmations < aiConfirmations } ?? false) || flight.id < aiShownFlightID
            let explicitTask = flight.tag.flatMap { explicitLoadTasks.removeValue(forKey: $0) }
            if mode == 3 {
                flight.resume(with: .failure(APIError.transport("The request timed out.", .timedOut)))
                if let explicitTask { await explicitTask.value } else { await net.pump() }
                stage.say("AI load times out")
            } else {
                let payload = snap?.dict ?? aiDict()
                flight.resume(with: Net.json(payload))
                if let explicitTask { await explicitTask.value } else { await net.pump() }
                if stale {
                    stage.check("ai.staleLoadIgnored", matches(expectedAIOrder, expectedAIAccounts),
                                "An AI reload asked before a newer answer never overwrites the newer state",
                                expected: "\(expectedAIOrder) \(expectedAIAccounts)", got: shown)
                } else {
                    aiShownFlightID = flight.id
                    expectedAIOrder = snap?.order ?? serverOrder
                    expectedAIAccounts = snap?.accounts ?? serverAccounts
                }
                stage.say("delivers AI status\(stale ? " (stale)" : "")")
            }
            return
        }

        if flight.method == "POST", flight.path == "/api/v1/ai/order" || flight.path == "/api/v1/ai/account" {
            let existingIDs = Set(net.flights.map(\.id))
            let what = flight.path == "/api/v1/ai/order" ? "order" : "switch"
            let refused = ai.refused, switched = ai.switched
            func settled() -> Bool { ai.refused + ai.switched > refused + switched }
            if mode == 1 || mode != 2 && !apply(flight) {
                flight.resume(with: Net.json(["error": "Couldn't save that."], code: 500))
                await settleNewFollowUps(excluding: existingIDs, until: settled)
                checkReason(flight, what)
                stage.say("AI \(what) refused")
            } else if mode == 2 {
                let made = flight.id.isMultiple(of: 2) && apply(flight) // the answer is lost either way
                flight.resume(with: .failure(APIError.transport("The connection dropped.", .networkConnectionLost)))
                await settleNewFollowUps(excluding: existingIDs, until: settled)
                stage.say("AI \(what) answer lost, \(made ? "made" : "not made")")
            } else {
                confirm()
                flight.resume(with: Net.json(aiDict()))
                await net.waitUntil(settled)
                stage.check("ai.changeShows", matches(serverOrder, serverAccounts),
                            "A confirmed change of the AI accounts shows what the server answered",
                            expected: "\(serverOrder) \(serverAccounts)", got: shown)
                stage.say("AI \(what) confirmed")
            }
            return
        }

        if flight.method == "GET", flight.path == "/api/v1/ai/background" {
            let snap = bgSnapshots[flight.id]
            let isOlder = snap?.older ?? olderServer
            let stale = (snap.map { $0.confirmations < bgConfirmations } ?? false) || flight.id < bgShownFlightID
            let explicitTask = flight.tag.flatMap { explicitLoadTasks.removeValue(forKey: $0) }
            if isOlder {
                flight.resume(with: Net.text(404, "404 page not found"))
                if let explicitTask { await explicitTask.value } else { await net.pump() }
                expectedBGState = nil
                if olderServer, (snap?.confirmations ?? bgConfirmations) == bgConfirmations {
                    stage.check("bg.olderServer", bg.unsupported && bg.work == nil && bg.loadError == nil,
                                "An older server shows no background work and no error",
                                expected: "unsupported, nil work, nil error", got: "unsupported=\(bg.unsupported)")
                }
                stage.say("background load gets 404 from older server")
            } else if mode == 3 {
                flight.resume(with: .failure(APIError.transport("The request timed out.", .timedOut)))
                if let explicitTask { await explicitTask.value } else { await net.pump() }
                stage.say("background load times out")
            } else {
                let payload = snap?.dict ?? bgDict()
                flight.resume(with: Net.json(payload))
                if let explicitTask { await explicitTask.value } else { await net.pump() }
                if stale {
                    if let expected = expectedBGState, let got = bg.work {
                        let workMatches = got.work.allSatisfy { $0.on == (expected.work[$0.id] ?? $0.on) }
                        stage.check("bg.staleLoadIgnored",
                                    got.mode == expected.mode && got.first == expected.first && workMatches,
                                    "A background reload asked before a newer answer never overwrites the newer state",
                                    expected: "\(expected.mode)/\(expected.first)", got: "\(got.mode)/\(got.first)")
                    }
                } else {
                    bgShownFlightID = flight.id
                    expectedBGState = (
                        snap?.mode ?? serverBGMode,
                        snap?.first ?? serverBGFirst,
                        snap?.work ?? serverBGWork
                    )
                }
                stage.say("delivers background work\(stale ? " (stale)" : "")")
            }
            return
        }

        if flight.method == "POST", flight.path == "/api/v1/ai/background" {
            if olderServer {
                flight.resume(with: Net.text(404, "404 page not found"))
                await net.pump()
                stage.say("background change gets 404 from older server")
                return
            }
            let workID = flight.body["work"] as? String
            let existingIDs = Set(net.flights.map(\.id))
            func bgSettled() -> Bool {
                if let workID, let kind = self.bg.work?.work.first(where: { $0.id == workID }) {
                    return !self.bg.isChanging(kind)
                }
                return !self.bg.changingMode && !self.bg.changingFirst
            }
            if workID == "timeline" || mode == 1 {
                flight.resume(with: Net.json(["error": "the book server is not answering"], code: 502))
                await settleNewFollowUps(excluding: existingIDs, until: bgSettled)
                if let workID, let kind = bg.work?.work.first(where: { $0.id == workID }), !bg.isChanging(kind) {
                    stage.check("bg.refusedReverts", bg.isOn(kind) == (serverBGWork[workID] ?? false),
                                "A refused background switch goes back to what the server says",
                                expected: "\(serverBGWork[workID] ?? false)", got: "\(bg.isOn(kind))")
                }
                stage.say("background change refused")
            } else if mode == 2 {
                // Lost answer after server applied the change!
                applyBGChange(flight.body)
                serverRevision += 1
                flight.resume(with: .failure(APIError.transport("The connection was lost.", .networkConnectionLost)))
                await settleNewFollowUps(excluding: existingIDs, until: bgSettled)
                stage.check("bg.lostAnswerReconciles", bg.unsure.isEmpty,
                            "When a lost background change actually happened on the server, reloading clears unsure",
                            expected: "unsure empty", got: "\(bg.unsure)")
                stage.say("background change answer lost (reconciled on load)")
            } else {
                applyBGChange(flight.body)
                serverRevision += 1
                bgConfirmations += 1
                expectedBGState = (serverBGMode, serverBGFirst, serverBGWork)
                flight.resume(with: Net.json(bgDict()))
                await net.waitUntil { bgSettled() }
                stage.say("background change confirmed")
            }
            return
        }

        if flight.method == "GET", flight.path == "/api/v1/bookpool" {
            let snap = poolSnapshots[flight.id]
            let isOlder = snap?.older ?? olderServer
            let stale = flight.id < poolShownFlightID || snap.map { $0.changes < poolChanges } ?? false
            if !stale { poolShownFlightID = flight.id }
            let beforePool = pool.pool
            let explicitTask = flight.tag.flatMap { explicitLoadTasks.removeValue(forKey: $0) }
            if isOlder {
                flight.resume(with: Net.text(404, "404 page not found"))
                if let explicitTask { await explicitTask.value } else { await net.pump() }
                if olderServer, !stale, !pool.isChanging {
                    stage.check("pool.olderServer", pool.pool == nil,
                                "An older server has no book pool row",
                                expected: "nil", got: "present")
                }
                stage.say("book pool load gets 404 from older server")
            } else {
                let payload = snap?.dict ?? poolDict()
                flight.resume(with: Net.json(payload))
                if let explicitTask { await explicitTask.value } else { await net.pump() }
                if stale {
                    stage.check("pool.staleLoadIgnored", pool.pool == beforePool,
                                "A book pool reload started before a confirmed change never overwrites the newer state",
                                expected: "\(String(describing: beforePool))", got: "\(String(describing: pool.pool))")
                }
                stage.say("delivers book pool")
            }
            return
        }

        if flight.method == "POST", flight.path == "/api/v1/bookpool" {
            let existingIDs = Set(net.flights.map(\.id))
            if olderServer {
                flight.resume(with: Net.text(404, "404 page not found"))
                await settleNewFollowUps(excluding: existingIDs, until: { !self.pool.isChanging })
                if !pool.isChanging { poolChanges += 1 }
                return
            }
            if mode == 1 {
                flight.resume(with: Net.json(["error": "the collecting machine is not answering"], code: 502))
                await settleNewFollowUps(excluding: existingIDs, until: { !self.pool.isChanging })
                if !pool.isChanging { poolChanges += 1 }
                stage.check("pool.refusedReverts", pool.isOn == serverPoolOn && pool.refusal != nil,
                            "A refused book pool switch goes back and says why",
                            expected: "\(serverPoolOn) with refusal", got: "isOn=\(pool.isOn)")
                stage.say("book pool refused")
            } else if mode == 2 {
                if let on = flight.body["on"] as? Bool { serverPoolOn = on }
                serverRevision += 1
                flight.resume(with: .failure(APIError.transport("The request timed out.", .timedOut)))
                await settleNewFollowUps(excluding: existingIDs, until: { !self.pool.isChanging })
                if !pool.isChanging { poolChanges += 1 }
                stage.check("pool.lostAnswerReconciles", pool.isOn == serverPoolOn && pool.refusal == nil,
                            "When a lost book pool switch actually succeeded, reloading clears the refusal",
                            expected: "\(serverPoolOn), nil refusal", got: "isOn=\(pool.isOn) refusal=\(pool.refusal ?? "nil")")
                stage.say("book pool answer lost (reconciled)")
            } else {
                if let on = flight.body["on"] as? Bool { serverPoolOn = on }
                serverRevision += 1
                flight.resume(with: Net.json(poolDict()))
                await net.waitUntil { !self.pool.isChanging }
                if !pool.isChanging { poolChanges += 1 }
                stage.say("book pool confirmed \(serverPoolOn)")
            }
            return
        }

        flight.resume(with: Net.text(404, "not here"))
        await net.pump()
    }

    private func settleNewFollowUps(excluding existingIDs: Set<Int>, until done: () -> Bool) async {
        var turns = 0
        while !done(), turns < 300 {
            turns += 1
            for f in net.flights where !existingIDs.contains(f.id) && !f.isSettled {
                f.resume(with: autoReply(f))
            }
            net.prune()
            await Task.yield()
            try? await Task.sleep(for: .microseconds(100))
        }
    }
}
