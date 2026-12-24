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
        for key in UserDefaults.standard.dictionaryRepresentation().keys where key.hasPrefix("pinnedActions") || key.hasPrefix("runsSeenUntil") { UserDefaults.standard.removeObject(forKey: key) }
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
    }

    func testUnknownEnumValuesAndUnreadableDecoding() throws {
        let job = try APIClient.decode(Job.self, from: Data(#"{"id":"j1","action":"a","state":"queued","started_at":"2026-10-03T12:00:00Z"}"#.utf8))
        XCTAssertEqual(job.state, .unknown)

        let backup = try APIClient.decode(BackupRun.self, from: Data(#"{"job":"daily","started_at":"2026-10-03T12:00:00Z","duration_s":10,"result":"skipped"}"#.utf8))
        XCTAssertEqual(backup.result, .unknown)

        let sideload = try APIClient.decode(SideloadJob.self, from: Data(#"{"id":"s1","app":"reader","state":"verifying","changed":false}"#.utf8))
        XCTAssertEqual(sideload.state, .unknown)

        XCTAssertThrowsError(try APIClient.decode(Status.self, from: Data(#"{"generated_at":"not-a-date"}"#.utf8))) { error in
            guard case APIError.unreadable = error else { return XCTFail("expected unreadable, got \(error)") }
        }
    }

    func testTransportCodesClassifyOfflineVsLostOrTimedOut() {
        XCTAssertTrue(URLError.Code.notConnectedToInternet.isOffline)
        XCTAssertFalse(URLError.Code.notConnectedToInternet.isLostOrTimedOut)
        XCTAssertTrue(URLError.Code.cannotConnectToHost.isOffline)
        XCTAssertTrue(URLError.Code.networkConnectionLost.isLostOrTimedOut)
        XCTAssertFalse(URLError.Code.networkConnectionLost.isOffline)
        XCTAssertTrue(URLError.Code.timedOut.isLostOrTimedOut)
        XCTAssertFalse(URLError.Code.timedOut.isOffline)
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

        let store = ActionsStore()
        await store.load()
        let action = try XCTUnwrap(store.actions.first { $0.id == "filter-resume" })

        // Offline error never reached the server
        runError = APIError.transport("The Internet connection appears to be offline.", .notConnectedToInternet)
        store.run(action, showOutput: true)
        try await wait("offline refusal") { !store.isRunning(action.id) && store.errors[action.id] != nil }
        XCTAssertEqual(store.errors[action.id], "The Internet connection appears to be offline.")
        XCTAssertNil(store.announced, "failure is already shown in the open sheet")
        store.shown = nil

        // Lost answer where recent jobs show it did not start
        runError = APIError.transport("timed out", .timedOut)
        recentOverride = []
        store.run(action)
        try await wait("uncertain refusal") { !store.isRunning(action.id) && store.errors[action.id] != nil }
        XCTAssertEqual(store.errors[action.id], "No answer from the server; it may have started.")
        store.dismissAnnouncement()

        // Lost answer where recent jobs show it is running
        let now = Date.iso8601Plain.string(from: Date())
        let runningJob: [String: Any] = ["id": "j-lost", "action": action.id, "state": "running", "started_at": now]
        recentOverride = [runningJob]
        jobOverride = runningJob
        store.run(action)
        try await wait("picked up as running") { (store.running[action.id] ?? nil)?.id == "j-lost" }
        XCTAssertNil(store.errors[action.id])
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
            return try await server.answer(request)
        }

        // First load never received recent jobs; a later lost start must not pick up an old job
        let earlier = Date.iso8601Plain.string(from: Date().addingTimeInterval(-3_600))
        let oldJob: [String: Any] = ["id": "j-old", "action": "filter-resume", "state": "succeeded", "started_at": earlier, "ended_at": earlier]
        jobsAnswer = .failure(APIError.transport("timed out", .timedOut))
        let coldStore = ActionsStore()
        await coldStore.load()
        let action = try XCTUnwrap(coldStore.actions.first { $0.id == "filter-resume" })

        runAnswer = .failure(APIError.transport("timed out", .timedOut))
        jobsAnswer = .success([oldJob])
        coldStore.run(action)
        try await wait("cold uncertain refusal") { !coldStore.isRunning(action.id) && coldStore.errors[action.id] != nil }
        XCTAssertEqual(coldStore.errors[action.id], "No answer from the server; it may have started.")
        XCTAssertNil(coldStore.results[action.id])
        XCTAssertEqual(coldStore.announced?.failed, true)

        // Two finished runs while recent jobs fail, then a lost third run must not pick up the first
        jobsAnswer = .success([])
        let store = ActionsStore()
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

        runAnswer = .failure(APIError.transport("timed out", .timedOut))
        jobsAnswer = .success([secondJob, firstJob])
        store.run(action)
        try await wait("third run uncertain refusal") { !store.isRunning(action.id) && store.errors[action.id] != nil }
        XCTAssertEqual(store.errors[action.id], "No answer from the server; it may have started.")
        XCTAssertEqual(store.results[action.id]?.id, "j-second")
        XCTAssertEqual(store.announced?.failed, true)
    }

    func testFollowDecodingErrorSaysUnreadable() async throws {
        let server = SampleServer()
        APIClient.stand = { request in
            let path = request.url?.path ?? ""
            if request.httpMethod == "GET", path.hasPrefix("/api/v1/jobs/") {
                return (Data("{}".utf8), 200)
            }
            return try await server.answer(request)
        }

        let store = ActionsStore()
        await store.load()
        let action = try XCTUnwrap(store.actions.first { $0.id == "filter-resume" })
        store.run(action)
        try await wait("unreadable error") { !store.isRunning(action.id) && store.errors[action.id] != nil }
        XCTAssertEqual(store.errors[action.id], APIError.unreadable.errorDescription)
    }

    func testAISwitchUnconfirmedVsRejectedAndSwitched() async throws {
        let server = SampleServer()
        var aiAnswer: Result<Data, Error>?
        APIClient.stand = { request in
            let path = request.url?.path ?? ""
            if request.httpMethod == "POST", path == "/api/v1/ai/provider" {
                throw APIError.transport("lost", .networkConnectionLost)
            }
            if request.httpMethod == "GET", path == "/api/v1/ai", let aiAnswer {
                return (try aiAnswer.get(), 200)
            }
            return try await server.answer(request)
        }

        let store = AIStore(confirmTimeout: 0.12, pollInterval: .milliseconds(30))
        await store.load()
        let gemini = try XCTUnwrap(store.status?.choices.first { $0.id == "gemini" })

        // All polls fail -> unconfirmed, not "Not switched"
        aiAnswer = .failure(APIError.transport("still offline", .notConnectedToInternet))
        store.use(gemini)
        try await wait("unconfirmed finishes") { store.switching == nil }
        XCTAssertTrue(store.unconfirmed.contains("gemini"))
        XCTAssertTrue(store.refusals.isEmpty)

        // Poll answers with old provider -> rejected
        aiAnswer = nil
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
