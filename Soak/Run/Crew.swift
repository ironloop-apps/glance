import Foundation

/// One process that plays situation after situation. A process each, because a crash or hang in the
/// app's logic must not end the run: it is a finding.
@MainActor
enum Worker {
    static let command = "_work", tryCommand = "_try"

    struct Report: Codable { var counts: [Int]; var suspects: [Suspect] }

    /// Where it is, for the one watching: the number of the situation, and a beat for every play.
    struct Place {
        var next: UInt64 = 0, beat: UInt64 = 0
        static func read(_ url: URL) -> Place? {
            guard let d = try? Data(contentsOf: url), d.count == 16 else { return nil }
            return d.withUnsafeBytes {
                Place(next: $0.loadUnaligned(fromByteOffset: 0, as: UInt64.self), beat: $0.loadUnaligned(fromByteOffset: 8, as: UInt64.self))
            }
        }
    }

    static func run(night: UInt64, first: UInt64, every: UInt64, until: Double, out: URL) async {
        let place = open(out.appendingPathExtension("place").path, O_CREAT | O_WRONLY | O_TRUNC, 0o644)
        var at = Place(next: first)
        func tell() {
            if place >= 0 {
                withUnsafeBytes(of: &at) { _ = pwrite(place, $0.baseAddress, 16, 0) }
            }
        }
        Search.beat = {
            at.beat += 1
            tell()
        }
        Search.deadline = until + 20
        Stage.scratchRoot = out.appendingPathExtension("files")
        defer { try? FileManager.default.removeItem(at: Stage.scratchRoot) }
        var hunt = Hunt(), counts = Array(repeating: 0, count: Search.areas.count), saved = 0.0
        func save() {
            try? JSONEncoder().encode(Report(counts: counts, suspects: hunt.suspects))
                .write(to: out.appendingPathExtension("json"), options: .atomic)
        }
        while time(nil) < Int(until) {
            tell()
            counts[await hunt.look(Search.seed(night, at.next))] += 1
            at.next += every
            let now = Double(time(nil))
            if now - saved >= 5 { save(); saved = now }
        }
        save()
        if place >= 0 { close(place) }
    }
}

/// Starts the processes, watches them and writes DIR/result.json.
@MainActor
struct Crew {
    let seconds: Double, seed: UInt64, cores: Int, out: URL
    var commit: String?

    private var work: URL { out.appendingPathComponent("work", isDirectory: true) }

    private final class Member {
        let number: Int
        var round = 0, next: UInt64
        var process: Process?, beat: UInt64 = 0, moved = Date(timeIntervalSince1970: Double(time(nil)))
        init(_ n: Int) { number = n; next = UInt64(n) }
        var name: String { "\(number)-\(round)" }
    }

    private static func clock() -> Double { Double(time(nil)) }

    private static func start(_ args: [String], xdgDataHome: URL, errors: URL?, output: URL? = nil) throws -> Process {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/proc/self/exe").resolvingSymlinksInPath()
        p.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["SWIFT_DETERMINISTIC_HASHING"] = "1"
        env["SWIFT_BACKTRACE"] = "enable=no"
        env["XDG_DATA_HOME"] = xdgDataHome.path
        p.environment = env
        func handle(_ u: URL?) throws -> FileHandle {
            guard let u else { return .nullDevice }
            _ = FileManager.default.createFile(atPath: u.path, contents: nil)
            return try FileHandle(forWritingTo: u)
        }
        p.standardError = try handle(errors)
        p.standardOutput = try handle(output)
        p.standardInput = FileHandle.nullDevice
        try p.run()
        return p
    }

