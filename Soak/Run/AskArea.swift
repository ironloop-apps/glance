import Foundation
@testable import Glance

/// Ask your home: questions, answers for an older question, clear while waiting, error and retry.
@MainActor
final class AskArea: Area {
    static let title = "Ask"

    // 0: normal server, 1: older server
    static let setup = [2]

    enum Do: Int, CaseIterable {
        case ask, askBlank, askLong, deliver, cancel, clear, retry, toggleOlderServer, checkSuggestions
    }

    static let ops: [Op] = Do.allCases.map { d in
        switch d {
        case .ask: Op(name: "ask", weight: 24, a: 4, kind: "ask", choosesFirst: true)
        case .askBlank: Op(name: "askBlank", weight: 6, kind: "blank")
        case .askLong: Op(name: "askLong", weight: 6, kind: "long")
        case .deliver: Op(name: "deliver", weight: 28, a: 5, kind: "deliver")
        case .cancel: Op(name: "cancel", weight: 10, kind: "cancel")
        case .clear: Op(name: "clear", weight: 10, kind: "clear")
        case .retry: Op(name: "retry", weight: 10, kind: "retry")
        case .toggleOlderServer: Op(name: "toggleOlderServer", weight: 4, a: 2, kind: "older")
        case .checkSuggestions: Op(name: "checkSuggestions", weight: 4, a: 2, kind: "suggestions")
        }
    }

    private var net = Net()
    private var store: AskStore!
    private var stage: Stage!
    private var olderServer = false
    private var questionCounter = 0

    /// Tracks which question text belongs to each flight id so late/stale answers can be detected.
    private var flightQuestion: [Int: String] = [:]
    private var cancelledOrClearedIDs: Set<Int> = []
    /// Keeps uncancelled flights separately if needed, plus tracks last asked question.
    private var activeQuestion: String?

    init() {}

    func cleanup() {
        net.uninstall()
    }

