import Foundation
import Observation

struct AskTurn: Identifiable, Equatable {
    enum Status: Equatable {
        case asking
        case answered(AskResponse)
        case failed(String)
    }

    let id: UUID
    let question: String
    var status: Status
}

/// In-memory conversation for "Ask your home". Nothing is written to disk.
@Observable
final class AskStore {
    static let maxCharacters = 500
    static let maxEarlier = 3

    private(set) var turns: [AskTurn] = []
    /// Older servers answer 404 with no JSON `"error"`.
    private(set) var unsupported = false
    /// Triggers VoiceOver announcement when a new answer arrives.
    private(set) var lastAnnouncement: (id: UUID, text: String)?

    private var activeTask: Task<Void, Never>?
    private var activeTurnID: UUID?
    private let server: Connection

    init(server: Connection = AppSettings.shared.connection) {
        self.server = server
    }

    var isAsking: Bool { activeTurnID != nil }

    var earlierAnswers: [AskTurnInput] {
        Self.earlier(from: turns[...])
    }

    static func earlier(from slice: ArraySlice<AskTurn>) -> [AskTurnInput] {
        let answered = slice.compactMap { turn -> AskTurnInput? in
            guard case .answered(let response) = turn.status else { return nil }
            return AskTurnInput(question: turn.question, answer: response.answer)
        }
        return Array(answered.suffix(maxEarlier))
    }

    static func suggestions(for findings: [Finding]) -> [String] {
        var list = [
            "Did last night's backup work?",
            "What broke this week?",
            "Why is Emby slow?",
            "Is anything using too much memory?",
        ]
        if let name = findings.first(where: { finding in
            guard finding.level != .note, let kind = finding.subject?.kind else { return false }
            return [.service, .monitor, .host].contains(kind)
        })?.subject?.name,
           !name.isEmpty {
            list[0] = "Why is \(name) down?"
        }
        return list
    }

    @MainActor
    func ask(_ rawQuestion: String) {
        guard !isAsking else { return }
        let trimmed = rawQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let question = String(trimmed.prefix(Self.maxCharacters))
        let earlier = earlierAnswers
        let id = UUID()
        turns.append(AskTurn(id: id, question: question, status: .asking))
        start(turnID: id, question: question, earlier: earlier)
    }

    @MainActor
    func retry(_ turnID: UUID) {
        guard !isAsking,
              let index = turns.firstIndex(where: { $0.id == turnID }),
              case .failed = turns[index].status else { return }
        let earlier = Self.earlier(from: turns[..<index])
        turns[index].status = .asking
        start(turnID: turnID, question: turns[index].question, earlier: earlier)
    }

    @MainActor
    func cancel() {
        activeTask?.cancel()
        activeTask = nil
        if let id = activeTurnID {
            turns.removeAll { $0.id == id && $0.status == .asking }
            activeTurnID = nil
        }
    }

    @MainActor
    func clear() {
        cancel()
        turns = []
    }

    @MainActor
    private func start(turnID: UUID, question: String, earlier: [AskTurnInput]) {
        activeTurnID = turnID
        activeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.activeTurnID == turnID {
                    self.activeTurnID = nil
                    self.activeTask = nil
                }
            }
            do {
                let response = try await self.server.client.askHome(
                    AskRequest(question: question, earlier: earlier)
                )
                guard !Task.isCancelled,
                      let index = self.turns.firstIndex(where: { $0.id == turnID }) else { return }
                self.unsupported = false
                self.turns[index].status = .answered(response)
                if !response.answer.isEmpty {
                    self.lastAnnouncement = (UUID(), response.answer)
                }
            } catch APIError.server(404, nil) {
                guard !Task.isCancelled,
                      let index = self.turns.firstIndex(where: { $0.id == turnID }) else { return }
                self.unsupported = true
                self.turns[index].status = .failed("Ask your home isn't supported on this server yet.")
            } catch {
                guard !isCancellation(error), !Task.isCancelled,
                      let index = self.turns.firstIndex(where: { $0.id == turnID }) else { return }
                self.turns[index].status = .failed(error.localizedDescription)
            }
        }
    }
}
