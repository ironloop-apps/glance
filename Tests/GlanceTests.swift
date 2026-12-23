import XCTest
@testable import Glance

@MainActor
final class GlanceTests: XCTestCase {
    override func setUp() async throws {
        SampleMode.isEnabled = true
        SampleMode.words = []
        for key in ["pinnedActions", "runsSeenUntil"] { UserDefaults.standard.removeObject(forKey: key) }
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
        XCTAssertEqual(words(401, "unauthorized"), "API key rejected")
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
        XCTAssertEqual(store.pinned.map(\.id), ["filter-pause-5", "filter-resume"], "the server's choice until the first change")
        store.togglePin("backup-now")
        XCTAssertEqual(store.pinned.map(\.id), ["filter-pause-5", "filter-resume", "backup-now"])
        store.togglePin("filter-pause-5")
        XCTAssertEqual(ActionsStore().isPinned("backup-now"), false, "nothing is pinned before the list is there")
        XCTAssertFalse(store.groups.contains { $0.name == "AI" }, "the AI tab does that")
    }

    func testSwitchingAI() async throws {
        let store = AIStore()
        await store.load()
        let choices = try XCTUnwrap(store.status?.choices)
        store.use(try XCTUnwrap(choices.first { $0.id == "claude" }))
        try await wait("the refusal") { store.switching == nil }
        XCTAssertEqual(store.refusals["claude"], "The test question timed out.")
        XCTAssertEqual(store.status?.provider, "oracle")
        store.use(try XCTUnwrap(choices.first { $0.id == "gemini" }))
        try await wait("the switch") { store.switching == nil }
        XCTAssertEqual(store.status?.provider, "gemini")
        XCTAssertTrue(store.refusals.isEmpty)
    }
}