    func play(_ s: Situation, on stage: Stage) async {
        self.stage = stage
        stage.begin(seed: 307)
        net.install(baseURL: "https://ask-\(stage.nextUUID().uuidString).example.com")
        store = AskStore()
        olderServer = s.setup[0] == 1
        questionCounter = 0
        flightQuestion = [:]
        cancelledOrClearedIDs = []
        activeQuestion = nil

        stage.say("Ask started\(olderServer ? " (older server)" : "")")
        for (i, step) in s.steps.enumerated() {
            stage.step = i
            stage.pass(3)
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
        for _ in 0..<15 {
            await net.pump(rounds: 3)
            if !store.isAsking && net.flights.isEmpty { break }
        }
        net.autoRespond = nil
    }

    func checkEnd() {
        stage.check("ask.settled", !store.isAsking,
                    "Once all answers arrive, Ask is no longer waiting",
                    expected: "not asking", got: "still asking")
        for turn in store.turns {
            stage.check("ask.turnSettled", turn.status != .asking,
                        "No turn stays stuck asking once all answers arrive",
                        expected: "answered or failed", got: "asking")
        }
    }

    private func autoReply(_ f: Flight) -> NetResult {
        if olderServer { return Net.text(404, "404 page not found") }
        let q = f.body["question"] as? String ?? ""
        return Net.json([
            "answer": "Answer for \(q)",
            "about": [["kind": "service", "name": "scraper", "title": "scraper"]],
            "checked": ["Services"],
            "by": "Gemini",
        ])
    }

    private func perform(_ s: Step) async {
        switch Do(rawValue: s.op) {
        case .ask:
            questionCounter += 1
            let topics = ["Why is scraper down?", "Did backup work?", "What broke?", "How is disk space?"]
            let q = "\(topics[s.a % topics.count]) (#\(questionCounter))"
            let wasAsking = store.isAsking
            let flightsBefore = net.flights.count
            let turnsBefore = store.turns.count
            store.ask(q)
            if wasAsking {
                await net.pump()
                stage.check("ask.secondWhileAskingIgnored", store.turns.count == turnsBefore && net.flights.count == flightsBefore,
                            "Asking a second question while waiting for an answer is ignored",
                            expected: "\(turnsBefore) turns", got: "\(store.turns.count) turns")
                stage.say("tries asking while still waiting (ignored)")
            } else {
                await net.waitUntil { !self.net.flights.isEmpty }
                if let f = net.flights.last {
                    flightQuestion[f.id] = q
                    checkEarlier(flight: f, beforeTurnCount: turnsBefore)
                }
                activeQuestion = q
                stage.check("ask.entersAsking", store.isAsking && store.turns.last?.status == .asking,
                            "Asking a question marks the conversation as asking",
                            expected: "isAsking true", got: "isAsking \(store.isAsking)")
                stage.say("asks: \(q)")
            }

        case .askBlank:
            let turnsBefore = store.turns.count
            let flightsBefore = net.flights.count
            store.ask("   \n\t  ")
            await net.pump()
            stage.check("ask.blankIgnored", store.turns.count == turnsBefore && net.flights.count == flightsBefore,
                        "Blank questions are ignored",
                        expected: "no new turn", got: "added turn")
            stage.say("submits blank question (ignored)")

        case .askLong:
            guard !store.isAsking else { return }
            questionCounter += 1
            let q = "#\(questionCounter)-" + String(repeating: "x", count: 525)
            store.ask(q)
            await net.waitUntil { !self.net.flights.isEmpty }
            if let last = store.turns.last {
                stage.check("ask.maxCharacters", last.question.count == AskStore.maxCharacters,
                            "Questions longer than 500 characters are cut to 500 characters",
                            expected: "500 chars", got: "\(last.question.count) chars")
                if let f = net.flights.last { flightQuestion[f.id] = last.question }
                activeQuestion = last.question
            }
            stage.say("asks 525+ char question (trimmed to 500)")

        case .deliver:
            await deliverNext(mode: s.a)

        case .cancel:
            guard store.isAsking else { return }
            for f in net.flights { cancelledOrClearedIDs.insert(f.id) }
            let countBefore = store.turns.count
            store.cancel()
            await net.pump()
            stage.check("ask.cancelRemovesAsking", !store.isAsking && store.turns.count == max(0, countBefore - 1),
                        "Stopping a question in flight removes only the waiting turn",
                        expected: "not asking, \(max(0, countBefore - 1)) turns", got: "asking=\(store.isAsking), \(store.turns.count) turns")
            activeQuestion = nil
            stage.say("cancels waiting question")

        case .clear:
            for f in net.flights { cancelledOrClearedIDs.insert(f.id) }
            store.clear()
            await net.pump()
            stage.check("ask.clearWhileWaiting", !store.isAsking && store.turns.isEmpty,
                        "Clearing Ask removes all turns and stops any waiting question",
                        expected: "empty and not asking", got: "turns=\(store.turns.count) asking=\(store.isAsking)")
            activeQuestion = nil
            stage.say("clears conversation")

        case .retry:
            guard !store.isAsking,
                  let idx = store.turns.firstIndex(where: { if case .failed = $0.status { return true }; return false }) else { return }
            let turn = store.turns[idx]
            store.retry(turn.id)
            await net.waitUntil { !self.net.flights.isEmpty }
            stage.check("ask.retryStartsAsking", store.isAsking && store.turns[idx].status == .asking,
                        "Retrying a failed question sets that turn back to asking",
                        expected: "asking", got: "\(store.turns[idx].status)")
            if let f = net.flights.last {
                flightQuestion[f.id] = turn.question
                checkEarlier(flight: f, beforeTurnCount: idx)
            }
            activeQuestion = turn.question
            stage.say("retries failed question: \(turn.question)")

        case .toggleOlderServer:
            olderServer.toggle()
            for f in net.takeAll() { f.cancel() }
            store = AskStore()
            activeQuestion = nil
            stage.say(olderServer ? "switches to an older server (404)" : "switches to a server supporting Ask")

        case .checkSuggestions:
            let finding = Glance.Finding(
                id: "service-scraper",
                level: s.a == 0 ? .broken : .note,
                title: "scraper",
                detail: "",
                target: .service("scraper"),
                subject: ProblemSubject(kind: .service, name: "scraper")
            )
            let list = AskStore.suggestions(for: [finding])
            if s.a == 0 {
                stage.check("ask.suggestionBrokenFirst", list.first == "Why is scraper down?",
                            "A broken service becomes the first Ask suggestion",
                            expected: "Why is scraper down?", got: list.first ?? "nil")
            } else {
                stage.check("ask.suggestionNoteIgnored", list.first == "Did last night's backup work?",
                            "A quiet note does not change the default Ask suggestions",
                            expected: "Did last night's backup work?", got: list.first ?? "nil")
            }
            stage.say("checks Ask suggestions")

        case .none:
            break
        }
    }

    private func checkEarlier(flight: Flight, beforeTurnCount: Int) {
        let earlier = flight.body["earlier"] as? [[String: Any]] ?? []
        let expectedTurns = AskStore.earlier(from: store.turns[..<beforeTurnCount])
        stage.check("ask.earlierCap", earlier.count <= AskStore.maxEarlier && earlier.count == expectedTurns.count,
                    "Ask sends at most 3 prior answered turns from before the question",
                    expected: "\(expectedTurns.count) (<= 3)", got: "\(earlier.count)")
    }

    private func deliverNext(mode: Int) async {
        guard let flight = net.takeFirst() else { return }
        let q = flightQuestion[flight.id] ?? ""
        let wasCancelled = cancelledOrClearedIDs.contains(flight.id)
        let turnsBefore = store.turns

        switch mode % 5 {
        case 0, 1:
            let resp = Net.json([
                "answer": "Answer for \(q)",
                "about": [["kind": "service", "name": "scraper", "title": "scraper"]],
                "checked": ["Services", "Backups"],
                "by": "Gemini",
            ])
            flight.resume(with: resp)
            if wasCancelled {
                await net.pump()
                stage.check("ask.staleAnswerIgnored", store.turns == turnsBefore,
                            "An answer arriving for an older cancelled or cleared question is ignored",
                            expected: "turns unchanged", got: "turns changed")
            } else {
                await net.waitUntil { !self.store.isAsking }
                let matching = store.turns.last(where: { $0.question == q })
                if case .answered(let r)? = matching?.status {
                    stage.check("ask.answerMatchesQuestion", r.answer == "Answer for \(q)",
                                "The answer shown belongs to the question that was asked",
                                expected: "Answer for \(q)", got: r.answer)
                } else {
                    stage.check("ask.answerReceived", false,
                                "An answer delivered for the waiting question marks it answered",
                                expected: "answered", got: "\(String(describing: matching?.status))")
                }
            }
            stage.say("delivers answer for \(q)\(wasCancelled ? " (stale, must be ignored)" : "")")

        case 2:
            flight.resume(with: Net.json(["error": "Another question is already being answered."], code: 429))
            if !wasCancelled {
                await net.waitUntil { !self.store.isAsking }
                let isFailed: Bool = {
                    if case .failed? = store.turns.last(where: { $0.question == q })?.status { return true }
                    return false
                }()
                stage.check("ask.errorMarksFailed", isFailed && !store.isAsking,
                            "A server error marks the question failed so it can be retried",
                            expected: "failed, not asking", got: "asking=\(store.isAsking)")
            } else {
                await net.pump()
            }
            stage.say("Ask returns 429 error")

        case 3:
            if olderServer {
                flight.resume(with: Net.text(404, "404 page not found"))
                if !wasCancelled {
                    await net.waitUntil { !self.store.isAsking }
                    stage.check("ask.plain404Unsupported", store.unsupported,
                                "A 404 without a JSON error marks Ask unsupported on an older server",
                                expected: "unsupported true", got: "false")
                } else {
                    await net.pump()
                }
                stage.say("Ask gets 404 from older server")
            } else {
                flight.resume(with: Net.json(["error": "Not found."], code: 404))
                if !wasCancelled {
                    await net.waitUntil { !self.store.isAsking }
                    stage.check("ask.json404NotUnsupported", !store.unsupported,
                                "A 404 with a JSON error does not mark Ask unsupported",
                                expected: "unsupported false", got: "true")
                } else {
                    await net.pump()
                }
                stage.say("Ask gets 404 JSON error")
            }

        default:
            flight.resume(with: .success((Data("{}".utf8), 200)))
            await net.waitUntil { !self.store.isAsking || wasCancelled }
            stage.say("Ask receives empty JSON object (lenient decode)")
        }
    }
}
