import Foundation

/// One thing that happens, as numbers, so an order of events can be shortened and played again.
struct Step: Codable, Hashable {
    var op: Int
    var dev = 0
    var a = 0
    var b = 0
}

struct Situation: Codable, Hashable {
    var area: Int
    /// How it starts. 0 is the plainest choice everywhere.
    var setup: [Int]
    var steps: [Step]
}

/// A rule that didn't hold.
struct Broken: Codable {
    let key: String, rule: String, expected: String, got: String
    /// The step after which it showed: -1 before the first, the number of steps when it did at the end.
    let step: Int
}

/// Everything one situation is played on: simulated clock, deterministic ids, and the trace of broken rules.
@MainActor
final class Stage {
    static let zones: [TimeZone] = ["Asia/Kolkata", "Europe/London", "America/New_York", "Australia/Lord_Howe"]
        .compactMap { TimeZone(identifier: $0) }

    /// Per-process scratch directory inside --out DIR.
    static var scratchRoot = URL(fileURLWithPath: "/nonexistent")

    var seconds: TimeInterval = 0
    var calendar: Calendar = zoned(.gmt)
    var ids = Dice(seed: 1)
    var zone = 0

    let tells: Bool
    private(set) var lines: [String] = []
    var broken: [String: Broken] = [:]
    var step = 0

    init(tells: Bool) { self.tells = tells }

    nonisolated static func zoned(_ zone: TimeZone) -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = zone
        c.locale = Locale(identifier: "en_US_POSIX")
        return c
    }

    func begin(zone: Int = 0, day: (Int, Int, Int) = (2026, 10, 3), minute: Int = 720, seed: UInt64) {
        let z = Self.zones.isEmpty ? TimeZone.gmt : Self.zones[zone % Self.zones.count]
        self.zone = zone % max(1, Self.zones.count)
        calendar = Self.zoned(z)
        TimeZone.ReferenceType.default = z
        let comps = DateComponents(year: day.0, month: day.1, day: day.2, hour: minute / 60, minute: minute % 60)
        seconds = calendar.date(from: comps)?.timeIntervalSince1970 ?? 1_800_000_000
        ids = Dice(seed: seed)
    }

    var serverNow: Date { Date(timeIntervalSince1970: seconds) }

    func nextUUID() -> UUID {
        let a = ids.next(), b = ids.next()
        func byte(_ v: UInt64, _ i: UInt64) -> UInt8 { UInt8(truncatingIfNeeded: v >> (i * 8)) }
        return UUID(uuid: (
            byte(a, 0), byte(a, 1), byte(a, 2), byte(a, 3),
            byte(a, 4), byte(a, 5), (byte(a, 6) & 0x0F) | 0x40, byte(a, 7),
            (byte(b, 0) & 0x3F) | 0x80, byte(b, 1), byte(b, 2), byte(b, 3),
            byte(b, 4), byte(b, 5), byte(b, 6), byte(b, 7)
        ))
    }

    // MARK: Telling

    func say(_ text: @autoclosure () -> String) {
        guard tells else { return }
        lines.append("\(Self.clock(serverNow, calendar: calendar))  \(text())")
    }

    func check(_ key: String, _ ok: Bool, _ rule: @autoclosure () -> String, expected: @autoclosure () -> String, got: @autoclosure () -> String) {
        guard !ok, broken[key] == nil else { return }
        broken[key] = Broken(key: key, rule: rule(), expected: expected(), got: got(), step: step)
    }

    static func clock(_ d: Date, calendar: Calendar = zoned(.gmt)) -> String {
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .weekday], from: d)
        func two(_ n: Int?) -> String { let v = n ?? 0; return v < 10 ? "0\(v)" : "\(v)" }
        let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        let days = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
        let wd = days[max(0, min(6, (c.weekday ?? 1) - 1))]
        let mo = months[max(0, min(11, (c.month ?? 1) - 1))]
        return "\(wd) \(c.day ?? 1) \(mo) \(c.year ?? 2026) \(two(c.hour)):\(two(c.minute))"
    }

    // MARK: Time

    static let waits: [(TimeInterval, String)] = [
        (5, "5 seconds pass"),
        (15, "15 seconds pass"),
        (30, "30 seconds pass"),
        (120, "2 minutes pass"),
        (600, "10 minutes pass"),
        (3600, "An hour passes"),
    ]

    func pass(_ delta: TimeInterval) { seconds += delta }

    func finishArea(_ area: any Area) async -> (broken: [String: Broken], lines: [String]) {
        say("Later all pending answers finish arriving")
        await area.finish()
        area.checkEnd()
        area.cleanup()
        return (broken, lines)
    }
}

/// Something you can do, and how often it comes up.
struct Op {
    let name: String, weight: Int
    var a = 1, b = 1
    var kind = ""
    var choosesFirst = false
}

@MainActor
protocol Area: AnyObject {
    static var title: String { get }
    static var setup: [Int] { get }
    static var ops: [Op] { get }
    init()
    func play(_ s: Situation, on stage: Stage) async
    func finish() async
    func checkEnd()
    func cleanup()
}

extension Area {
    func cleanup() {}
}
