import Foundation

struct Finding: Codable {
    /// The same for the same rule broken by the same kinds of events, whatever the night or the seed.
    var id: String
    let area: String, rule: String
    let steps: [String]
    let expected: String, got: String
    /// Plays the situation it was found in: `GlanceSoak replay --seed`.
    let seed: UInt64
}

/// A finding on its way, with what is needed to tell it from others.
struct Suspect: Codable {
    var finding: Finding
    let key: String
    /// The kinds of events it takes.
    let needs: [String]
    let shortest: Situation

    var length: Int { shortest.steps.count * 1000 + shortest.area * 100 + shortest.setup.reduce(0, +) * 10 + shortest.steps.reduce(0) { $0 + $1.dev + $1.a + $1.b } }

    /// One for each rule and cause: a longer order that needs all of a shorter one's events, and more,
    /// shows the same fault.
    static func distinct(_ all: [Suspect], most: Int = 20, perRule: Int = 2) -> [Suspect] {
        var kept: [Suspect] = []
        for s in all.sorted(by: { ($0.length, $0.finding.id, $0.finding.seed) < ($1.length, $1.finding.id, $1.finding.seed) }) {
            let same = kept.filter { $0.key == s.key }
            if same.count >= perRule || same.contains(where: { Set($0.needs).isSubset(of: s.needs) }) { continue }
            kept.append(s)
        }
        // Every rule before another way to break the same one.
        var seen: [String: Int] = [:]
        let turn = kept.map { s -> Int in
            let n = seen[s.key, default: 0] + 1
            seen[s.key] = n
            return n
        }
        let first = zip(kept.indices, turn).sorted { ($0.1, $0.0) < ($1.1, $1.0) }.map { kept[$0.0] }
        return Array(first.prefix(most))
    }

    static func id(_ key: String, _ needs: [String]) -> String {
        var h: UInt64 = 0xCBF2_9CE4_8422_2325
        for b in "\(key)|\(needs.joined(separator: ","))".utf8 { h = (h ^ UInt64(b)) &* 0x100_0000_01B3 }
        return String(h, radix: 16)
    }
}

@MainActor
enum Search {
    static let areas: [any Area.Type] = [
        ActionsArea.self,
        ProblemsArea.self,
        AskArea.self,
        AIAndBackgroundArea.self,
        CheckupArea.self,
        ServicesAndHomeArea.self,
    ]
    private static let shares = [22, 18, 12, 16, 16, 16]

    /// JavaScript reads numbers up to here exactly.
    static let seedLimit: UInt64 = 1 << 53
    static func seed(_ night: UInt64, _ n: UInt64) -> UInt64 { Dice.mix(night, n) % seedLimit }

    static func situation(_ seed: UInt64) -> Situation {
        var d = Dice(seed: seed), at = d.roll(shares.reduce(0, +)), area = 0
        while area + 1 < shares.count, at >= shares[area] { at -= shares[area]; area += 1 }
        let type = areas[area], ops = type.ops
        var weights = ops.map(\.weight)
        if d.chance(50) { for i in ops.indices where d.chance(50) { weights[i] = 0 } }
        if weights.allSatisfy({ $0 == 0 }) { weights = ops.map(\.weight) }
        let near = d.chance(50), total = weights.reduce(0, +)
        var s = Situation(area: area, setup: type.setup.map { d.chance(50) ? 0 : d.roll($0) }, steps: [])
        for _ in 0..<(2 + d.roll(d.chance(30) ? 40 : 18)) {
            var roll = d.roll(total), op = 0
            while op + 1 < ops.count, roll >= weights[op] { roll -= weights[op]; op += 1 }
            s.steps.append(Step(
                op: op,
                dev: 0,
                a: near && ops[op].choosesFirst && d.chance(75) ? 0 : d.roll(ops[op].a),
                b: near && ops[op].choosesFirst && d.chance(75) ? 0 : d.roll(ops[op].b)
            ))
        }
        return s
    }

    static var deadline = Double.infinity
    static var beat: () -> Void = {}

