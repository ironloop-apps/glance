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
        case loadAll, switchProvider, toggleAccount, setBGMode, toggleBGKind, setBGFirst,
             togglePool, deliver, toggleOlderServer
    }

    static let ops: [Op] = Do.allCases.map { d in
        switch d {
        case .loadAll: Op(name: "loadAll", weight: 12, a: 3, kind: "load")
        case .switchProvider: Op(name: "switchProvider", weight: 12, a: 3, kind: "provider")
        case .toggleAccount: Op(name: "toggleAccount", weight: 16, a: 3, kind: "account")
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
    private var serverProvider = "local"
    private var serverAccounts: [String: Bool] = ["pro": true, "trial": false, "personal": true]
    private var serverBGMode = "even"
    private var serverBGWork: [String: Bool] = ["recaps": true, "second": true, "spoilers": true, "timeline": false]
    private var serverBGFirst = ""
    private var serverPoolOn = false
    private var olderServer = false
    private var serverRevision = 0

    // Truth tracking
    private var loadTasks: [Task<Void, Never>] = []
    private var completedLoads = 0
    private var flightServerRevision: [Int: Int] = [:]
    private var flightAISnapshot: [Int: [String: Any]] = [:]
    private var flightBGSnapshot: [Int: [String: Any]] = [:]
    private var flightPoolSnapshot: [Int: [String: Any]] = [:]
    private var latestConfirmedBGRevision = 0
    private var latestConfirmedAIRevision = 0
    private var latestConfirmedPoolRevision = 0
    private var poolChangeSeq = 0
    private var flightPoolChangeSeq: [Int: Int] = [:]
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
        [
            "provider": serverProvider,
            "choices": [
                ["id": "local", "label": "Local", "available": true, "model": "small", "detail": "", "today": 1, "quota": []],
                [
                    "id": "gemini",
                    "label": "Gemini",
                    "available": true,
                    "model": "flash",
                    "detail": "",
                    "today": 2,
                    "quota": [],
                    "accounts": [
                        ["id": "pro", "label": "Gemini Pro", "signedIn": true, "on": serverAccounts["pro"] ?? true, "inUse": true],
                        ["id": "trial", "label": "Gemini trial", "signedIn": true, "on": serverAccounts["trial"] ?? false, "inUse": false],
                    ],
                ],
                [
                    "id": "claude",
                    "label": "Claude",
                    "available": true,
                    "model": "strong",
                    "detail": "",
                    "today": 0,
                    "quota": [],
                    "accounts": [
                        ["id": "personal", "label": "Claude Personal", "signedIn": true, "on": serverAccounts["personal"] ?? true, "inUse": false],
                    ],
                ],
            ],
        ]
    }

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
        ai = AIStore(confirmTimeout: 0, serverTimeout: 0, pollInterval: .zero)
        bg = BackgroundStore()
        pool = BookPoolStore()

        serverProvider = "local"
        serverAccounts = ["pro": true, "trial": false, "personal": true]
        serverBGMode = "even"
        serverBGWork = ["recaps": true, "second": true, "spoilers": true, "timeline": false]
        serverBGFirst = ""
        serverPoolOn = false
        olderServer = s.setup[0] == 1
        serverRevision = 1
        latestConfirmedBGRevision = 1
        latestConfirmedAIRevision = 1
        latestConfirmedPoolRevision = 1
        poolChangeSeq = 0
        flightPoolChangeSeq = [:]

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
            if ai.switching == nil && ai.turning.isEmpty && !bgBusy && !pool.isChanging && net.flights.isEmpty { break }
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
        stage.check("ai.settled", ai.switching == nil && ai.turning.isEmpty,
                    "Once all answers arrive, no AI switch remains in flight",
                    expected: "idle", got: "switching=\(ai.switching ?? "nil") turning=\(ai.turning)")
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

    private func autoReply(_ f: Flight) -> NetResult {
        if f.path == "/api/v1/ai" {
            return Net.json(aiDict())
        }
        if f.method == "POST", f.path == "/api/v1/ai/provider" {
            let p = f.body["provider"] as? String ?? "local"
            if p == "claude" { return Net.json(["error": "the test question timed out"], code: 409) }
            serverProvider = p
            serverRevision += 1
            latestConfirmedAIRevision = serverRevision
            return Net.json(aiDict())
        }
        if f.method == "POST", f.path == "/api/v1/ai/account" {
            let acc = f.body["account"] as? String ?? ""
            if acc == "pro" { return Net.json(["error": "Couldn't save the switch."], code: 500) }
            serverAccounts[acc] = f.body["on"] as? Bool ?? true
            serverRevision += 1
            latestConfirmedAIRevision = serverRevision
            return Net.json(aiDict())
        }
        if f.path == "/api/v1/ai/background" {
            if olderServer { return Net.text(404, "404 page not found") }
            if f.method == "POST" {
                if f.body["work"] as? String == "timeline" {
                    return Net.json(["error": "the book server is not answering"], code: 502)
                }
                applyBGChange(f.body)
                serverRevision += 1
                latestConfirmedBGRevision = serverRevision
            }
            return Net.json(bgDict())
        }
        if f.path == "/api/v1/bookpool" {
            if olderServer { return Net.text(404, "404 page not found") }
            if f.method == "POST", let on = f.body["on"] as? Bool {
                serverPoolOn = on
                serverRevision += 1
                latestConfirmedPoolRevision = serverRevision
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
            let snapRev = serverRevision
            let aiSnap = aiDict()
            let bgSnap = bgDict()
            let poolSnap = poolDict()
            let beforeFlights = net.flights.count
            let targetPath = s.a % 3 == 0 ? "/api/v1/ai" : (s.a % 3 == 1 ? "/api/v1/ai/background" : "/api/v1/bookpool")
            let t = Task { @MainActor in
                switch s.a % 3 {
                case 0: _ = await ai.load()
                case 1: _ = await bg.load()
                default: _ = await pool.load()
                }
                self.completedLoads += 1
            }
            loadTasks.append(t)
            await net.waitUntil { self.net.flights.count > beforeFlights && self.net.flights.contains { $0.path == targetPath } }
            for f in net.flights.dropFirst(beforeFlights) {
                flightServerRevision[f.id] = snapRev
                flightAISnapshot[f.id] = aiSnap
                flightBGSnapshot[f.id] = bgSnap
                flightPoolSnapshot[f.id] = poolSnap
                flightPoolChangeSeq[f.id] = poolChangeSeq
            }
            stage.say("starts reload of \(s.a % 3 == 0 ? "AI" : s.a % 3 == 1 ? "background" : "book pool")")

        case .switchProvider:
            guard let choices = ai.status?.choices else { return }
            let ids = ["local", "gemini", "claude"]
            let targetID = ids[s.a % ids.count]
            guard let choice = choices.first(where: { $0.id == targetID }),
                  ai.switching == nil, ai.status?.provider != choice.id else { return }
            let beforeProvider = ai.status?.provider
            ai.use(choice)
            await net.waitUntil { self.net.flights.contains { $0.path == "/api/v1/ai/provider" } }
            stage.check("ai.providerStaysUntilConfirmed", ai.status?.provider == beforeProvider,
                        "The active AI provider stays marked until the server confirms the switch",
                        expected: beforeProvider ?? "nil", got: ai.status?.provider ?? "nil")
            stage.say("starts switching AI to \(targetID)")

        case .toggleAccount:
            guard let gemini = ai.status?.choices.first(where: { $0.id == "gemini" }) else { return }
            let accounts = gemini.severalAccounts
            guard !accounts.isEmpty, ai.turning.isEmpty else { return }
            let acc = accounts[s.a % accounts.count]
            let newOn = !acc.isOn
            ai.turn(acc, of: gemini, on: newOn)
            await net.waitUntil { self.net.flights.contains { $0.path == "/api/v1/ai/account" } }
            stage.check("ai.switchOptimisticAccount", ai.isOn(acc, of: gemini) == newOn,
                        "Turning an AI account switch moves the switch at once",
                        expected: "\(newOn)", got: "\(ai.isOn(acc, of: gemini))")
            stage.say("toggles AI account \(acc.id) to \(newOn)")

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
            poolChangeSeq += 1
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
            let snapRev = flightServerRevision[flight.id]
            let stale = snapRev.map { $0 < latestConfirmedAIRevision } ?? false
            let beforeProvider = ai.status?.provider
            let loadsBefore = completedLoads
            if mode == 3 {
                flight.resume(with: .failure(APIError.transport("The request timed out.", .timedOut)))
                if snapRev != nil {
                    await net.waitUntil { self.completedLoads > loadsBefore }
                } else {
                    await net.pump()
                }
                stage.say("AI load times out")
            } else {
                let payload = flightAISnapshot[flight.id] ?? aiDict()
                flight.resume(with: Net.json(payload))
                if snapRev != nil {
                    await net.waitUntil { self.completedLoads > loadsBefore }
                } else {
                    await net.pump()
                }
                if stale {
                    stage.check("ai.staleLoadIgnored", ai.status?.provider == beforeProvider,
                                "An AI reload started before a confirmed switch never overwrites the newer provider",
                                expected: beforeProvider ?? "nil", got: ai.status?.provider ?? "nil")
                }
                stage.say("delivers AI status\(stale ? " (stale)" : "")")
            }
            return
        }

        if flight.method == "POST", flight.path == "/api/v1/ai/provider" {
            let p = flight.body["provider"] as? String ?? "local"
            let providerBefore = ai.status?.provider
            if p == "claude" || mode == 1 {
                flight.resume(with: Net.json(["error": "the test question timed out"], code: 409))
                await net.waitUntil { self.ai.switching == nil }
                stage.check("ai.refusedProviderKeepsOld", ai.status?.provider == providerBefore && ai.refusals[p] != nil,
                            "A refused AI switch leaves the old provider active and says why",
                            expected: providerBefore ?? "nil", got: ai.status?.provider ?? "nil")
                stage.say("AI switch to \(p) refused")
            } else if mode == 2 {
                // Lost answer: either server actually switched or did not
                let applied = serverProvider == "local"
                if applied { serverProvider = p; serverRevision += 1 }
                flight.resume(with: .failure(APIError.transport("The connection dropped.", .networkConnectionLost)))
                await net.waitUntil { self.net.flights.contains { $0.path == "/api/v1/ai" } || self.ai.switching == nil }
                stage.say("AI switch to \(p) answer lost (applied=\(applied))")
            } else {
                serverProvider = p
                serverRevision += 1
                latestConfirmedAIRevision = serverRevision
                flight.resume(with: Net.json(aiDict()))
                await net.waitUntil { self.ai.switching == nil }
                stage.check("ai.switchedProvider", ai.status?.provider == p && ai.refusals.isEmpty,
                            "A confirmed AI switch updates the active provider",
                            expected: p, got: ai.status?.provider ?? "nil")
                stage.say("AI switched to \(p)")
            }
            return
        }

        if flight.method == "POST", flight.path == "/api/v1/ai/account" {
            let acc = flight.body["account"] as? String ?? ""
            let on = flight.body["on"] as? Bool ?? true
            let existingIDs = Set(net.flights.map(\.id))
            if acc == "pro" || mode == 1 {
                flight.resume(with: Net.json(["error": "Couldn't save the switch."], code: 500))
                await settleNewFollowUps(excluding: existingIDs, until: { self.ai.turning.isEmpty })
                if let gemini = ai.status?.choices.first(where: { $0.id == "gemini" }),
                   let account = gemini.severalAccounts.first(where: { $0.key == acc }) {
                    stage.check("ai.refusedAccountReverts", ai.isOn(account, of: gemini) == (serverAccounts[acc] ?? true),
                                "A refused AI account switch goes back to the server's setting",
                                expected: "\(serverAccounts[acc] ?? true)", got: "\(ai.isOn(account, of: gemini))")
                    stage.check("ai.refusalNamesSlot", ai.accountRefusals["gemini/\(acc)"] != nil && ai.accountRefusals[acc] == nil,
                                "Account refusal is keyed by provider and account, never account name alone",
                                expected: "gemini/\(acc)", got: "\(ai.accountRefusals.keys.sorted())")
                }
                stage.say("AI account \(acc) refused")
            } else {
                serverAccounts[acc] = on
                serverRevision += 1
                latestConfirmedAIRevision = serverRevision
                flight.resume(with: Net.json(aiDict()))
                await net.waitUntil { self.ai.turning.isEmpty }
                stage.say("AI account \(acc) confirmed \(on)")
            }
            return
        }

        if flight.method == "GET", flight.path == "/api/v1/ai/background" {
            let snapRev = flightServerRevision[flight.id]
            let stale = snapRev.map { $0 < latestConfirmedBGRevision } ?? false
            let beforeMode = bg.work?.mode
            let loadsBefore = completedLoads
            if olderServer {
                flight.resume(with: Net.text(404, "404 page not found"))
                if snapRev != nil {
                    await net.waitUntil { self.completedLoads > loadsBefore }
                } else {
                    await net.pump()
                }
                stage.check("bg.olderServer", bg.unsupported && bg.work == nil && bg.loadError == nil,
                            "An older server shows no background work and no error",
                            expected: "unsupported, nil work, nil error", got: "unsupported=\(bg.unsupported)")
                stage.say("background load gets 404 from older server")
            } else if mode == 3 {
                flight.resume(with: .failure(APIError.transport("The request timed out.", .timedOut)))
                if snapRev != nil {
                    await net.waitUntil { self.completedLoads > loadsBefore }
                } else {
                    await net.pump()
                }
                stage.say("background load times out")
            } else {
                let payload = flightBGSnapshot[flight.id] ?? bgDict()
                flight.resume(with: Net.json(payload))
                if snapRev != nil {
                    await net.waitUntil { self.completedLoads > loadsBefore }
                } else {
                    await net.pump()
                }
                if stale {
                    stage.check("bg.staleLoadIgnored", bg.work?.mode == beforeMode,
                                "A background reload started before a confirmed change never overwrites the newer state",
                                expected: beforeMode ?? "nil", got: bg.work?.mode ?? "nil")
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
                latestConfirmedBGRevision = serverRevision
                flight.resume(with: .failure(APIError.transport("The connection was lost.", .networkConnectionLost)))
                await settleNewFollowUps(excluding: existingIDs, until: bgSettled)
                stage.check("bg.lostAnswerReconciles", bg.unsure.isEmpty,
                            "When a lost background change actually happened on the server, reloading clears unsure",
                            expected: "unsure empty", got: "\(bg.unsure)")
                stage.say("background change answer lost (reconciled on load)")
            } else {
                applyBGChange(flight.body)
                serverRevision += 1
                latestConfirmedBGRevision = serverRevision
                let payload = flightBGSnapshot[flight.id] ?? bgDict()
                flight.resume(with: Net.json(payload))
                await net.waitUntil { bgSettled() }
                stage.say("background change confirmed")
            }
            return
        }

        if flight.method == "GET", flight.path == "/api/v1/bookpool" {
            let snapRev = flightServerRevision[flight.id]
            let stale = (snapRev.map { $0 < latestConfirmedPoolRevision } ?? false)
                || (flightPoolChangeSeq[flight.id].map { $0 < poolChangeSeq } ?? false)
            let beforePool = pool.pool
            let loadsBefore = completedLoads
            if olderServer {
                flight.resume(with: Net.text(404, "404 page not found"))
                if snapRev != nil {
                    await net.waitUntil { self.completedLoads > loadsBefore }
                } else {
                    await net.pump()
                }
                if !stale && !pool.isChanging {
                    stage.check("pool.olderServer", pool.pool == nil,
                                "An older server has no book pool row",
                                expected: "nil", got: "present")
                }
                stage.say("book pool load gets 404 from older server")
            } else {
                let payload = flightPoolSnapshot[flight.id] ?? poolDict()
                flight.resume(with: Net.json(payload))
                if snapRev != nil {
                    await net.waitUntil { self.completedLoads > loadsBefore }
                } else {
                    await net.pump()
                }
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
                await net.waitUntil { !self.pool.isChanging }
                return
            }
            if mode == 1 {
                flight.resume(with: Net.json(["error": "the collecting machine is not answering"], code: 502))
                await settleNewFollowUps(excluding: existingIDs, until: { !self.pool.isChanging })
                stage.check("pool.refusedReverts", pool.isOn == serverPoolOn && pool.refusal != nil,
                            "A refused book pool switch goes back and says why",
                            expected: "\(serverPoolOn) with refusal", got: "isOn=\(pool.isOn)")
                stage.say("book pool refused")
            } else if mode == 2 {
                if let on = flight.body["on"] as? Bool { serverPoolOn = on }
                serverRevision += 1
                latestConfirmedPoolRevision = serverRevision
                flight.resume(with: .failure(APIError.transport("The request timed out.", .timedOut)))
                await settleNewFollowUps(excluding: existingIDs, until: { !self.pool.isChanging })
                stage.check("pool.lostAnswerReconciles", pool.isOn == serverPoolOn && pool.refusal == nil,
                            "When a lost book pool switch actually succeeded, reloading clears the refusal",
                            expected: "\(serverPoolOn), nil refusal", got: "isOn=\(pool.isOn) refusal=\(pool.refusal ?? "nil")")
                stage.say("book pool answer lost (reconciled)")
            } else {
                if let on = flight.body["on"] as? Bool { serverPoolOn = on }
                serverRevision += 1
                latestConfirmedPoolRevision = serverRevision
                flight.resume(with: Net.json(poolDict()))
                await net.waitUntil { !self.pool.isChanging }
                stage.say("book pool confirmed \(serverPoolOn)")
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