    func run() async -> Int32 {
        do {
            try? FileManager.default.removeItem(at: work)
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        } catch {
            print("Can't write to \(out.path): \(error.localizedDescription)")
            return 1
        }
        defer { try? FileManager.default.removeItem(at: work) }
        let began = Self.clock(), until = began + seconds
        let crew = (0..<cores).map(Member.init)
        var reports: [String: Worker.Report] = [:], crashes: [Suspect] = []

        func begin(_ m: Member) throws {
            m.round += 1
            m.beat = 0
            m.moved = Date(timeIntervalSince1970: Self.clock())
            let end = min(until, Self.clock() + 900)
            m.process = try Self.start(
                [Worker.command, "--night", "\(seed)", "--first", "\(m.next)", "--every", "\(cores)", "--until", "\(end)", "--out", work.appendingPathComponent(m.name).path],
                xdgDataHome: work,
                errors: work.appendingPathComponent(m.name + ".err")
            )
        }
        func collect(_ m: Member) {
            let file = work.appendingPathComponent(m.name)
            if let d = try? Data(contentsOf: file.appendingPathExtension("json")),
               let r = try? JSONDecoder().decode(Worker.Report.self, from: d) {
                reports[m.name] = r
            }
            if let p = Worker.Place.read(file.appendingPathExtension("place")) { m.next = p.next }
        }
        do { for m in crew { try begin(m) } } catch {
            print("Can't start: \(error.localizedDescription)")
            return 1
        }
        while crew.contains(where: { $0.process != nil }) {
            try? await Task.sleep(for: .milliseconds(200))
            for m in crew {
                guard let p = m.process else { continue }
                let file = work.appendingPathComponent(m.name), now = Self.clock()
                if p.isRunning {
                    if let place = Worker.Place.read(file.appendingPathExtension("place")), place.beat != m.beat {
                        m.beat = place.beat
                        m.moved = Date(timeIntervalSince1970: now)
                    }
                    guard now - m.moved.timeIntervalSince1970 > 60 else { continue }
                    kill(p.processIdentifier, SIGKILL)
                }
                p.waitUntilExit()
                m.process = nil
                collect(m)
                if p.terminationReason == .uncaughtSignal || p.terminationStatus != 0 {
                    let stuck = p.terminationStatus == SIGKILL
                    if crashes.count < 5, let s = crash(Search.seed(seed, m.next), stuck: stuck, until: until + 20) { crashes.append(s) }
                    m.next += UInt64(cores)
                }
                if Self.clock() < until - 1 { try? begin(m) }
            }
        }
        let suspects = Suspect.distinct(crashes) + Suspect.distinct(reports.values.flatMap(\.suspects))
        var counts = Array(repeating: 0, count: Search.areas.count)
        for r in reports.values { for (i, n) in r.counts.enumerated() where i < counts.count { counts[i] += n } }
        let titles = Search.areas.map { $0.title }
        let result = Result(
            commit: commit ?? Self.head(),
            areas: titles,
            situations: counts.reduce(0, +),
            seconds: Int(Self.clock() - began),
            seed: seed,
            situationsByArea: Dictionary(uniqueKeysWithValues: zip(titles, counts)),
            findings: Array(suspects.map(\.finding).prefix(20))
        )
        do {
            let e = JSONEncoder()
            e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            try e.encode(result).write(to: out.appendingPathComponent("result.json"), options: .atomic)
        } catch {
            print("Can't write the result: \(error.localizedDescription)")
            return 1
        }
        print("\(result.situations) situations in \(result.seconds) s, \(result.findings.count) findings: \(out.path)/result.json")
        for f in result.findings { print("  \(f.id)  \(f.area): \(f.rule)") }
        return 0
    }

    /// Shortens a situation that ends the process, each try in a process of its own. The others wait for it, so it
    /// ends soon after the run would; then the shortest one so far is told.
    private func crash(_ found: UInt64, stuck: Bool, until: Double) -> Suspect? {
        let errors = work.appendingPathComponent("try.err"), lines = work.appendingPathComponent("try.out")
        let tryFiles = work.appendingPathComponent("try.files")
        func ends(_ s: Situation, within: Double? = nil) -> Bool {
            guard let text = (try? JSONEncoder().encode(s)).map({ String(decoding: $0, as: UTF8.self) }),
                  let p = try? Self.start([Worker.tryCommand, "--situation", text, "--out", tryFiles.path], xdgDataHome: work, errors: errors, output: lines) else {
                return false
            }
            // One that hangs shows it within seconds.
            let limit = Self.clock() + (within ?? (stuck ? 5 : 20))
            while p.isRunning, Self.clock() < limit { usleep(5000) }
            if p.isRunning { kill(p.processIdentifier, SIGKILL) }
            p.waitUntilExit()
            return p.terminationReason == .uncaughtSignal
        }
        var best = Search.situation(found), tries = 0
        guard ends(best) else { return nil }
        var size = max(1, best.steps.count / 2)
        while tries < 150, Self.clock() < until {
            var at = 0
            while at < best.steps.count, tries < 150, Self.clock() < until {
                var new = best
                new.steps.removeSubrange(at..<min(at + size, best.steps.count))
                tries += 1
                if ends(new) { best = new } else { at += size }
            }
            if size == 1 { break }
            size /= 2
        }
        // In 5 s it may only have been slow: what is told must hang for as long as the worker that found it.
        let original = Search.situation(found)
        if stuck, best.steps.count < original.steps.count, !ends(best, within: 60) { best = original }
        _ = ends(best)
        let why = (try? String(contentsOf: errors, encoding: .utf8))?.split(separator: "\n").first { $0.contains("Fatal error") }.map(String.init)
        let area = Search.areas[best.area], needs = Search.needs(best)
        return Suspect(
            finding: Finding(
                id: Suspect.id("crash", needs),
                area: area.title,
                rule: "The app's logic never crashes or gets stuck",
                steps: best.steps.map { "\(area.ops[$0.op].name) (\($0.a), \($0.b))" },
                expected: "it carries on",
                got: stuck ? "it never finishes" : why ?? "it crashes",
                seed: found
            ),
            key: "crash", needs: needs, shortest: best
        )
    }

    private static func head() -> String {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = ["git", "rev-parse", "--short", "HEAD"]
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return "unknown" }
        let d = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let s = String(decoding: d, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? "unknown" : s
    }
}
