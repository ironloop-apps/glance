import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import Glance

@MainActor
final class GlanceTests: XCTestCase {
    override func setUp() async throws {
        SampleMode.isEnabled = true
        SampleMode.words = []
        for key in UserDefaults.standard.dictionaryRepresentation().keys where key.hasPrefix("pinnedActions") || key.hasPrefix("runsSeenUntil") || key.hasPrefix("checkupSeen") { UserDefaults.standard.removeObject(forKey: key) }
        let server = SampleServer()
        APIClient.stand = { try await server.answer($0) }
    }

    private func wait(_ what: String, _ seconds: Double = 20, until: () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !until() {
            guard Date() < end else { return XCTFail("never: \(what)") }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    func testSeveralSignInsOfOneAI() async throws {
        let ai = try await AppSettings.shared.client.ai()
        let gemini = try XCTUnwrap(ai.choices.first { $0.id == "gemini" })
        XCTAssertEqual(gemini.severalAccounts.map { $0.state() }, ["Ready", "Switched off", "Ready"])
        XCTAssertEqual(gemini.severalAccounts.map(\.quotas.count), [2, 2, 2])
        XCTAssertTrue(ai.choices.filter { $0.id == "local" }.allSatisfy(\.severalAccounts.isEmpty), "one without accounts shows as before")
        XCTAssertEqual(ai.choices.first { $0.id == "claude" }?.severalAccounts.map(\.label), ["Your Claude plan"], "one account with a switch")
        let now = Date()
        func state(_ signedIn: Bool, _ backAt: Date?) -> String {
            AIAccount(key: nil, label: "A", signedIn: signedIn, inUse: false, on: nil, quota: nil, backAt: backAt).state(now: now)
        }
        XCTAssertEqual(state(false, nil), "Not signed in")
        XCTAssertTrue(state(true, now.addingTimeInterval(600)).hasPrefix("Tried again "))
        XCTAssertEqual(state(true, now.addingTimeInterval(-5)), "Ready")
    }

    func testAnAccountSwitchMovesAtOnceAndBackWhenRefused() async throws {
        let store = AIStore()
        await store.load()
        let gemini = try XCTUnwrap(store.status?.choices.first { $0.id == "gemini" })
        let trial = try XCTUnwrap(gemini.severalAccounts.first { $0.id == "trial" })
        store.turn(trial, of: gemini, on: true)
        XCTAssertTrue(store.isOn(trial, of: gemini), "at once")
        try await wait("answered") { store.turning.isEmpty }
        let after = try XCTUnwrap(store.status?.choices.first { $0.id == "gemini" })
        XCTAssertEqual(after.severalAccounts.first { $0.id == "trial" }?.isOn, true)
        let pro = try XCTUnwrap(after.severalAccounts.first)
        store.turn(pro, of: after, on: false)
        XCTAssertFalse(store.isOn(pro, of: after))
        try await wait("refused") { store.turning.isEmpty }
        XCTAssertTrue(store.isOn(pro, of: after))
        XCTAssertNotNil(store.accountRefusals["gemini/pro"])
        XCTAssertNil(store.accountRefusals["pro"], "never another provider's account of the same name")
    }

    func testOneAccountIsChosen() async throws {
        let store = AIStore()
        await store.load()
        let gemini = try XCTUnwrap(store.status?.choices.first { $0.id == "gemini" })
        XCTAssertTrue(gemini.choosesAccounts)
        XCTAssertFalse(try XCTUnwrap(store.status?.choices.first { $0.id == "claude" }).choosesAccounts, "one account: its card's own button")
        func account(_ id: String) throws -> AIAccount { try XCTUnwrap(gemini.severalAccounts.first { $0.key == id }) }
        store.use(gemini, account: try account("trial"))
        XCTAssertEqual(store.switching, "gemini/trial")
        store.use(gemini, account: try account("pro"))
        XCTAssertEqual(store.switching, "gemini/trial", "one at a time")
        try await wait("switched") { store.switching == nil }
        XCTAssertTrue(store.isInUse("gemini", "trial"))
        XCTAssertFalse(store.isInUse("gemini", "pro"))
        XCTAssertEqual(store.status?.active?.severalAccounts.map { $0.state() }, ["Ready", "Answering", "Ready"], "and it is switched on")
        // within the same assistant, and refused
        store.use(gemini, account: try account("pro-claude"))
        try await wait("refused") { store.switching == nil }
        XCTAssertEqual(store.refusals["gemini/pro-claude"], "Its limit is used up.")
        XCTAssertNil(store.refusals["gemini"])
        XCTAssertTrue(store.isInUse("gemini", "trial"), "the old one keeps answering")
    }

    func testSampleAnswersDecode() async throws {
        let client = AppSettings.shared.client
        let status = try await client.status()
        XCTAssertEqual(status.services.degraded.map(\.name), ["scraper"])
        let found = Findings.all(in: status, ai: try await client.ai())
        XCTAssertEqual(found.filter { $0.level != .note }.map(\.id), ["service-scraper", "backup-weekly"],
                       "a service and its monitor are one problem")
        XCTAssertEqual(found.first?.restart, "scraper")
        _ = try await client.services()
        _ = try await client.actions()
        _ = try await client.recentJobs()
        _ = try await client.watchNext()
        _ = try await client.sideloadApps()
        let builds = try await client.sideloadBuilds(app: "reader")
        XCTAssertEqual(builds.count, 3)
    }

    func testARestartFixesTheProblem() async throws {
        let client = AppSettings.shared.client
        try await client.restart(service: "scraper")
        let status = try await client.status()
        XCTAssertFalse(Findings.all(in: status, ai: nil).contains { $0.id.hasPrefix("service") || $0.id.hasPrefix("monitor") })
    }

    func testServerWordsReachThePerson() {
        func words(_ code: Int, _ body: String) -> String? {
            APIClient.error(for: code, body: Data(body.utf8)).errorDescription
        }
        XCTAssertEqual(words(502, "cannot reach docker\n"), "Cannot reach docker.")
        XCTAssertEqual(words(409, #"{"error":"quota used up"}"#), "Quota used up.")
        XCTAssertEqual(words(502, #"{"target":"notes","ok":false,"detail":"disk full"}"#), "Disk full.")
        XCTAssertEqual(words(502, "<html><h1>502 Bad Gateway</h1></html>"), "The server is not answering.")
        XCTAssertEqual(words(500, ""), "The server answered with an error (500).")
        XCTAssertEqual(words(413, ""), "Too large for the server to accept.")
        XCTAssertEqual(words(502, "502 Bad Gateway\n"), "The server is not answering.")
        XCTAssertEqual(words(401, "unauthorized"), "API key rejected")
        XCTAssertEqual(APIError.unreadable.errorDescription,
                       "The server's answer wasn't understood. Glance may need an update.")
    }

    func testRunIsFollowedToItsEnd() async throws {
        let store = ActionsStore()
        await store.load()
        let action = try XCTUnwrap(store.actions.first { $0.id == "filter-resume" })
        store.run(action)
        store.run(action) // a second tap must not start another
        XCTAssertTrue(store.isRunning(action.id))
        try await wait("the run ends") { !store.isRunning(action.id) }
        XCTAssertEqual(store.results[action.id]?.state, .succeeded)
        XCTAssertEqual(store.announced?.action, action.id)
        try await wait("it is in the list") { store.recent.contains { $0.action == action.id } }
        XCTAssertEqual(store.recent.filter { $0.action == action.id }.count, 1)
    }

    func testRefusedRunSaysWhy() async throws {
        let store = ActionsStore()
        await store.load()
        store.run(try XCTUnwrap(store.actions.first { $0.id == "index-refresh" }))
        try await wait("the refusal") { store.errors["index-refresh"] != nil }
        XCTAssertEqual(store.errors["index-refresh"], "Host agent unreachable: connection refused.")
        XCTAssertFalse(store.isRunning("index-refresh"))
    }

    func testAFailureIsNotPushedAsideByASuccess() async throws {
        let store = ActionsStore()
        await store.load()
        store.run(try XCTUnwrap(store.actions.first { $0.id == "index-refresh" }))
        try await wait("the failure shows") { store.announced?.failed ?? false }
        store.run(try XCTUnwrap(store.actions.first { $0.id == "filter-resume" }))
        try await wait("the success") { store.results["filter-resume"] != nil }
        XCTAssertEqual(store.announced?.action, "index-refresh")
        store.dismissAnnouncement()
        XCTAssertNil(store.announced)
    }

    func testPinsAndGroups() async throws {
        let store = ActionsStore()
        await store.load()
        XCTAssertEqual(store.pinned.map(\.id), ["filter-pause-5"], "the server's choice until the first change")
        store.togglePin("backup-now")
        XCTAssertEqual(store.pinned.map(\.id), ["filter-pause-5", "backup-now"])
        store.togglePin("filter-pause-5")
        XCTAssertEqual(ActionsStore().isPinned("backup-now"), false, "nothing is pinned before the list is there")
        XCTAssertFalse(store.groups.contains { $0.name == "AI" }, "the AI tab does that")
    }

    func testPausingAndResumingTakeTurns() async throws {
        let store = ActionsStore()
        await store.load()
        XCTAssertFalse(store.listed.contains { $0.id == "filter-resume" }, "nothing to resume yet")
        store.run(try XCTUnwrap(store.pinned.first { $0.id == "filter-pause-5" }))
        try await wait("resume takes its place") { store.pinned.map(\.id) == ["filter-resume"] }
        XCTAssertFalse(store.listed.contains { $0.id == "filter-pause-30" })
        XCTAssertEqual(store.label(for: "filter-pause-5"), "Pause filtering 5 min", "its run still has a name")
        store.togglePin("backup-now")
        store.run(try XCTUnwrap(store.pinned.first { $0.id == "filter-resume" }))
        try await wait("pause is back") { store.pinned.map(\.id) == ["filter-pause-5", "backup-now"] }
        XCTAssertNil(store.results["filter-pause-5"], "no check mark from last time")
    }

    func testSwitchingAI() async throws {
        let store = AIStore()
        await store.load()
        let choices = try XCTUnwrap(store.status?.choices)
        store.use(try XCTUnwrap(choices.first { $0.id == "claude" }))
        try await wait("the refusal") { store.switching == nil }
        XCTAssertEqual(store.refusals["claude"], "The test question timed out.")
        XCTAssertEqual(store.status?.provider, "local")
        store.use(try XCTUnwrap(choices.first { $0.id == "gemini" }))
        try await wait("the switch") { store.switching == nil }
        XCTAssertEqual(store.status?.provider, "gemini")
        XCTAssertTrue(store.refusals.isEmpty)
    }

    /// A new server gets new stores, and a run followed by the old ones stays with the old server.
    func testARunStaysWithItsServer() async throws {
        var asked: Set<String> = []
        let server = SampleServer()
        APIClient.stand = { asked.insert($0.url?.host() ?? ""); return try await server.answer($0) }
        let settings = AppSettings.shared
        let old = settings.connection
        defer { settings.apply(old) }
        let store = ActionsStore()
        await store.load()
        store.run(try XCTUnwrap(store.actions.first { $0.id == "filter-resume" }))
        settings.apply(Connection(baseURL: " other.example.com/ ", apiKey: "k", sideloadURL: "", sideloadKey: ""))
        let next = ActionsStore()
        XCTAssertFalse(next.barVisible, "nothing about the old server")
        try await wait("the old run ends") { !store.isRunning("filter-resume") }
        XCTAssertNil(store.errors["filter-resume"])
        XCTAssertEqual(asked, ["home.example.com"])
        XCTAssertFalse(next.barVisible)
        await next.load()
        XCTAssertTrue(asked.contains("other.example.com"), "spaces around a pasted address do not matter")
    }

    func testStreamLines() throws {
        let json = String(decoding: try JSONSerialization.data(withJSONObject: SampleData.object(SampleData.json)), as: UTF8.self)
        guard case .status = StreamEvent("data: " + json) else { return XCTFail("a status") }
        for line in [": ping", "event: status", ""] {
            guard case .other = StreamEvent(line) else { return XCTFail("only a sign of life: \(line)") }
        }
        for line in ["data: {}", #"data: {"generated_at":"not-a-date"}"#] {
            guard case .unreadable = StreamEvent(line) else { return XCTFail("should be unreadable: \(line)") }
        }

        var parser = StreamParser()
        guard case .other = parser.feed("event: job"),
              case .other = parser.feed(#"data: {"id":"j1"}"#),
              case .other = parser.feed("") else {
            return XCTFail("other named events should be ignored")
        }
        guard case .other = parser.feed("event: status"),
              case .status = parser.feed("data: " + json),
              case .other = parser.feed("") else {
            return XCTFail("named status event should still decode")
        }
        guard case .unreadable = parser.feed("data: {}") else {
            return XCTFail("default event with bad json should be unreadable")
        }
    }

    func testUnknownEnumValuesAndUnreadableDecoding() throws {
        let job = try APIClient.decode(Job.self, from: Data(#"{"id":"j1","action":"a","state":"queued","started_at":"2026-10-03T12:00:00Z"}"#.utf8))
        XCTAssertEqual(job.state, .unknown)
        XCTAssertTrue(job.isRunning, "unknown state without ended_at stays running")

        let endedUnknown = try APIClient.decode(Job.self, from: Data(#"{"id":"j2","action":"a","state":"queued","started_at":"2026-10-03T12:00:00Z","ended_at":"2026-10-03T12:01:00Z"}"#.utf8))
        XCTAssertEqual(endedUnknown.state, .unknown)
        XCTAssertFalse(endedUnknown.isRunning)

        let backup = try APIClient.decode(BackupRun.self, from: Data(#"{"job":"daily","started_at":"2026-10-03T12:00:00Z","duration_s":10,"result":"skipped"}"#.utf8))
        XCTAssertEqual(backup.result, .unknown)

        let sideload = try APIClient.decode(SideloadJob.self, from: Data(#"{"id":"s1","app":"reader","state":"verifying","changed":false}"#.utf8))
        XCTAssertEqual(sideload.state, .unknown)
        XCTAssertTrue(sideload.isRunning, "unknown sideload state keeps polling")

        XCTAssertThrowsError(try APIClient.decode(Status.self, from: Data(#"{"generated_at":"not-a-date"}"#.utf8))) { error in
            guard case APIError.unreadable = error else { return XCTFail("expected unreadable, got \(error)") }
        }
    }

    func testTransportCodesClassifyOfflineVsLostOrTimedOut() {
        XCTAssertFalse(URLError.Code.notConnectedToInternet.isOffline, "Wi-Fi can drop mid-request")
        XCTAssertFalse(URLError.Code.notConnectedToInternet.isLostOrTimedOut)
        XCTAssertTrue(URLError.Code.cannotConnectToHost.isOffline)
        XCTAssertTrue(URLError.Code.cannotFindHost.isOffline)
        XCTAssertTrue(URLError.Code.dnsLookupFailed.isOffline)
        XCTAssertTrue(URLError.Code.networkConnectionLost.isLostOrTimedOut)
        XCTAssertFalse(URLError.Code.networkConnectionLost.isOffline)
        XCTAssertTrue(URLError.Code.timedOut.isLostOrTimedOut)
        XCTAssertFalse(URLError.Code.timedOut.isOffline)
    }

    func testOnlyTheB2BackupCounts() throws {
        func weekly(proton: String, b2: String) throws -> Finding? {
            let json = SampleData.json.replacingOccurrences(of: #""destinations":{"proton":"ok","b2":"failed"}"#,
                                                            with: #""destinations":{"proton":"\#(proton)","b2":"\#(b2)"}"#)
            let status = try APIClient.decode(Status.self, from: Data(json.utf8))
            return Findings.all(in: status, ai: nil).first { $0.id == "backup-weekly" }
        }
        XCTAssertNil(try weekly(proton: "failed", b2: "ok"), "a failed spare copy is not a finding")
        XCTAssertEqual(try weekly(proton: "ok", b2: "failed")?.level, .broken)
        XCTAssertEqual(try weekly(proton: "failed", b2: "failed")?.detail.hasPrefix("Did not reach B2, Proton."), true)
        XCTAssertEqual(try weekly(proton: "failed", b2: "failed")?.level, .broken)
    }

    func testUnreadableMachineDataIsAQuietNote() throws {
        let json = SampleData.json.replacingOccurrences(of: #""generated_at": "2026-10-03T12:39:57.123Z","#,
                                                        with: #""generated_at": "2026-10-03T12:39:57.123Z", "hosts_error": "Machine data can't be read.","#)
        let status = try APIClient.decode(Status.self, from: Data(json.utf8))
        XCTAssertEqual(Findings.all(in: status, ai: nil).first { $0.id == "hosts-error" }?.level, .note)
        let plain = try APIClient.decode(Status.self, from: Data(SampleData.json.utf8))
        XCTAssertNil(Findings.all(in: plain, ai: nil).first { $0.id == "hosts-error" })
    }

    func testLostAnswerIsNotAFailure() {
        XCTAssertTrue(APIError.transport("x", .timedOut).isLostAnswer)
        XCTAssertTrue(APIError.transport("x", .networkConnectionLost).isLostAnswer)
        XCTAssertTrue(APIError.server(502).isLostAnswer)
        XCTAssertTrue(APIError.server(504, nil).isLostAnswer)
        XCTAssertFalse(APIError.server(502, "Cannot reach docker.").isLostAnswer, "words of its own are a real answer")
        XCTAssertFalse(APIError.server(404).isLostAnswer)
        XCTAssertFalse(APIError.unauthorized.isLostAnswer)
        XCTAssertFalse(APIError.transport("x", .cannotConnectToHost).isLostAnswer)
    }

    func testActionRouteRejectsNestedPaths() throws {
        XCTAssertEqual(Route(url: try XCTUnwrap(URL(string: "glance://action/backup-now"))), .action("backup-now"))
        XCTAssertEqual(Route(url: try XCTUnwrap(URL(string: "glance://action/backup-now/"))), .action("backup-now"))
        XCTAssertNil(Route(url: try XCTUnwrap(URL(string: "glance://action/x/y/backup-now"))))
        XCTAssertNil(Route(url: try XCTUnwrap(URL(string: "glance://action/"))))
    }

    func testActionsStoreMissesAndStale() async throws {
        var failActions = true
        var askedPaths: [String] = []
        let server = SampleServer()
        APIClient.stand = { request in
            let path = request.url?.path ?? ""
            askedPaths.append(path)
            if path == "/api/v1/actions", failActions {
                throw APIError.transport("timed out", .timedOut)
            }
            return try await server.answer(request)
        }

        let store = ActionsStore()
        await store.load()
        XCTAssertFalse(store.loaded)
        XCTAssertNotNil(store.loadError)
        XCTAssertFalse(askedPaths.contains("/api/v1/jobs"), "skip recent jobs when actions failed")

        failActions = false
        await store.load()
        XCTAssertTrue(store.loaded)
        XCTAssertNil(store.loadError)
        XCTAssertNil(store.stale)

        failActions = true
        await store.load()
        XCTAssertNil(store.loadError)
        XCTAssertNil(store.stale, "one missed refresh must not warn")

        await store.load()
        XCTAssertNil(store.loadError)
        XCTAssertNotNil(store.stale, "two missed refreshes show a stale note")

        failActions = false
        await store.load()
        XCTAssertNil(store.stale)
    }

    func testActionRunTransportErrorChecksRecentJobs() async throws {
        let server = SampleServer()
        var recentOverride: [[String: Any]]?
        var jobOverride: [String: Any]?
        var runError: Error?
        APIClient.stand = { request in
            let path = request.url?.path ?? ""
            if request.httpMethod == "POST", path.hasPrefix("/api/v1/actions/"), let runError {
                throw runError
            }
            if path == "/api/v1/jobs", let recentOverride {
                let data = try JSONSerialization.data(withJSONObject: ["jobs": recentOverride])
                return (data, 200)
            }
            if path == "/api/v1/jobs/j-lost", let jobOverride {
                let data = try JSONSerialization.data(withJSONObject: jobOverride)
                return (data, 200)
            }
            return try await server.answer(request)
        }

        let store = ActionsStore(recoverPolls: 2, recoverInterval: .milliseconds(20), followInterval: .milliseconds(20))
        await store.load()
        let action = try XCTUnwrap(store.actions.first { $0.id == "filter-resume" })

        // Offline error where the connection never opened
        runError = APIError.transport("Could not connect to the server.", .cannotConnectToHost)
        store.run(action, showOutput: true)
        try await wait("offline refusal") { !store.isRunning(action.id) && store.errors[action.id] != nil }
        XCTAssertEqual(store.errors[action.id], "Could not connect to the server.")
        XCTAssertFalse(store.uncertain.contains(action.id))
        XCTAssertNil(store.announced, "failure is already shown in the open sheet")
        store.shown = nil

        // Lost answer where recent jobs show it did not start after polling
        runError = APIError.transport("timed out", .timedOut)
        recentOverride = []
        store.run(action)
        try await wait("uncertain start") { !store.isRunning(action.id) && store.uncertain.contains(action.id) }
        XCTAssertEqual(store.errors[action.id], "No answer from the server; it may have started.")
        XCTAssertEqual(store.announced?.state, .unknown)
        XCTAssertEqual(store.announced?.uncertain, true)
        XCTAssertEqual(store.announced?.failed, false)
        store.dismissAnnouncement()

        // Wi-Fi drop (.notConnectedToInternet) still checks recent jobs and adopts running job
        runError = APIError.transport("The Internet connection appears to be offline.", .notConnectedToInternet)
        let now = Date.iso8601Plain.string(from: Date())
        let runningJob: [String: Any] = ["id": "j-lost", "action": action.id, "state": "running", "started_at": now]
        recentOverride = [runningJob]
        jobOverride = runningJob
        store.run(action)
        try await wait("picked up as running") { (store.running[action.id] ?? nil)?.id == "j-lost" }
        XCTAssertNil(store.errors[action.id])
        XCTAssertFalse(store.uncertain.contains(action.id))
        let finishedJob: [String: Any] = ["id": "j-lost", "action": action.id, "state": "succeeded", "started_at": now, "ended_at": now]
        recentOverride = [finishedJob]
        jobOverride = finishedJob
        try await wait("picked up job finishes") { !store.isRunning(action.id) }
        XCTAssertEqual(store.results[action.id]?.state, .succeeded)
    }

    func testActionRunTransportErrorDoesNotMistakeOldJobForStart() async throws {
        let server = SampleServer()
        var jobsAnswer: Result<[[String: Any]], Error>?
        var runAnswer: Result<[String: Any], Error>?
        var jobAnswer: [String: Any]?
        APIClient.stand = { request in
            let path = request.url?.path ?? ""
            if request.httpMethod == "POST", path.hasPrefix("/api/v1/actions/"), let runAnswer {
                let data = try JSONSerialization.data(withJSONObject: try runAnswer.get())
                return (data, 200)
            }
            if path == "/api/v1/jobs", let jobsAnswer {
                let data = try JSONSerialization.data(withJSONObject: ["jobs": try jobsAnswer.get()])
                return (data, 200)
            }
            if path == "/api/v1/jobs/j-stale-ext", let jobAnswer {
                return (try JSONSerialization.data(withJSONObject: jobAnswer), 200)
            }
            return try await server.answer(request)
        }

        // First load never received recent jobs; a later lost start must not pick up an old job
        let earlier = Date.iso8601Plain.string(from: Date().addingTimeInterval(-3_600))
        let oldJob: [String: Any] = ["id": "j-old", "action": "filter-resume", "state": "succeeded", "started_at": earlier, "ended_at": earlier]
        jobsAnswer = .failure(APIError.transport("timed out", .timedOut))
        let coldStore = ActionsStore(recoverPolls: 1, recoverInterval: .milliseconds(20), followInterval: .milliseconds(20))
        await coldStore.load()
        let action = try XCTUnwrap(coldStore.actions.first { $0.id == "filter-resume" })

        runAnswer = .failure(APIError.transport("timed out", .timedOut))
        jobsAnswer = .success([oldJob])
        coldStore.run(action)
        try await wait("cold uncertain start") { !coldStore.isRunning(action.id) && coldStore.uncertain.contains(action.id) }
        XCTAssertEqual(coldStore.errors[action.id], "No answer from the server; it may have started.")
        XCTAssertNil(coldStore.results[action.id])
        XCTAssertEqual(coldStore.announced?.state, .unknown)
        XCTAssertEqual(coldStore.announced?.uncertain, true)

        // Two finished runs while recent jobs fail, then a lost third run must not pick up earlier runs
        // or a run older than 60s before the tap
        jobsAnswer = .success([])
        let store = ActionsStore(recoverPolls: 1, recoverInterval: .milliseconds(20), followInterval: .milliseconds(20))
        await store.load()
        jobsAnswer = .failure(APIError.transport("timed out", .timedOut))

        let now = Date.iso8601Plain.string(from: Date())
        let firstJob: [String: Any] = ["id": "j-first", "action": action.id, "state": "succeeded", "started_at": now, "ended_at": now]
        runAnswer = .success(firstJob)
        store.run(action)
        try await wait("first run finishes") { !store.isRunning(action.id) && store.results[action.id]?.id == "j-first" }
        store.dismissAnnouncement()

        let secondJob: [String: Any] = ["id": "j-second", "action": action.id, "state": "succeeded", "started_at": now, "ended_at": now]
        runAnswer = .success(secondJob)
        store.run(action)
        try await wait("second run finishes") { !store.isRunning(action.id) && store.results[action.id]?.id == "j-second" }
        store.dismissAnnouncement()

        let staleExternal: [String: Any] = [
            "id": "j-stale-ext",
            "action": action.id,
            "state": "running",
            "started_at": Date.iso8601Plain.string(from: Date().addingTimeInterval(-120)),
        ]
        runAnswer = .failure(APIError.transport("timed out", .timedOut))
        jobAnswer = staleExternal
        jobsAnswer = .success([secondJob, firstJob, staleExternal])
        store.run(action)
        try await wait("third run uncertain") { store.uncertain.contains(action.id) }
        XCTAssertEqual(store.errors[action.id], "No answer from the server; it may have started.")
        XCTAssertEqual(store.results[action.id]?.id, "j-second")
        XCTAssertEqual(store.announced?.state, .unknown)
        XCTAssertEqual(store.announced?.uncertain, true)

        // A later refresh shows the older run as going, so the button is blocked, but it does not answer
        // whether this start got through
        await store.load()
        XCTAssertTrue(store.isRunning(action.id))
        XCTAssertTrue(store.uncertain.contains(action.id))
        XCTAssertEqual(store.errors[action.id], "No answer from the server; it may have started.")
        XCTAssertEqual(store.results[action.id]?.id, "j-second")

        // The older run ends: still unknown, and nothing is announced as this tap's result
        var ended = staleExternal
        ended["state"] = "succeeded"
        ended["ended_at"] = Date.iso8601Plain.string(from: Date())
        jobsAnswer = .success([ended])
        jobAnswer = ended
        try await wait("older run ends") { !store.isRunning(action.id) }
        await store.load()
        XCTAssertTrue(store.uncertain.contains(action.id))
        XCTAssertEqual(store.results[action.id]?.id, "j-second")
        XCTAssertEqual(store.announced?.uncertain, true)
    }

    func testStartFinishedDuringRecoveryIsFoundWithoutAnEarlierList() async throws {
        let server = SampleServer()
        var jobsAnswer: Result<[[String: Any]], Error> = .failure(APIError.transport("timed out", .timedOut))
        APIClient.stand = { request in
            let path = request.url?.path ?? ""
            if request.httpMethod == "POST", path.hasPrefix("/api/v1/actions/") {
                throw APIError.server(504, nil)
            }
            if path == "/api/v1/jobs" {
                return (try JSONSerialization.data(withJSONObject: ["jobs": try jobsAnswer.get()]), 200)
            }
            return try await server.answer(request)
        }
        let store = ActionsStore(recoverPolls: 1, recoverInterval: .milliseconds(20), followInterval: .milliseconds(20))
        await store.load()
        let action = try XCTUnwrap(store.actions.first { $0.id == "filter-resume" })
        let now = Date.iso8601Plain.string(from: Date())
        jobsAnswer = .success([["id": "j-quick", "action": action.id, "state": "succeeded", "started_at": now, "ended_at": now]])
        store.run(action)
        try await wait("quick run is found") { store.results[action.id]?.id == "j-quick" }
        XCTAssertFalse(store.uncertain.contains(action.id))
        XCTAssertFalse(store.isRunning(action.id))
        XCTAssertNil(store.errors[action.id])
    }

    func testUncertainStartPollsAndAdoptsLateFinishedRun() async throws {
        let server = SampleServer()
        var recentPolls = 0
        var jobsAnswer: Result<[[String: Any]], Error> = .success([])
        var postAnswer: (Data, Int)?
        APIClient.stand = { request in
            let path = request.url?.path ?? ""
            if request.httpMethod == "POST", path.hasPrefix("/api/v1/actions/"), let postAnswer {
                return postAnswer
            }
            if path == "/api/v1/jobs" {
                recentPolls += 1
                return (try JSONSerialization.data(withJSONObject: ["jobs": try jobsAnswer.get()]), 200)
            }
            return try await server.answer(request)
        }

        let store = ActionsStore(recoverPolls: 3, recoverInterval: .milliseconds(20), followInterval: .milliseconds(20))
        await store.load()
        let action = try XCTUnwrap(store.actions.first { $0.id == "filter-resume" })

        // Unreadable POST response keeps looking across polls and adopts a newly finished run on the next refresh
        postAnswer = (Data("{}".utf8), 200)
        jobsAnswer = .failure(APIError.transport("timed out", .timedOut))
        recentPolls = 0
        store.run(action)
        try await wait("uncertain after retries") { !store.isRunning(action.id) && store.uncertain.contains(action.id) }
        XCTAssertEqual(recentPolls, 4, "initial check plus 3 retry polls")
        XCTAssertEqual(store.errors[action.id], "The server's answer wasn't understood; it may have started.")
        XCTAssertEqual(store.announced?.uncertain, true)

        // Later refresh finds the finished job started within the 60s clock-skew window
        let started = Date.iso8601Plain.string(from: Date().addingTimeInterval(-30))
        let ended = Date.iso8601Plain.string(from: Date())
        jobsAnswer = .success([["id": "j-late", "action": action.id, "state": "succeeded", "started_at": started, "ended_at": ended]])
        await store.load()
        XCTAssertFalse(store.uncertain.contains(action.id))
        XCTAssertNil(store.errors[action.id])
        XCTAssertEqual(store.results[action.id]?.id, "j-late")
        XCTAssertEqual(store.announced?.state, .succeeded)
    }

    func testFollowDecodingErrorKeepsActionBlockedWhileRunningInRecent() async throws {
        let server = SampleServer()
        var jobState = "running"
        APIClient.stand = { request in
            let path = request.url?.path ?? ""
            if request.httpMethod == "POST", path == "/api/v1/actions/filter-resume" {
                let now = Date.iso8601Plain.string(from: Date())
                return (try JSONSerialization.data(withJSONObject: ["id": "j-unreadable", "action": "filter-resume", "state": "running", "started_at": now]), 200)
            }
            if request.httpMethod == "GET", path == "/api/v1/jobs" {
                let now = Date.iso8601Plain.string(from: Date())
                var job: [String: Any] = ["id": "j-unreadable", "action": "filter-resume", "state": jobState, "started_at": now]
                if jobState != "running" { job["ended_at"] = now }
                return (try JSONSerialization.data(withJSONObject: ["jobs": [job]]), 200)
            }
            if request.httpMethod == "GET", path.hasPrefix("/api/v1/jobs/") {
                return (Data("{}".utf8), 200)
            }
            return try await server.answer(request)
        }

        let store = ActionsStore(recoverPolls: 1, recoverInterval: .milliseconds(20), followInterval: .milliseconds(20))
        await store.load()
        let action = try XCTUnwrap(store.actions.first { $0.id == "filter-resume" })
        store.run(action)
        try await wait("unreadable error while blocked") { store.errors[action.id] == APIError.unreadable.errorDescription }
        XCTAssertTrue(store.isRunning(action.id), "action must stay blocked while /jobs lists it as running")

        jobState = "succeeded"
        try await wait("finishes via recent") { !store.isRunning(action.id) && store.results[action.id]?.state == .succeeded }
        XCTAssertNil(store.errors[action.id])
    }

    func testUnreadableFollowRestartsRecentPollingWhenReappeared() async throws {
        let server = SampleServer()
        var jobsAnswer: Result<[[String: Any]], Error> = .success([])
        APIClient.stand = { request in
            let path = request.url?.path ?? ""
            if request.httpMethod == "POST", path == "/api/v1/actions/filter-resume" {
                let now = Date.iso8601Plain.string(from: Date())
                return (try JSONSerialization.data(withJSONObject: ["id": "j-unreadable-again", "action": "filter-resume", "state": "running", "started_at": now]), 200)
            }
            if request.httpMethod == "GET", path == "/api/v1/jobs" {
                return (try JSONSerialization.data(withJSONObject: ["jobs": try jobsAnswer.get()]), 200)
            }
            if request.httpMethod == "GET", path.hasPrefix("/api/v1/jobs/") {
                return (Data("{}".utf8), 200)
            }
            return try await server.answer(request)
        }

        let store = ActionsStore(recoverPolls: 1, recoverInterval: .milliseconds(10), followInterval: .milliseconds(10))
        await store.load()
        jobsAnswer = .failure(APIError.transport("timed out", .timedOut))
        let action = try XCTUnwrap(store.actions.first { $0.id == "filter-resume" })
        store.run(action)
        try await wait("gives up after 15 failed polls") {
            !store.isRunning(action.id) && store.errors[action.id] == APIError.unreadable.errorDescription
        }

        let now = Date.iso8601Plain.string(from: Date())
        jobsAnswer = .success([["id": "j-unreadable-again", "action": action.id, "state": "running", "started_at": now]])
        await store.load()
        XCTAssertTrue(store.isRunning(action.id))

        jobsAnswer = .success([["id": "j-unreadable-again", "action": action.id, "state": "succeeded", "started_at": now, "ended_at": now]])
        try await wait("resumed polling finishes unreadable job") {
            !store.isRunning(action.id) && store.results[action.id]?.state == .succeeded
        }
        XCTAssertNil(store.errors[action.id])
    }

    func testLoadRecentDoesNotPrematurelyAnnounceFollowedRun() async throws {
        let server = SampleServer()
        var recentJobs: [[String: Any]] = []
        var jobState = "running"
        APIClient.stand = { request in
            let path = request.url?.path ?? ""
            if request.httpMethod == "POST", path == "/api/v1/actions/filter-resume" {
                let now = Date.iso8601Plain.string(from: Date())
                return (try JSONSerialization.data(withJSONObject: ["id": "j-follow", "action": "filter-resume", "state": "running", "started_at": now]), 200)
            }
            if request.httpMethod == "GET", path == "/api/v1/jobs" {
                return (try JSONSerialization.data(withJSONObject: ["jobs": recentJobs]), 200)
            }
            if request.httpMethod == "GET", path == "/api/v1/jobs/j-follow" {
                let now = Date.iso8601Plain.string(from: Date())
                var job: [String: Any] = ["id": "j-follow", "action": "filter-resume", "state": jobState, "started_at": now]
                if jobState != "running" { job["ended_at"] = now }
                return (try JSONSerialization.data(withJSONObject: job), 200)
            }
            return try await server.answer(request)
        }

        let store = ActionsStore(recoverPolls: 1, recoverInterval: .milliseconds(20), followInterval: .milliseconds(200))
        await store.load()
        let action = try XCTUnwrap(store.actions.first { $0.id == "filter-resume" })
        store.run(action, showOutput: true)
        try await wait("follow started") { (store.running[action.id] ?? nil)?.id == "j-follow" }

        let now = Date.iso8601Plain.string(from: Date())
        let ended = Date.iso8601Plain.string(from: Date().addingTimeInterval(2))
        recentJobs = [["id": "j-follow", "action": action.id, "state": "succeeded", "started_at": now, "ended_at": ended]]
        await store.load()
        XCTAssertNil(store.announced, "must not announce while the run is still being followed")

        store.shown = nil
        jobState = "succeeded"
        try await wait("followed run finishes and announces") {
            !store.isRunning(action.id) && store.announced?.action == action.id
        }
        XCTAssertEqual(store.announced?.state, .succeeded)
    }

    func testStaleLoadRecentDoesNotResurrectFinishedJob() async throws {
        let server = SampleServer()
        var delayStaleJobs = false
        var staleLoadStarted = false
        let started = Date.iso8601Plain.string(from: Date())
        let staleRunningJob: [String: Any] = ["id": "j-resurrect", "action": "filter-resume", "state": "running", "started_at": started]
        APIClient.stand = { request in
            let path = request.url?.path ?? ""
            if request.httpMethod == "POST", path == "/api/v1/actions/filter-resume" {
                return (try JSONSerialization.data(withJSONObject: ["id": "j-resurrect", "action": "filter-resume", "state": "succeeded", "started_at": started, "ended_at": started]), 200)
            }
            if request.httpMethod == "GET", path == "/api/v1/jobs" {
                if delayStaleJobs {
                    delayStaleJobs = false
                    staleLoadStarted = true
                    try await Task.sleep(nanoseconds: 250_000_000)
                    return (try JSONSerialization.data(withJSONObject: ["jobs": [staleRunningJob]]), 200)
                }
                return (try JSONSerialization.data(withJSONObject: ["jobs": []]), 200)
            }
            return try await server.answer(request)
        }

        let store = ActionsStore(recoverPolls: 1, recoverInterval: .milliseconds(10), followInterval: .milliseconds(10))
        await store.load()
        let action = try XCTUnwrap(store.actions.first { $0.id == "filter-resume" })

        delayStaleJobs = true
        let staleLoad = Task { await store.load() }
        try await wait("stale load reached jobs") { staleLoadStarted }

        store.run(action)
        try await wait("run finishes") { !store.isRunning(action.id) && store.results[action.id]?.id == "j-resurrect" }

        await staleLoad.value
        XCTAssertFalse(store.isRunning(action.id))
        XCTAssertEqual(store.results[action.id]?.state, .succeeded)
    }

    func testUnknownJobStateContinuesPollingAndIsNeutralWhenEnded() async throws {
        let server = SampleServer()
        var jobCalls = 0
        APIClient.stand = { request in
            let path = request.url?.path ?? ""
            if request.httpMethod == "POST", path == "/api/v1/actions/filter-resume" {
                let now = Date.iso8601Plain.string(from: Date())
                return (try JSONSerialization.data(withJSONObject: ["id": "j-queued", "action": "filter-resume", "state": "queued", "started_at": now]), 200)
            }
            if request.httpMethod == "GET", path == "/api/v1/jobs/j-queued" {
                jobCalls += 1
                let now = Date.iso8601Plain.string(from: Date())
                let job: [String: Any] = jobCalls < 2
                    ? ["id": "j-queued", "action": "filter-resume", "state": "queued", "started_at": now]
                    : ["id": "j-queued", "action": "filter-resume", "state": "done-weird", "started_at": now, "ended_at": now]
                return (try JSONSerialization.data(withJSONObject: job), 200)
            }
            return try await server.answer(request)
        }

        let store = ActionsStore(recoverPolls: 1, recoverInterval: .milliseconds(20), followInterval: .milliseconds(20))
        await store.load()
        let action = try XCTUnwrap(store.actions.first { $0.id == "filter-resume" })
        store.run(action)
        try await wait("unknown job ends") { !store.isRunning(action.id) && store.results[action.id] != nil }
        XCTAssertGreaterThanOrEqual(jobCalls, 2)
        XCTAssertEqual(store.results[action.id]?.state, .unknown)
        XCTAssertEqual(store.announced?.state, .unknown)
        XCTAssertEqual(store.announced?.failed, false)
    }

    func testAISwitchUnconfirmedVsRejectedAndSwitched() async throws {
        let server = SampleServer()
        let oldAI = try JSONSerialization.data(withJSONObject: SampleData.object(SampleData.aiJSON))
        var aiAnswer: Result<Data, Error> = .success(oldAI)
        var postError: Error = APIError.transport("lost", .networkConnectionLost)
        var checks = 0
        var failAfterFirstCheck = false
        APIClient.stand = { request in
            let path = request.url?.path ?? ""
            if request.httpMethod == "POST", path == "/api/v1/ai/provider" {
                throw postError
            }
            if request.httpMethod == "GET", path == "/api/v1/ai" {
                if checks == 0 && !failAfterFirstCheck {
                    return try await server.answer(request)
                }
                checks += 1
                if failAfterFirstCheck {
                    if checks == 1 { return (oldAI, 200) }
                    throw APIError.transport("still offline", .notConnectedToInternet)
                }
                return (try aiAnswer.get(), 200)
            }
            return try await server.answer(request)
        }

        let store = AIStore(confirmTimeout: 0.15, serverTimeout: 0.05, pollInterval: .milliseconds(25))
        await store.load()
        let gemini = try XCTUnwrap(store.status?.choices.first { $0.id == "gemini" })

        // Early check answers with old provider before serverTimeout, later checks fail -> unconfirmed
        checks = 0
        failAfterFirstCheck = true
        store.use(gemini)
        try await wait("early answer then offline is unconfirmed") { store.switching == nil }
        XCTAssertTrue(store.unconfirmed.contains("gemini"))
        XCTAssertTrue(store.refusals.isEmpty)
        failAfterFirstCheck = false

        // Offline error fails at once without polling
        postError = APIError.transport("Could not connect to the server.", .cannotConnectToHost)
        aiAnswer = .failure(APIError.transport("should not poll", .timedOut))
        checks = 1
        store.use(gemini)
        try await wait("offline fails immediately") { store.switching == nil }
        XCTAssertEqual(store.refusals["gemini"], "Could not connect to the server.")
        XCTAssertTrue(store.unconfirmed.isEmpty)

        // Poll answers with old provider after serverTimeout -> rejected
        postError = APIError.transport("lost", .networkConnectionLost)
        aiAnswer = .success(oldAI)
        store.use(gemini)
        try await wait("rejected finishes") { store.switching == nil }
        XCTAssertEqual(store.refusals["gemini"], "The connection dropped before the server answered.")
        XCTAssertTrue(store.unconfirmed.isEmpty)

        // Poll answers with new provider -> switched
        var switchedJSON = SampleData.object(SampleData.aiJSON)
        switchedJSON["provider"] = "gemini"
        aiAnswer = .success(try JSONSerialization.data(withJSONObject: switchedJSON))
        store.use(gemini)
        try await wait("switched finishes") { store.switching == nil }
        XCTAssertEqual(store.status?.provider, "gemini")
        XCTAssertTrue(store.unconfirmed.isEmpty)
        XCTAssertTrue(store.refusals.isEmpty)
    }

    func testSuggestedPlaces() throws {
        let list = try APIClient.decode(CaptureSuggestionList.self, from: Data(#"""
        {"suggestions":[{"id":"novel","label":"Add to your library","title":"The Lamp","detail":"Royal Road","icon":"books.vertical"},
        {"id":"watch","label":"Already on Emby","title":"The Film","icon":"film","done":true},{"id":"new","label":"Later kind"}]}
        """#.utf8)).suggestions
        XCTAssertEqual(list.map(\.about), ["The Lamp · Royal Road", "The Film", ""])
        XCTAssertEqual(list.map(\.isDone), [false, true, false])
    }

    func testWhatCanBeShared() {
        var link = CapturePayload()
        link.url = "https://example.com"
        XCTAssertTrue(link.suits("text") && link.suits("any"))
        XCTAssertFalse(link.suits("file"))
        var photo = CapturePayload()
        photo.add(.file("a.png", Data([1])))
        XCTAssertTrue(photo.suits("file"))
        XCTAssertFalse(photo.suits("text"))
        var film = CapturePayload()
        film.add(.tooLarge("film.mov"))
        XCTAssertTrue(film.isEmpty, "nothing to send, so nothing can be pressed")
        XCTAssertEqual(film.tooLarge, "film.mov")
    }
}

// MARK: Background work

extension GlanceTests {
    private func kind(_ id: String, in store: BackgroundStore) throws -> BackgroundWork.Kind {
        try XCTUnwrap(store.work?.work.first { $0.id == id })
    }

    func testBackgroundWorkShowsAChangeAtOnce() async throws {
        let store = BackgroundStore()
        await store.load()
        XCTAssertEqual(store.mode, "even")
        XCTAssertEqual(store.first, "")
        store.setMode("wild", lasting: "1h")
        store.turn(try kind("second", in: store), on: false)
        store.putFirst("spoilers")
        XCTAssertEqual(store.mode, "wild")
        XCTAssertFalse(store.isOn(try kind("second", in: store)))
        XCTAssertEqual(store.first, "spoilers")
        XCTAssertEqual(store.work?.mode, "even", "the server has not answered yet")
        try await wait("all three confirmed") { store.work?.first == "spoilers" }
        XCTAssertEqual(store.work?.mode, "wild")
        XCTAssertEqual(store.work?.modeBefore, "even")
        XCTAssertNotNil(store.work?.until)
        XCTAssertFalse(try kind("second", in: store).on)
        XCTAssertFalse(store.changingMode)
        XCTAssertEqual(store.refusals, [:])
    }

    func testBackgroundWorkGoesBackWhenRefused() async throws {
        let store = BackgroundStore()
        await store.load()
        store.turn(try kind("timeline", in: store), on: true)
        XCTAssertTrue(store.isOn(try kind("timeline", in: store)))
        try await wait("refused") { store.refused == 1 }
        let timeline = try kind("timeline", in: store)
        XCTAssertFalse(store.isOn(timeline))
        XCTAssertEqual(store.refusal(of: timeline), "The book server is not answering.")
        // tried again: the old reason keeps its place until the answer
        store.turn(timeline, on: true)
        XCTAssertTrue(store.isChanging(timeline))
        XCTAssertNotNil(store.refusal(of: timeline))
        try await wait("refused again") { store.refused == 2 }
        XCTAssertFalse(store.isChanging(timeline))
        // pressed twice: only the last counts
        let second = try kind("second", in: store)
        store.turn(second, on: false)
        store.turn(second, on: true)
        XCTAssertTrue(store.isOn(second))
        try await Task.sleep(nanoseconds: 1_500_000_000)
        XCTAssertTrue(store.isOn(try kind("second", in: store)))
    }

    /// The change was made, only its answer got lost.
    func testBackgroundWorkAfterALostAnswer() async throws {
        let server = SampleServer()
        var reachable = true
        APIClient.stand = { request in
            if request.httpMethod == "POST" {
                _ = try await server.answer(request)
                throw APIError.transport("The connection was lost.", .networkConnectionLost)
            }
            guard reachable else { throw APIError.transport("The request timed out.", .timedOut) }
            return try await server.answer(request)
        }
        let store = BackgroundStore()
        await store.load()
        store.setMode("wild", lasting: "1h")
        try await wait("asked how things are") { !store.changingMode }
        XCTAssertEqual(store.mode, "wild")
        XCTAssertEqual(store.refusals, [:])
        reachable = false
        store.setMode("off")
        try await wait("nobody answers") { store.refused == 1 }
        XCTAssertEqual(store.refusals[BackgroundStore.modeKey], "The connection was lost.")
        XCTAssertTrue(store.unsure.contains(BackgroundStore.modeKey))
        // the change had been made: the next look says so, and the red line goes
        reachable = true
        await store.load()
        XCTAssertEqual(store.refusals, [:])
    }

    func testAnOlderServerHasNoBackgroundWork() async throws {
        SampleMode.words = ["older"]
        let store = BackgroundStore()
        await store.load()
        XCTAssertTrue(store.unsupported)
        XCTAssertNil(store.work)
        XCTAssertNil(store.loadError)
    }

    func testBackgroundWorkInWords() async throws {
        let store = BackgroundStore()
        await store.load()
        let count = 1204.formatted(), all = 3120.formatted()
        XCTAssertEqual(try kind("second", in: store).progress, "\(count) of \(all) · 3 couldn’t be written")
        XCTAssertEqual(try kind("recaps", in: store).progress, "\(all) done")
        XCTAssertEqual(try kind("next", in: store).progress, "Up to date")
        XCTAssertNil(try kind("next", in: store).fraction)
        XCTAssertEqual(try kind("moods", in: store).progress, "40 of 71 · Off in the settings of the books app")
        let status = try await AppSettings.shared.client.ai()
        XCTAssertEqual(status.choices.first { $0.id == "gemini" }?.shares.map(\.background?.percent), [71, 88])
        XCTAssertEqual(status.choices.first { $0.id == "claude" }?.shares.count, 0, "a gateway that can't tell")
        // the least a server may send
        let least = #"{"mode":"off","line":"Off","modes":[],"work":[{"id":"a","name":"A","on":true}]}"#
        let work = try APIClient.decode(BackgroundWork.self, from: Data(least.utf8))
        XCTAssertNil(work.work[0].progress)
        let body = try JSONEncoder().encode(BackgroundChange(mode: "wild", lasting: "1h"))
        XCTAssertEqual(try JSONSerialization.jsonObject(with: body) as? [String: String], ["mode": "wild", "for": "1h"])
    }
}

// MARK: App check-up

extension GlanceTests {
    private func appFinding(_ id: String, in store: CheckupStore) throws -> AppFinding {
        try XCTUnwrap(store.checkup?.findings.first { $0.id == id })
    }

    func testCheckupIsOnHomeOnlyWhileNew() async throws {
        let status = try await AppSettings.shared.client.status()
        let store = CheckupStore()
        XCTAssertFalse(Findings.all(in: status, ai: nil, checkup: store.unseen).contains { $0.target == .checkup })
        await store.load()
        let note = try XCTUnwrap(Findings.all(in: status, ai: nil, checkup: store.unseen).first { $0.target == .checkup })
        XCTAssertEqual(note.level, .note, "not a problem of the server")
        XCTAssertEqual(note.title, "3 new findings in your apps, 1 serious")
        XCTAssertEqual(note.detail, "Undoing one tick removes the one before it too")
        store.markSeen()
        XCTAssertEqual(store.unseen.count, 0)
        let next = CheckupStore()
        await next.load()
        XCTAssertEqual(next.unseen.count, 0, "nor after the next launch")
        XCTAssertEqual(store.checkup?.progress, "68%")

        // serious finding listed second still leads the note, and older-timestamped additions are unseen
        let minor = AppFinding(id: "m1", app: "Reader", area: "Search", title: "Minor issue", kind: "Glitch",
                               serious: false, state: "new", foundAt: Date(), hasFix: false)
        let major = AppFinding(id: "m2", app: "Tasks", area: "Sync", title: "Major issue", kind: "Lost data",
                               serious: true, state: "new", foundAt: Date().addingTimeInterval(-3600), hasFix: true)
        let secondSerious = try XCTUnwrap(Findings.all(in: status, ai: nil, checkup: [minor, major]).first { $0.target == .checkup })
        XCTAssertEqual(secondSerious.title, "2 new findings in your apps, 1 serious")
        XCTAssertEqual(secondSerious.detail, "Major issue")
    }

    func testCheckupDecisionsWaitForServerAndAreOneWay() async throws {
        let store = CheckupStore()
        await store.load()
        let tick = try appFinding("s1", in: store)
        store.setMode("off")
        store.want(tick, true)
        store.setNotify(false)
        XCTAssertEqual(store.mode, "off")
        XCTAssertEqual(store.state(of: tick), CheckupStore.new, "finding decision stays open until confirmed")
        XCTAssertTrue(store.isChanging(tick.id))
        XCTAssertEqual(store.savingLabel(for: tick.id), "Want it")
        XCTAssertFalse(store.notify)
        XCTAssertEqual(store.checkup?.mode, "even", "the server has not answered yet")
        // a second tap while saving is ignored
        store.want(tick, false)
        try await wait("all confirmed") { store.checkup?.notify == false && !store.isChanging(tick.id) }
        XCTAssertEqual(store.checkup?.state, "off")
        XCTAssertNil(store.checkup?.nextAt)
        XCTAssertEqual(store.state(of: try appFinding("s1", in: store)), CheckupStore.wanted)
        XCTAssertNil(store.savingLabel(for: tick.id))
        // tapping "Want it" again is a one-way no-op; "Decide later" (nil) clears it
        store.want(try appFinding("s1", in: store), true)
        XCTAssertFalse(store.isChanging(tick.id))
        store.want(try appFinding("s1", in: store), nil)
        XCTAssertEqual(store.savingLabel(for: tick.id), "Decide later")
        try await wait("open again") { try! self.appFinding("s1", in: store).state == CheckupStore.new }
        XCTAssertEqual(store.refusals, [:])
        // the server refuses this one: it stays open and says why
        let search = try appFinding("f3", in: store)
        store.want(search, false)
        XCTAssertEqual(store.state(of: search), CheckupStore.new)
        try await wait("refused") { store.refused == 1 }
        XCTAssertEqual(store.state(of: search), CheckupStore.new)
        XCTAssertEqual(store.refusals["f3"], "The list could not be saved.")
        XCTAssertFalse(store.unsure.contains("f3"))
    }

    func testCheckupSeenByIDWithEarlierTimestampAndRefusalClearing() async throws {
        var extraFindings: [[String: Any]] = []
        let server = SampleServer()
        var reachable = true
        APIClient.stand = { request in
            if request.httpMethod == "POST", request.url?.path == "/api/v1/checkup" {
                _ = try await server.answer(request)
                throw APIError.transport("The request timed out.", .timedOut)
            }
            guard reachable else { throw APIError.transport("The request timed out.", .timedOut) }
            if request.httpMethod == "GET", request.url?.path == "/api/v1/checkup", !extraFindings.isEmpty {
                let (data, code) = try await server.answer(request)
                var obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
                var list = obj["findings"] as? [[String: Any]] ?? []
                list.append(contentsOf: extraFindings)
                obj["findings"] = list
                return (try JSONSerialization.data(withJSONObject: obj), code)
            }
            return try await server.answer(request)
        }
        let store = CheckupStore()
        await store.load()
        store.markSeen()
        XCTAssertEqual(store.unseen.count, 0)

        // A newly published finding with an older foundAt is still unseen
        let earlier = Date.iso8601Plain.string(from: Date().addingTimeInterval(-86_400))
        extraFindings = [["id": "late-older", "app": "Tasks", "area": "Sync", "title": "Backdated",
                          "kind": "Wrong result", "serious": false, "state": "new", "foundAt": earlier, "hasFix": true]]
        await store.load()
        XCTAssertEqual(store.unseen.map(\.id), ["late-older"])

        // and one that was fixed and is found again under its old id
        store.markSeen()
        await store.load()
        XCTAssertEqual(store.unseen.count, 0)
        extraFindings[0]["foundAt"] = Date.iso8601Plain.string(from: Date().addingTimeInterval(-60))
        await store.load()
        XCTAssertEqual(store.unseen.map(\.id), ["late-older"])

        // A lost decision marks unsure; a later load confirming it drops the refusal
        reachable = false
        let tick = try appFinding("s1", in: store)
        store.want(tick, true)
        try await wait("unsure refusal") { store.refused == 1 }
        XCTAssertTrue(store.unsure.contains("s1"))
        XCTAssertEqual(store.refusals["s1"], "The request timed out.")
        reachable = true
        await store.load()
        XCTAssertNil(store.refusals["s1"])
        XCTAssertFalse(store.unsure.contains("s1"))
    }

    func testCheckupFindingTexts() {
        let withFix = AppFinding(id: "1", app: "A", area: "B", title: "T", kind: "Bug", serious: false, state: "new", foundAt: Date(), hasFix: true)
        let withoutFix = AppFinding(id: "2", app: "A", area: "B", title: "T", kind: "Bug", serious: false, state: "new", foundAt: Date(), hasFix: false)
        let done = AppFinding(id: "3", app: "A", area: "B", title: "T", kind: "Bug", serious: false, state: "done", foundAt: Date(), hasFix: true)
        let gone = AppFinding(id: "4", app: "A", area: "B", title: "T", kind: "Bug", serious: false, state: "gone", foundAt: Date(), hasFix: true)
        let future = AppFinding(id: "5", app: "A", area: "B", title: "T", kind: "Bug", serious: false, state: "snoozed", foundAt: Date(), hasFix: nil)

        XCTAssertTrue(withFix.decisionFooter.contains("keeps the change for the next version"))
        XCTAssertTrue(withoutFix.decisionFooter.contains("no change is ready yet"))
        XCTAssertTrue(CheckupStore.canDecide(withFix))
        XCTAssertFalse(CheckupStore.canDecide(done))
        XCTAssertFalse(CheckupStore.canDecide(future))
        XCTAssertEqual(done.rowNote?.text, "Fixed in the app")
        XCTAssertEqual(gone.rowNote?.text, "Changed since it was found")
        XCTAssertNil(future.rowNote)
        XCTAssertEqual(future.closedNote, "Glance doesn’t know this status yet.")
    }

    func testCheckupDetailAndOlderServer() async throws {
        let store = CheckupStore()
        await store.load()
        for finding in try XCTUnwrap(store.checkup).findings { await store.loadDetail(finding.id) }
        XCTAssertEqual(store.detailErrors, [:])
        let lines = PatchLine.read(try XCTUnwrap(store.details["s1"]?.patch))
        XCTAssertEqual(lines.map(\.kind), [.file, .same, .removed, .added, .same])
        XCTAssertEqual(lines.map(\.text), ["TickLog.swift", "    mutating func undo(_ name: String) {", "        ticks[name] = nil", "        ticks[name]?.removeLast()", "    }"])
        await store.loadDetail("nothing")
        XCTAssertEqual(store.detailErrors["nothing"], "This finding is no longer there.")
        SampleMode.words = ["older"]
        await store.load()
        XCTAssertTrue(store.unsupported)
        XCTAssertNil(store.checkup)
        XCTAssertEqual(store.unseen.count, 0)
    }

    func testBookPoolSwitch() async throws {
        let server = SampleServer()
        var answer: ((URLRequest) async throws -> (Data, Int))?
        APIClient.stand = { request in
            if request.httpMethod == "POST", let answer { return try await answer(request) }
            return try await server.answer(request)
        }
        let store = BookPoolStore()
        XCTAssertFalse(store.isOn)
        await store.load()
        XCTAssertEqual(store.pool, BookPool(on: false, count: 9412, line: "Off, 9,412 novels kept"))
        store.turn(on: true)
        XCTAssertTrue(store.isOn, "shows at once")
        XCTAssertTrue(store.isChanging)
        try await wait("confirmed") { !store.isChanging }
        XCTAssertEqual(store.pool?.line, "9,412 novels to choose from")
        XCTAssertNil(store.refusal)
        // refused: it goes back and says why, until things are as they were wanted
        answer = { _ in (Data(#"{"error":"the collecting machine is not answering"}"#.utf8), 502) }
        store.turn(on: false)
        try await wait("refused") { !store.isChanging }
        XCTAssertTrue(store.isOn)
        XCTAssertEqual(store.refusal, "The collecting machine is not answering.")
        XCTAssertEqual(store.refused, 1)
        // the answer is lost but the change was made
        answer = { request in
            _ = try await server.answer(request)
            throw APIError.transport("The request timed out.", .timedOut)
        }
        store.turn(on: false)
        try await wait("made all the same") { !store.isChanging }
        XCTAssertFalse(store.isOn)
        XCTAssertNil(store.refusal)
        SampleMode.words = ["older"]
        await store.load()
        XCTAssertNil(store.pool, "an older server shows no row")
    }

    func testPatchLinesThatLookLikeHeaders() {
        let patch = "words\ndiff --git a/a b.swift b/a b.swift\n--- a/a b.swift\n+++ b/a b.swift\t\n@@ -1,2 +1,1 @@\n--- old\n+++ new\n@@ -9,1 +8,1 @@\n x\n\\ No newline at end of file\n"
        let lines = PatchLine.read(patch)
        XCTAssertEqual(lines.map(\.kind), [.file, .removed, .added, .gap, .same])
        XCTAssertEqual(lines[0].text, "a b.swift")
        XCTAssertEqual(lines[1].text, "-- old")

        let deletedAndMultiFile = """
        --- a/Old/Deleted.swift
        +++ /dev/null
        @@ -1,2 +0,0 @@
        -one
        -two
        --- a/Next/Added.swift\t2026-01-01
        +++ b/Next/Added.swift\t2026-01-01
        @@ -0,0 +1,1 @@
        +three
        """
        let multi = PatchLine.read(deletedAndMultiFile)
        XCTAssertEqual(multi.map(\.kind), [.file, .removed, .removed, .file, .added])
        XCTAssertEqual(multi.map(\.text), ["Deleted.swift", "one", "two", "Added.swift", "three"])
    }

    /// What the service sends, as its own tests print it.
    func testCheckupFromTheService() throws {
        let sent = #"{"mode":"even","modes":[{"id":"off","name":"Off","detail":"d"}],"state":"working","line":"Playing","nextAt":null,"looked":3,"total":3,"notify":true,"night":{"startedAt":"2026-12-29T02:00:00.00039124+05:30","running":true,"lines":["l"],"parts":[{"app":"A","area":"B","found":0}],"troubles":[]},"findings":[{"id":"f1","app":"A","area":"B","title":"T","kind":"Wrong result","serious":true,"state":"new","foundAt":"2026-12-29T02:00:00.00693553+05:30","hasFix":true}]}"#
        let checkup = try APIClient.decode(Checkup.self, from: Data(sent.utf8))
        XCTAssertEqual(checkup.progress, "100%")
        XCTAssertNil(try APIClient.decode(Checkup.self, from: Data(#"{"mode":"off","modes":[],"state":"off","line":"Off","nextAt":null,"looked":0,"total":0,"notify":true,"night":null,"findings":[]}"#.utf8)).progress)
        let body = try JSONEncoder().encode(CheckupChange(finding: "f1", want: "no"))
        XCTAssertEqual(try JSONSerialization.jsonObject(with: body) as? [String: String], ["finding": "f1", "want": "no"])
    }
}
