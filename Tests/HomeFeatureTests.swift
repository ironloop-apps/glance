#if canImport(UIKit)
import UIKit
#endif
import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import Glance

@MainActor
final class HomeFeatureTests: XCTestCase {
    override func setUp() async throws {
        SampleMode.isEnabled = true
        SampleMode.words = []
        let server = SampleServer()
        APIClient.stand = { try await server.answer($0) }
    }

    // MARK: Lenient decoding

    func testLenientDecodingHandlesMissingAndUnknownFields() async throws {
        // Empty object decodes with safe defaults
        let emptyProblem = try APIClient.decode(ProblemDetail.self, from: Data("{}".utf8))
        XCTAssertEqual(emptyProblem.state, .unknown)
        XCTAssertEqual(emptyProblem.confidence, .unknown)
        XCTAssertEqual(emptyProblem.kind, .unknown)
        XCTAssertTrue(emptyProblem.fixes.isEmpty)
        XCTAssertTrue(emptyProblem.checked.isEmpty)
        XCTAssertTrue(emptyProblem.log.isEmpty)

        // Unknown enum values and extra fields do not fail decoding
        let weirdProblemJSON = """
        {
          "kind": "container",
          "name": "worker",
          "state": "degraded",
          "title": "Worker slow",
          "cause": "High load",
          "confidence": "guessing",
          "since": "not-a-date",
          "extra_field": {"nested": 123},
          "checked": [{"label": "CPU"}, {"value": "90%"}],
          "fixes": [{"label": "Restart", "future_flag": true}]
        }
        """
        let weirdProblem = try APIClient.decode(ProblemDetail.self, from: Data(weirdProblemJSON.utf8))
        XCTAssertEqual(weirdProblem.kind, .unknown)
        XCTAssertEqual(weirdProblem.state, .unknown)
        XCTAssertEqual(weirdProblem.confidence, .unknown)
        XCTAssertEqual(weirdProblem.title, "Worker slow")
        XCTAssertNil(weirdProblem.since)
        XCTAssertEqual(weirdProblem.checked.count, 2)
        XCTAssertEqual(weirdProblem.fixes.count, 1)
        XCTAssertFalse(weirdProblem.fixes[0].recommended)
        XCTAssertFalse(weirdProblem.fixes[0].confirm)

        let emptyHistory = try APIClient.decode(HomeHistory.self, from: Data("{}".utf8))
        XCTAssertTrue(emptyHistory.events.isEmpty)

        let weirdHistory = try APIClient.decode(HomeHistory.self, from: Data(#"{"events":[{"kind":"sensor","name":"temp","to":"hot","extra":1}]}"#.utf8))
        XCTAssertEqual(weirdHistory.events.count, 1)
        XCTAssertEqual(weirdHistory.events[0].kind, .unknown)
        XCTAssertNil(weirdHistory.events[0].at)

        let emptyAsk = try APIClient.decode(AskResponse.self, from: Data("{}".utf8))
        XCTAssertEqual(emptyAsk.answer, "")
        XCTAssertTrue(emptyAsk.about.isEmpty)
        XCTAssertTrue(emptyAsk.checked.isEmpty)
        XCTAssertNil(emptyAsk.attributionLine)

        let partialAsk = try APIClient.decode(AskResponse.self, from: Data(#"{"answer":"All good.","about":[{"kind":"pod","name":"p1"}],"checked":["Services","Backups"],"by":"Gemini","extra":42}"#.utf8))
        XCTAssertEqual(partialAsk.about[0].kind, .unknown)
        XCTAssertEqual(partialAsk.about[0].displayTitle, "p1")
        XCTAssertEqual(partialAsk.attributionLine, "From services and backups · Gemini")
    }

    // MARK: Findings.subject

    func testFindingsSetsSubjectForAllFiveKindsAndNilOtherwise() async throws {
        let now = Date()
        let status = Status(
            generatedAt: now.addingTimeInterval(-3_600), // triggers "old" finding (nil subject)
            backup: Backup(
                last: nil,
                jobs: [BackupRun(job: "weekly", startedAt: now.addingTimeInterval(-3600), durationS: 100, result: .failed, snapshotId: nil, destinations: nil, addedPrimary: nil, addedB2: nil)],
                history: [],
                nextRun: nil,
                error: "backup error"
            ),
            services: Services(
                total: 2,
                running: 1,
                degraded: [Service(name: "scraper", state: "running", health: "unhealthy", status: "unhealthy", image: nil, project: nil, createdAt: nil, cpuPercent: nil, memUsage: nil, memLimit: nil)],
                error: "services error"
            ),
            system: SystemInfo(
                uptimeS: 1000,
                load1: 0.5,
                load5: 0.4,
                memTotal: 1000,
                memUsed: 500,
                disks: [Disk(mount: "storage", size: 1000, free: 50)],
                error: "system error"
            ),
            uptime: Uptime(
                total: 2,
                up: 1,
                monitors: [Monitor(name: "gateway", up: false, state: "down")],
                error: "uptime error"
            ),
            renewals: nil,
            hosts: [
                HostSystem(name: "nas", status: "down", cpuPercent: 0, memPercent: 0, diskPercent: 0, uptimeS: 0, load1: nil, tempC: nil),
                HostSystem(name: "backup-box", status: "up", cpuPercent: 10, memPercent: 20, diskPercent: 98, uptimeS: 100, load1: nil, tempC: nil),
            ],
            hostsError: "hosts error"
        )

        let findings = Findings.all(in: status, ai: nil, now: now)
        let subjects = Dictionary(uniqueKeysWithValues: findings.compactMap { f in f.subject.map { (f.id, $0) } })

        XCTAssertEqual(subjects["service-scraper"], ProblemSubject(kind: .service, name: "scraper"))
        XCTAssertEqual(subjects["monitor-gateway"], ProblemSubject(kind: .monitor, name: "gateway"))
        XCTAssertEqual(subjects["backup-weekly"], ProblemSubject(kind: .backup, name: "weekly"))
        XCTAssertEqual(subjects["disk-storage"], ProblemSubject(kind: .disk, name: "storage"))
        XCTAssertEqual(subjects["host-nas"], ProblemSubject(kind: .host, name: "nas"))
        XCTAssertEqual(subjects["host-disk-backup-box"], ProblemSubject(kind: .host, name: "backup-box"))

        for errorID in ["old", "services-error", "uptime-error", "backup-error", "system-error", "hosts-error"] {
            XCTAssertNil(findings.first { $0.id == errorID }?.subject, "\(errorID) should not have a problem subject")
        }
    }

    // MARK: Since line

    func testProblemSinceLineFormatting() async {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = calendar.date(from: DateComponents(year: 2026, month: 10, day: 3, hour: 16, minute: 0))!
        let today1405 = calendar.date(from: DateComponents(year: 2026, month: 10, day: 3, hour: 14, minute: 5))!
        let yesterday1405 = calendar.date(from: DateComponents(year: 2026, month: 10, day: 2, hour: 14, minute: 5))!

        let expectedToday = "Since \(today1405.formatted(date: .omitted, time: .shortened)) · 3rd time this week"
        XCTAssertEqual(ProblemDetail(since: today1405, timesThisWeek: 3).sinceLine(now: now, calendar: calendar), expectedToday)

        XCTAssertEqual(
            ProblemDetail(since: today1405, timesThisWeek: 1).sinceLine(now: now, calendar: calendar),
            "Since \(today1405.formatted(date: .omitted, time: .shortened))"
        )

        XCTAssertEqual(
            ProblemDetail(since: yesterday1405, timesThisWeek: 2).sinceLine(now: now, calendar: calendar),
            "Since \(DateText.inline(yesterday1405, now: now, calendar: calendar)) · 2nd time this week"
        )

        XCTAssertEqual(ProblemDetail(timesThisWeek: 11).sinceLine(now: now, calendar: calendar), "11th time this week")
        XCTAssertEqual(ProblemDetail(timesThisWeek: 21).sinceLine(now: now, calendar: calendar), "21st time this week")
        XCTAssertEqual(ProblemDetail(timesThisWeek: 22).sinceLine(now: now, calendar: calendar), "22nd time this week")
        XCTAssertEqual(ProblemDetail(timesThisWeek: 23).sinceLine(now: now, calendar: calendar), "23rd time this week")
        XCTAssertNil(ProblemDetail().sinceLine(now: now, calendar: calendar))
    }

    // MARK: Fix follow-up state machine

    func testFixFollowUpStateMachineTransitions() async {
        let fix = ProblemFix(service: "scraper", label: "Restart scraper", recommended: true, confirm: true)

        // 1. Fixed at 3rd check
        var fixedMachine = FixFollowUp()
        XCTAssertTrue(fixedMachine.start(fix))
        XCTAssertFalse(fixedMachine.start(fix), "cannot start twice while working")
        XCTAssertTrue(fixedMachine.fixTriggered(succeeded: true, uncertain: false, error: nil))
        XCTAssertEqual(fixedMachine.receiveCheck(.success(ProblemDetail(state: .warning)), elapsed: 3), .continueWaiting)
        XCTAssertEqual(fixedMachine.receiveCheck(.success(ProblemDetail(state: .warning)), elapsed: 8), .continueWaiting)
        XCTAssertEqual(fixedMachine.receiveCheck(.success(ProblemDetail(state: .fine)), elapsed: 13), .continueWaiting, "fine once could be the moment before it crashes again")
        XCTAssertEqual(fixedMachine.receiveCheck(.success(ProblemDetail(state: .broken)), elapsed: 18), .continueWaiting)
        XCTAssertEqual(fixedMachine.receiveCheck(.success(ProblemDetail(state: .fine)), elapsed: 23), .continueWaiting)
        XCTAssertEqual(fixedMachine.receiveCheck(.failure(APIError.transport("timeout", .timedOut)), elapsed: 33), .continueWaiting)
        XCTAssertEqual(fixedMachine.receiveCheck(.success(ProblemDetail(state: .fine)), elapsed: 38), .doneFixed)
        XCTAssertEqual(fixedMachine.phase, .fixed(fix))
        XCTAssertFalse(fixedMachine.isWorking)

        // 2. Never fixed
        var neverMachine = FixFollowUp()
        XCTAssertTrue(neverMachine.start(fix))
        XCTAssertTrue(neverMachine.fixTriggered(succeeded: true, uncertain: false, error: nil))
        XCTAssertEqual(neverMachine.receiveCheck(.success(ProblemDetail(state: .broken)), elapsed: 40, maxWait: 90), .continueWaiting)
        XCTAssertEqual(neverMachine.receiveCheck(.success(ProblemDetail(state: .broken)), elapsed: 90, maxWait: 90), .doneNotFixed)
        XCTAssertEqual(neverMachine.phase, .notFixed(fix, reason: nil))

        // 3. Request fails (definitive trigger refusal, and poll failure past deadline)
        var triggerFailedMachine = FixFollowUp()
        XCTAssertTrue(triggerFailedMachine.start(fix))
        XCTAssertFalse(triggerFailedMachine.fixTriggered(succeeded: false, uncertain: false, error: "Docker down"))
        XCTAssertEqual(triggerFailedMachine.phase, .notFixed(fix, reason: "Docker down"))

        var pollFailedMachine = FixFollowUp()
        XCTAssertTrue(pollFailedMachine.start(fix))
        XCTAssertTrue(pollFailedMachine.fixTriggered(succeeded: false, uncertain: true, error: nil))
        XCTAssertEqual(pollFailedMachine.receiveCheck(.failure(APIError.transport("timeout", .timedOut)), elapsed: 10, maxWait: 90), .continueWaiting)
        XCTAssertEqual(pollFailedMachine.receiveCheck(.failure(APIError.transport("timeout", .timedOut)), elapsed: 95, maxWait: 90), .doneNotFixed)
        XCTAssertEqual(pollFailedMachine.phase, .notFixed(fix, reason: "timeout"))
    }

    func testBreakingAgainAndStartingSlowly() async {
        let fix = ProblemFix(service: "scraper", label: "Restart scraper", recommended: true, confirm: false)
        var machine = FixFollowUp()
        machine.start(fix)
        machine.fixTriggered(succeeded: true, uncertain: false, error: nil)
        XCTAssertEqual(machine.receiveCheck(.success(ProblemDetail(state: .warning)), elapsed: 100, maxWait: 90), .continueWaiting)
        XCTAssertEqual(machine.receiveCheck(.success(ProblemDetail(state: .fine)), elapsed: 120, maxWait: 90), .continueWaiting)
        XCTAssertEqual(machine.receiveCheck(.success(ProblemDetail(state: .fine)), elapsed: 135, maxWait: 90), .doneFixed)
        machine.noticed(ProblemDetail(state: .fine))
        XCTAssertEqual(machine.phase, .fixed(fix))
        machine.noticed(ProblemDetail(state: .broken))
        XCTAssertEqual(machine.phase, .idle, "it must not say Working again about something broken")
        XCTAssertNil(ProblemDetail(state: .fine, timesThisWeek: 3).sinceLine())
    }

    func testProblemStoreFixedAtThirdCheckNeverFixedFailsAndLeftAndBack() async throws {
        let subject = ProblemSubject(kind: .service, name: "scraper")
        let fix = ProblemFix(service: "scraper", label: "Restart scraper", recommended: true, confirm: true)
        var checkCount = 0
        var problemResponses: [Result<ProblemDetail, Error>] = []
        var restartError: Error?
        let baseServer = SampleServer()

        APIClient.stand = { request in
            let path = request.url?.path ?? ""
            if request.httpMethod == "POST", path == "/api/v1/services/scraper/restart" {
                if let restartError { throw restartError }
                return (Data(), 204)
            }
            if request.httpMethod == "GET", path == "/api/v1/house/problem" {
                if !problemResponses.isEmpty {
                    let next = problemResponses[min(checkCount, problemResponses.count - 1)]
                    checkCount += 1
                    switch next {
                    case .success(let detail):
                        let obj: [String: Any] = [
                            "kind": detail.kind.rawValue,
                            "name": detail.name,
                            "state": detail.state.rawValue,
                            "title": detail.title,
                            "cause": detail.cause,
                            "confidence": detail.confidence.rawValue,
                        ]
                        return (try JSONSerialization.data(withJSONObject: obj), 200)
                    case .failure(let error):
                        throw error
                    }
                }
            }
            return try await baseServer.answer(request)
        }

        // Fixed at 3rd check, plus leaving and coming back preserves store state
        let services = ServicesStore()
        let actions = ActionsStore()
        let store = ProblemStore(
            services: services,
            actions: actions,
            initialDelay: .milliseconds(10),
            pollInterval: .milliseconds(10),
            maxWait: 5,
            staysFine: 0
        )
        await store.load(subject)
        checkCount = 0
        problemResponses = [
            .success(ProblemDetail(kind: .service, name: "scraper", state: .warning, title: "Starting", cause: "Still starting.", confidence: .sure)),
            .success(ProblemDetail(kind: .service, name: "scraper", state: .warning, title: "Starting", cause: "Still starting.", confidence: .sure)),
            .success(ProblemDetail(kind: .service, name: "scraper", state: .fine, title: "Healthy", cause: "Passing checks.", confidence: .sure)),
        ]
        store.applyFix(fix, for: subject)
        XCTAssertTrue(store.isFixing(subject), "leaving the page still keeps fix running in store")
        // Simulates leaving ProblemView and coming back while polling
        await store.load(subject)
        XCTAssertTrue(store.isFixing(subject))
        await store.waitForFix(subject)
        XCTAssertEqual(store.entry(for: subject).followUp.phase, .fixed(fix))
        XCTAssertEqual(store.entry(for: subject).detail?.state, .fine)

        // Never fixed past maxWait
        let neverStore = ProblemStore(
            services: ServicesStore(),
            actions: ActionsStore(),
            initialDelay: .milliseconds(10),
            pollInterval: .milliseconds(15),
            maxWait: 0.03
        )
        checkCount = 0
        problemResponses = Array(
            repeating: .success(ProblemDetail(kind: .service, name: "scraper", state: .broken, title: "Still broken", cause: "Port 8080 closed.", confidence: .sure)),
            count: 10
        )
        neverStore.applyFix(fix, for: subject)
        await neverStore.waitForFix(subject)
        XCTAssertEqual(neverStore.entry(for: subject).followUp.phase, .notFixed(fix, reason: nil))
        XCTAssertEqual(neverStore.entry(for: subject).detail?.cause, "Port 8080 closed.")

        // Request fails when triggering fix
        restartError = APIError.server(502, "Docker not answering.")
        let failStore = ProblemStore(
            services: ServicesStore(),
            actions: ActionsStore(),
            initialDelay: .milliseconds(10),
            pollInterval: .milliseconds(10),
            maxWait: 1
        )
        failStore.applyFix(fix, for: subject)
        await failStore.waitForFix(subject)
        if case .notFixed(_, let reason) = failStore.entry(for: subject).followUp.phase {
            XCTAssertEqual(reason, "scraper: Docker not answering.")
        } else {
            XCTFail("expected notFixed when restart fails")
        }
    }

    // MARK: Routes

    func testProblemAndAskRoutes() async throws {
        XCTAssertEqual(Route(url: try XCTUnwrap(URL(string: "glance://ask"))), .ask)
        XCTAssertEqual(Route(url: try XCTUnwrap(URL(string: "glance://ask/"))), .ask)
        XCTAssertNil(Route(url: try XCTUnwrap(URL(string: "glance://ask/extra"))))

        XCTAssertEqual(
            Route(url: try XCTUnwrap(URL(string: "glance://problem/service/scraper"))),
            .problem(ProblemSubject(kind: .service, name: "scraper"))
        )
        XCTAssertEqual(
            Route(url: try XCTUnwrap(URL(string: "glance://problem/monitor/My%20Monitor_1.a-b"))),
            .problem(ProblemSubject(kind: .monitor, name: "My Monitor_1.a-b"))
        )
        XCTAssertEqual(
            Route(url: try XCTUnwrap(URL(string: "glance://problem/backup/weekly"))),
            .problem(ProblemSubject(kind: .backup, name: "weekly"))
        )
        XCTAssertEqual(
            Route(url: try XCTUnwrap(URL(string: "glance://problem/disk/storage"))),
            .problem(ProblemSubject(kind: .disk, name: "storage"))
        )
        XCTAssertEqual(
            Route(url: try XCTUnwrap(URL(string: "glance://problem/host/box-1"))),
            .problem(ProblemSubject(kind: .host, name: "box-1"))
        )

        let maxName = String(repeating: "a", count: 80)
        XCTAssertEqual(
            Route(url: try XCTUnwrap(URL(string: "glance://problem/service/\(maxName)"))),
            .problem(ProblemSubject(kind: .service, name: maxName))
        )
        let tooLong = String(repeating: "a", count: 81)
        XCTAssertNil(Route(url: try XCTUnwrap(URL(string: "glance://problem/service/\(tooLong)"))))
        XCTAssertNil(Route(url: try XCTUnwrap(URL(string: "glance://problem/pod/scraper"))))
        XCTAssertNil(Route(url: try XCTUnwrap(URL(string: "glance://problem/service/a/b"))))
        XCTAssertNil(Route(url: try XCTUnwrap(URL(string: "glance://problem/service/foo%2Fbar"))))
        XCTAssertNil(Route(url: try XCTUnwrap(URL(string: "glance://problem/service/bad@name"))))
        XCTAssertNil(Route(url: try XCTUnwrap(URL(string: "glance://problem/service/"))))
        XCTAssertNil(Route(url: try XCTUnwrap(URL(string: "glance://problem/service/%20%20"))))
    }

    // MARK: Event sentences

    func testHistoryEventSentences() async {
        XCTAssertEqual(HomeHistoryEvent(at: nil, kind: .service, name: "Emby", from: "fine", to: "broken").sentence, "Emby stopped working")
        XCTAssertEqual(HomeHistoryEvent(at: nil, kind: .service, name: "Emby", from: "broken", to: "fine").sentence, "Emby works again")
        XCTAssertEqual(HomeHistoryEvent(at: nil, kind: .monitor, name: "dns", from: "up", to: "down").sentence, "dns stopped working")
        XCTAssertEqual(HomeHistoryEvent(at: nil, kind: .monitor, name: "dns", from: "down", to: "pending").sentence, "dns stopped answering")
        XCTAssertEqual(HomeHistoryEvent(at: nil, kind: .backup, name: "weekly", from: "ok", to: "partial").sentence, "Weekly backup was incomplete")
        XCTAssertEqual(HomeHistoryEvent(at: nil, kind: .backup, name: "daily", from: "failed", to: "ok").sentence, "Daily backup works again")
        XCTAssertEqual(HomeHistoryEvent(at: nil, kind: .disk, name: "storage", from: "fine", to: "warning").sentence, "Storage disk ran low on space")
        XCTAssertEqual(HomeHistoryEvent(at: nil, kind: .disk, name: "storage", from: "warning", to: "fine").sentence, "Storage disk has space again")
        XCTAssertEqual(HomeHistoryEvent(at: nil, kind: .host, name: "nas", from: "up", to: "down").sentence, "nas stopped reporting")
        XCTAssertEqual(HomeHistoryEvent(at: nil, kind: .host, name: "nas", from: "down", to: "up").sentence, "nas is back up")
    }

    // MARK: AskStore & Older server 404

    func testAskStoreSuggestionsEarlierLimitAndOlderServer() async throws {
        let problemFinding = Finding(
            id: "service-scraper",
            level: .broken,
            title: "scraper is unhealthy",
            detail: "",
            target: .service("scraper"),
            subject: ProblemSubject(kind: .service, name: "scraper")
        )
        XCTAssertEqual(AskStore.suggestions(for: []), [
            "Did last night's backup work?",
            "What broke this week?",
            "Why is Emby slow?",
            "Is anything using too much memory?",
        ])
        XCTAssertEqual(AskStore.suggestions(for: [problemFinding]).first, "Why is scraper down?")

        var capturedEarlierCounts: [Int] = []
        let baseServer = SampleServer()
        APIClient.stand = { request in
            if request.httpMethod == "POST", request.url?.path == "/api/v1/house/ask",
               let body = request.httpBody,
               let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
               let earlier = obj["earlier"] as? [[String: Any]] {
                capturedEarlierCounts.append(earlier.count)
            }
            return try await baseServer.answer(request)
        }

        let store = AskStore()
        for n in 1...5 {
            store.ask("Question \(n)")
            while store.isAsking { try await Task.sleep(nanoseconds: 20_000_000) }
        }
        XCTAssertEqual(capturedEarlierCounts, [0, 1, 2, 3, 3])
        XCTAssertEqual(store.turns.count, 5)
        store.clear()
        XCTAssertTrue(store.turns.isEmpty)

        // 404 with JSON error is NOT treated as older unsupported server
        APIClient.stand = { _ in (Data(#"{"error":"No such service."}"#.utf8), 404) }
        let problemStore = ProblemStore()
        await problemStore.load(ProblemSubject(kind: .service, name: "missing"))
        XCTAssertFalse(problemStore.unsupported)
        XCTAssertEqual(problemStore.entry(for: ProblemSubject(kind: .service, name: "missing")).loadError, "No such service.")

        // 404 with no JSON error marks older server unsupported
        SampleMode.words = ["older"]
        APIClient.stand = { try await baseServer.answer($0) }
        let history = HistoryStore()
        await history.load()
        XCTAssertTrue(history.unsupported)
        await problemStore.load(ProblemSubject(kind: .service, name: "scraper"))
        XCTAssertTrue(problemStore.unsupported)
        store.ask("What broke?")
        while store.isAsking { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertTrue(store.unsupported)
    }

    func testAnOlderAnswerIsNotShownAfterANewerOne() {
        var order = InOrder()
        let first = order.ask(), second = order.ask()
        XCTAssertTrue(order.isNews(second))
        XCTAssertFalse(order.isNews(first))
        XCTAssertFalse(order.isCurrent(first))
        XCTAssertTrue(order.isCurrent(order.ask()))
        XCTAssertTrue(order.isNews(order.ask()))
    }
}

final class BuyTests: XCTestCase {
    func testAnswerIsRead() throws {
        let list = try APIClient.decode(BuyList.self, from: Data(#"""
        {"checks":[{"id":"1","at":"2027-01-01T14:50:29Z","state":"done","title":"Drive","link":"https://www.shop.in/x","answer":
          {"product":"Drive","verdict":"wait","headline":"Dear.","price":{"level":"high","now":"₹1"},"good":null,"complaints":["a"],"others":[],"sources":[{"title":"s","url":"https://www.shop.in/x"},{"title":"bad","url":"glance://action/x"}]}},
          {"id":"2","at":"2027-01-01T14:50:29Z","state":"working","title":"A picture","photo":true}],"things":"a PC"}
        """#.utf8))
        let answer = try XCTUnwrap(list.checks[0].answer)
        XCTAssertEqual(answer.advice, .wait)
        XCTAssertEqual(answer.level, .high)
        XCTAssertEqual(answer.sources?.first?.site, "shop.in")
        XCTAssertNil(answer.sources?.last?.page, "only web pages are opened")
        XCTAssertNil(list.checks[1].answer)
        XCTAssertNil(list.checks[1].page)
        XCTAssertEqual(list.things, "a PC")
    }

    func testUnknownWordsAreNoCrash() throws {
        let answer = try JSONDecoder().decode(BuyAnswer.self, from: Data(#"{"product":"p","verdict":"maybe","headline":"h","price":{"level":"odd"}}"#.utf8))
        XCTAssertEqual(answer.advice, .unsure)
        XCTAssertEqual(answer.level, .unknown)
    }

    #if canImport(UIKit)
    func testPictureIsMadeSmall() throws {
        let big = UIGraphicsImageRenderer(size: .init(width: 1500, height: 2500)).pngData { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 1500, height: 2500))
        }
        let small = try XCTUnwrap(Picture.small(big, side: 800))
        XCTAssertEqual(Array(small.prefix(2)), [0xFF, 0xD8], "a JPEG")
        XCTAssertEqual(try XCTUnwrap(UIImage(data: small)).size.height, 800, accuracy: 1)
        XCTAssertNil(Picture.small(Data("words".utf8)))
    }
    #endif

    func testLink() throws {
        XCTAssertEqual(Route(url: try XCTUnwrap(URL(string: "glance://buy"))), .buy)
    }
}