    static func play(_ s: Situation, tells: Bool = false) async -> (broken: [String: Broken], lines: [String]) {
        beat()
        let stage = Stage(tells: tells), area = areas[s.area].init()
        await area.play(s, on: stage)
        return await stage.finishArea(area)
    }

    /// The fewest events, and the plainest, that still break the rule.
    static func shorten(_ s: Situation, _ breaks: (Situation) async -> Bool, most: Int = 1500) async -> Situation {
        var best = s, tries = 0
        func better(_ new: Situation) async -> Bool {
            guard new != best, tries < most, Double(time(nil)) < deadline else { return false }
            tries += 1
            guard await breaks(new) else { return false }
            best = new
            return true
        }
        while true {
            let before = best
            var size = max(1, best.steps.count / 2)
            while true {
                var at = 0
                while at < best.steps.count {
                    var new = best
                    new.steps.removeSubrange(at..<min(at + size, best.steps.count))
                    if !(await better(new)) { at += size }
                }
                if size == 1 { break }
                size /= 2
            }
            for i in best.setup.indices {
                for v in 0..<best.setup[i] {
                    var new = best
                    new.setup[i] = v
                    if await better(new) { break }
                }
            }
            for i in best.steps.indices {
                for path in [\Step.dev, \Step.a, \Step.b] {
                    for v in 0..<best.steps[i][keyPath: path] {
                        var new = best
                        new.steps[i][keyPath: path] = v
                        if await better(new) { break }
                    }
                }
            }
            if best == before || tries >= most || Double(time(nil)) >= deadline { return best }
        }
    }

    static func needs(_ s: Situation) -> [String] {
        let ops = areas[s.area].ops
        return Set(s.steps.map { ops[$0.op].kind }).subtracting([""]).sorted()
    }

    static func suspect(_ s: Situation, _ key: String, seed: UInt64) async -> Suspect? {
        let short = await shorten(s) { await play($0).broken[key] != nil }
        let end = await play(short, tells: true)
        guard let b = end.broken[key] else { return nil }
        let title = areas[s.area].title, needs = needs(short)
        return Suspect(
            finding: Finding(id: Suspect.id(key, needs), area: title, rule: b.rule, steps: end.lines, expected: b.expected, got: b.got, seed: seed),
            key: key, needs: needs, shortest: short
        )
    }
}

/// What one process finds. Each rule that breaks is shortened a few times, and after that only
/// when it breaks without the events that explained it so far.
@MainActor
struct Hunt {
    private(set) var suspects: [Suspect] = []
    private var times: [String: Int] = [:], shortened: [String: Int] = [:]

    mutating func look(_ seed: UInt64) async -> Int {
        let s = Search.situation(seed)
        for (key, b) in await Search.play(s).broken.sorted(by: { $0.key < $1.key }) {
            let name = "\(s.area) \(key)"
            times[name, default: 0] += 1
            var start = s
            if b.step < s.steps.count { start.steps = Array(s.steps.prefix(max(0, b.step + 1))) }
            let known = suspects.filter { $0.key == key }
            if shortened[name, default: 0] >= 3 {
                guard (times[name] ?? 0) % 3 == 0, shortened[name, default: 0] < 60, let other = await unexplained(start, key, known) else { continue }
                start = other
            }
            shortened[name, default: 0] += 1
            guard let new = await Search.suspect(start, key, seed: seed) else { continue }
            suspects = Suspect.distinct(suspects + [new], most: 200, perRule: 8)
        }
        return s.area
    }

    private func unexplained(_ s: Situation, _ key: String, _ known: [Suspect]) async -> Situation? {
        let ops = Search.areas[s.area].ops
        var now = s
        for k in known where Set(k.needs).isSubset(of: Search.needs(now)) {
            var found = false
            for n in k.needs {
                var new = now
                new.steps.removeAll { ops[$0.op].kind == n }
                if await Search.play(new).broken[key] != nil {
                    now = new
                    found = true
                    break
                }
            }
            if !found { return nil }
        }
        return now
    }
}
