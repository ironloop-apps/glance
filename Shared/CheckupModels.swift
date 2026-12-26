import Foundation

/// The server's nightly look through our own apps: how much it does, what it did last
/// night and what it found. All words and numbers are the server's.
struct Checkup: Decodable {
    let mode: String
    let modes: [BackgroundWork.Choice]
    let state: String?
    /// What it is doing, or why it waits.
    let line: String
    let nextAt: Date?
    /// Pieces of code looked at since they last changed.
    let looked: Int?
    let total: Int?
    let notify: Bool
    let night: Night?
    let findings: [AppFinding]

    struct Night: Decodable {
        let startedAt: Date
        let running: Bool
        let lines: [String]
        let parts: [Part]
        let troubles: [String]
    }

    struct Part: Decodable, Equatable {
        let app: String
        let area: String
        let found: Int?
    }

    var progress: String? {
        guard let looked, let total, total > 0 else { return nil }
        // "100 %" only when it is all
        return "\(looked >= total ? 100 : min(99, 100 * looked / total))%"
    }
}

/// A fault in one of the apps, as the list shows it.
struct AppFinding: Decodable, Identifiable {
    let id: String
    let app: String
    let area: String
    let title: String
    let kind: String
    let serious: Bool
    let state: String
    let foundAt: Date
    let hasFix: Bool?

    var place: String { [app, area].filter { !$0.isEmpty }.joined(separator: ", ") }
}

/// All of one finding.
struct AppFindingDetail: Decodable {
    let id: String
    let what: String
    let see: [String]
    let sure: String?
    let fix: String?
    let tests: String?
    /// The tests speak for the change.
    let good: Bool?
    let patch: String?
}

/// Exactly one of: a mode, the morning message, or what is to become of a finding.
struct CheckupChange: Encodable, Equatable {
    var mode: String?
    var notify: Bool?
    var finding: String?
    var want: String?
}

/// One line of a patch, for reading.
struct PatchLine: Identifiable, Equatable {
    enum Kind { case file, added, removed, same, gap }

    let id: Int
    let kind: Kind
    let text: String

    static func read(_ patch: String) -> [PatchLine] {
        var out: [PatchLine] = []
        // before the first hunk of a file, lines with +++ and --- name it
        var inHunk = false
        func add(_ kind: Kind, _ text: some StringProtocol) { out.append(PatchLine(id: out.count, kind: kind, text: String(text))) }
        for line in patch.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("diff --git ") {
                inHunk = false
            } else if line.hasPrefix("@@") {
                if inHunk { add(.gap, "") }
                inHunk = true
            } else if !inHunk {
                if line.hasPrefix("+++ b/") { add(.file, line.dropFirst(6).split(separator: "/").last ?? "") }
            } else if line.hasPrefix("+") {
                add(.added, line.dropFirst())
            } else if line.hasPrefix("-") {
                add(.removed, line.dropFirst())
            } else if line.hasPrefix(" ") {
                add(.same, line.dropFirst())
            }
        }
        return out
    }
}
