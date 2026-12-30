import Foundation

@main
struct Soak {
    static let usage = """
        GlanceSoak run --seconds N --seed S --cores C --out DIR [--commit ID]
        GlanceSoak replay --seed S --out DIR
        GlanceSoak replay --id ID --out DIR
        """

    @MainActor
    static func main() async {
        setvbuf(stdout, nil, _IOLBF, 0)
        var args = Array(CommandLine.arguments.dropFirst()), options: [String: String] = [:]
        let command = args.isEmpty ? "" : args.removeFirst()
        while args.count >= 2, args[0].hasPrefix("--") {
            let key = String(args[0].dropFirst(2))
            if options[key] != nil {
                print(usage)
                exit(2)
            }
            options[key] = args[1]
            args.removeFirst(2)
        }
        func number(_ k: String) -> UInt64? { options[k].flatMap { UInt64($0) } }
        func allowed(_ keys: Set<String>) -> Bool { args.isEmpty && Set(options.keys).isSubset(of: keys) }

        switch command {
        case "run":
            guard allowed(["seconds", "seed", "cores", "out", "commit"]),
                  let seconds = number("seconds"), seconds > 0,
                  let seed = number("seed"),
                  let cores = number("cores"), (1...64).contains(cores),
                  let out = options["out"], !out.isEmpty else { break }
            exit(await Crew(seconds: Double(seconds), seed: seed, cores: Int(cores), out: URL(fileURLWithPath: out), commit: options["commit"]).run())

        case "replay":
            guard allowed(["seed", "id", "out"]), let out = options["out"], !out.isEmpty else { break }
            let hasSeed = options["seed"] != nil, hasId = options["id"] != nil
            guard hasSeed != hasId else { break }
            if hasSeed, number("seed") == nil { break }

            if ProcessInfo.processInfo.environment["SWIFT_DETERMINISTIC_HASHING"] == nil {
                setenv("SWIFT_DETERMINISTIC_HASHING", "1", 1)
                var argv = CommandLine.arguments.map { strdup($0) } + [nil]
                execv("/proc/self/exe", &argv)
            }
            var seed = number("seed")
            if let id = options["id"] {
                guard !id.isEmpty,
                      let data = try? Data(contentsOf: URL(fileURLWithPath: out).appendingPathComponent("result.json")),
                      let r = try? JSONDecoder().decode(Result.self, from: data),
                      let f = r.findings.first(where: { $0.id == id }) else {
                    print("No finding \(options["id"] ?? "") in \(out)/result.json")
                    exit(1)
                }
                seed = f.seed
            }
            guard let seed else { break }
            let outURL = URL(fileURLWithPath: out)
            let files = outURL.appendingPathComponent("replay.files", isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
            } catch {
                print("Can't write to \(out): \(error.localizedDescription)")
                exit(1)
            }
            setenv("XDG_DATA_HOME", files.path, 1)
            Stage.scratchRoot = files
            await replay(seed, only: options["id"])
            try? FileManager.default.removeItem(at: files)
            exit(0)

        case Worker.command:
            guard allowed(["night", "first", "every", "until", "out"]),
                  let night = number("night"), let first = number("first"), let every = number("every"),
                  let until = options["until"].flatMap(Double.init),
                  let out = options["out"] else { break }
            await Worker.run(night: night, first: first, every: every, until: until, out: URL(fileURLWithPath: out))
            exit(0)

        case Worker.tryCommand:
            guard allowed(["situation", "out"]),
                  let out = options["out"],
                  let data = options["situation"]?.data(using: .utf8),
                  let s = try? JSONDecoder().decode(Situation.self, from: data) else { break }
            Stage.scratchRoot = URL(fileURLWithPath: out)
            let end = await Search.play(s, tells: true)
            print(end.lines.joined(separator: "\n"))
            exit(0)

        default:
            break
        }
        print(usage)
        exit(2)
    }

    @MainActor
    static func replay(_ seed: UInt64, only id: String?) async {
        let s = Search.situation(seed), end = await Search.play(s, tells: true)
        print("Seed \(seed), \(Search.areas[s.area].title), as it was found:\n")
        print(end.lines.joined(separator: "\n"))
        if end.broken.isEmpty { print("\nEvery rule holds.") }
        for (key, b) in end.broken.sorted(by: { $0.key < $1.key }) {
            guard let f = await Search.suspect(s, key, seed: seed) else { continue }
            print("\n\(f.finding.id)\(f.finding.id == id ? " (the one you asked for)" : "")  \(b.rule)")
            for line in f.finding.steps { print("  \(line)") }
            print("  expected: \(f.finding.expected)\n  got:      \(f.finding.got)")
        }
    }
}

struct Result: Codable {
    var app = "glance"
    let commit: String
    let areas: [String]
    let situations: Int
    let seconds: Int
    let seed: UInt64
    let situationsByArea: [String: Int]
    let findings: [Finding]
}
