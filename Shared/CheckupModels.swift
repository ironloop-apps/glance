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
    enum TestOutcome: Equatable {
        case passed, failed, unknown
    }

    let id: String
    let what: String
    let see: [String]
    let sure: String?
    let fix: String?
    let tests: String?
    /// The tests speak for the change.
    let good: Bool?
    let patch: String?

    var testOutcome: TestOutcome {
        switch good {
        case true?: .passed
        case false?: .failed
        case nil: .unknown
        }
    }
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
        var fileHadHunk = false
        var oldLeft = 0
        var newLeft = 0
        var pendingOldFile: String?
        func add(_ kind: Kind, _ text: some StringProtocol) { out.append(PatchLine(id: out.count, kind: kind, text: String(text))) }
        for line in patch.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("diff --git ") {
                inHunk = false
                fileHadHunk = false
                pendingOldFile = nil
            } else if line.hasPrefix("@@") {
                if fileHadHunk { add(.gap, "") }
                fileHadHunk = true
                if let counts = hunkCounts(line) {
                    oldLeft = counts.old
                    newLeft = counts.new
                    inHunk = oldLeft > 0 || newLeft > 0
                } else {
                    oldLeft = 1
                    newLeft = 1
                    inHunk = true
                }
            } else if !inHunk {
                if line.hasPrefix("--- ") {
                    fileHadHunk = false
                    pendingOldFile = fileName(from: line, prefix: "a/")
                } else if line.hasPrefix("+++ ") {
                    fileHadHunk = false
                    if let name = fileName(from: line, prefix: "b/") ?? pendingOldFile {
                        add(.file, name)
                    }
                    pendingOldFile = nil
                }
            } else if line.hasPrefix("+") {
                add(.added, line.dropFirst())
                newLeft = max(0, newLeft - 1)
                if oldLeft == 0 && newLeft == 0 { inHunk = false }
            } else if line.hasPrefix("-") {
                add(.removed, line.dropFirst())
                oldLeft = max(0, oldLeft - 1)
                if oldLeft == 0 && newLeft == 0 { inHunk = false }
            } else if line.hasPrefix(" ") {
                add(.same, line.dropFirst())
                oldLeft = max(0, oldLeft - 1)
                newLeft = max(0, newLeft - 1)
                if oldLeft == 0 && newLeft == 0 { inHunk = false }
            }
        }
        return out
    }

    private static func hunkCounts(_ line: Substring) -> (old: Int, new: Int)? {
        guard line.hasPrefix("@@") else { return nil }
        let parts = line.split(separator: " ")
        guard let oldPart = parts.first(where: { $0.hasPrefix("-") }),
              let newPart = parts.first(where: { $0.hasPrefix("+") }),
              let old = lineCount(from: oldPart.dropFirst()),
              let new = lineCount(from: newPart.dropFirst()) else { return nil }
        return (old, new)
    }

    private static func lineCount(from range: Substring) -> Int? {
        let pieces = range.split(separator: ",", maxSplits: 1)
        if pieces.count == 2 { return Int(pieces[1]) }
        return Int(pieces[0]) != nil ? 1 : nil
    }

    private static func fileName(from line: Substring, prefix: String) -> String? {
        let rest = line.dropFirst(4)
        let path = rest.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
        if path == "/dev/null" { return nil }
        let stripped = path.hasPrefix(prefix) ? path.dropFirst(prefix.count) : path
        let name = stripped.split(separator: "/").last.map(String.init) ?? ""
        return name.isEmpty ? nil : name
    }
}
