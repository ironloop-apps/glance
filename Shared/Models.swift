import Foundation

struct Status: Decodable {
    let generatedAt: Date
    let backup: Backup
    let services: Services
    let system: SystemInfo
    let uptime: Uptime?
    let renewals: Renewals?
    let hosts: [HostSystem]?
    /// Set when the machine data is set up but could not be read.
    let hostsError: String?
}

struct Uptime: Decodable {
    let total: Int
    let up: Int
    let monitors: [Monitor]
    let error: String?

    var down: [Monitor] { monitors.filter { !$0.up } }
}

struct Monitor: Decodable, Identifiable {
    let name: String
    let up: Bool
    let state: String

    var id: String { name }
}

struct Renewals: Decodable {
    let items: [Renewal]
    let error: String?
}

struct Renewal: Decodable, Identifiable {
    let id: Int?
    let name: String
    let price: String?
    let currency: String?
    let symbol: String?
    let due: Date
    let link: String?

    var url: URL? { link.flatMap(URL.init(string:)) }

    /// A bare number is ambiguous between currencies, so always qualify it.
    var amount: String? {
        guard let price else { return nil }
        if let symbol, !symbol.isEmpty { return symbol + price }
        if let currency, !currency.isEmpty { return "\(price) \(currency)" }
        return price
    }
}

struct HostSystem: Decodable, Identifiable {
    let name: String
    let status: String
    let cpuPercent: Double
    let memPercent: Double
    let diskPercent: Double
    let uptimeS: Double
    let load1: Double?
    let tempC: Double?

    var id: String { name }
}

struct Backup: Decodable {
    let last: BackupRun?
    /// Newest run of each job; absent from older servers.
    let jobs: [BackupRun]?
    let history: [BackupRun]
    let nextRun: Date?
    let error: String?

    /// One row per job, falling back to the overall newest run.
    var latestRuns: [BackupRun] {
        if let jobs, !jobs.isEmpty { return jobs }
        return last.map { [$0] } ?? []
    }

    /// How long a job may go quiet before it looks stale: its usual gap between
    /// runs plus slack. With a single known run its rhythm is unknown, so assume
    /// weekly: a daily job builds up history, a weekly one would be a false alarm.
    func staleAfter(job: String) -> TimeInterval {
        let starts = history.filter { $0.job == job }.map(\.startedAt).sorted()
        let gaps = zip(starts, starts.dropFirst()).map { $1.timeIntervalSince($0) }.sorted()
        guard !gaps.isEmpty else { return 8 * 86_400 }
        return gaps[gaps.count / 2] * 1.2 + 2 * 3_600
    }

    func isStale(_ run: BackupRun, now: Date) -> Bool {
        run.result != .running && now.timeIntervalSince(run.startedAt) > staleAfter(job: run.job)
    }
}

enum BackupResult: String, Decodable {
    case ok, partial, failed, running, unknown

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = Self(rawValue: raw) ?? .unknown
    }
}

struct BackupRun: Decodable, Identifiable, Equatable {
    let job: String
    let startedAt: Date
    let durationS: Double
    let result: BackupResult
    let snapshotId: String?
    let destinations: [String: String]?
    let addedPrimary: String?
    let addedB2: String?

    var id: String { "\(job)-\(startedAt.timeIntervalSince1970)" }

    /// The same as people write them: "B2", "Proton".
    var failedDestinationNames: String {
        failedDestinations.map { name -> String in
            name.count <= 3 ? name.uppercased() : name.prefix(1).uppercased() + String(name.dropFirst())
        }.joined(separator: ", ")
    }

    /// Destinations that did not succeed, for the partial-failure summary.
    var failedDestinations: [String] {
        (destinations ?? [:]).filter { $0.value != "ok" }.keys.sorted()
    }
}

struct Services: Decodable {
    let total: Int
    let running: Int
    let degraded: [Service]
    let error: String?
}

struct Service: Decodable, Identifiable {
    let name: String
    let state: String
    let health: String?
    let status: String?
    let image: String?
    let project: String?
    let createdAt: Date?
    let cpuPercent: Double?
    let memUsage: UInt64?
    let memLimit: UInt64?

    var id: String { name }

    var hasStats: Bool { (memUsage ?? 0) > 0 }

    var isRunning: Bool { state == "running" }
    var needsAttention: Bool { !isRunning || health == "unhealthy" }

    /// Short label for the trailing edge of a row.
    var stateLabel: String { health ?? state }
}

struct ServiceList: Decodable {
    let services: [Service]
    let error: String?
}

struct SystemInfo: Decodable {
    let uptimeS: Double
    let load1: Double
    let load5: Double
    let memTotal: UInt64
    let memUsed: UInt64
    let disks: [Disk]
    let error: String?

    var memFraction: Double { memTotal == 0 ? 0 : Double(memUsed) / Double(memTotal) }
}

struct Disk: Decodable, Identifiable {
    let mount: String
    let size: UInt64
    let free: UInt64

    var id: String { mount }
    var used: UInt64 { size > free ? size - free : 0 }
    var usedFraction: Double { size == 0 ? 0 : Double(used) / Double(size) }
}

struct HomelabAction: Decodable, Identifiable, Equatable {
    let id: String
    let label: String
    let description: String?
    let kind: String
    let confirm: Bool?
    let quick: Bool?
    /// Absent from older servers.
    let group: String?
    let destructive: Bool?
    /// False while it would do nothing, like resuming a filter that is on.
    let available: Bool?

    var isAvailable: Bool { available ?? true }
    var needsConfirmation: Bool { confirm ?? false }
    var isDestructive: Bool { destructive ?? false }
}

struct ActionList: Decodable {
    let actions: [HomelabAction]
}

struct JobList: Decodable {
    let jobs: [Job]
}

struct Job: Decodable, Identifiable, Equatable {
    let id: String
    let action: String
    let state: JobState
    let startedAt: Date
    let endedAt: Date?
    let exitCode: Int?
    let tail: [String]?
    let error: String?

    var isRunning: Bool { state == .running || (state == .unknown && endedAt == nil) }

    /// Newest line with something on it, as a one-line summary.
    var lastLine: String? {
        tail?.last { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }
}

enum JobState: String, Decodable {
    case running, succeeded, failed, unknown

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = Self(rawValue: raw) ?? .unknown
    }
}

struct CaptureTarget: Decodable, Identifiable {
    let id: String
    let label: String
    let accepts: String
}

struct CaptureTargetList: Decodable {
    let targets: [CaptureTarget]
}

/// A place that knows what to do with the very thing that was shared.
struct CaptureSuggestion: Decodable, Identifiable {
    /// This one answers instead of keeping anything.
    static let buy = "buy"

    let id: String
    let label: String
    let title: String?
    let detail: String?
    let icon: String?
    /// It is there already: nothing to send.
    let done: Bool?

    var isDone: Bool { done ?? false }
    /// "The Lamp · Royal Road"
    var about: String { [title, detail].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ") }
}

struct CaptureSuggestionList: Decodable {
    let suggestions: [CaptureSuggestion]
}

struct CaptureResult: Decodable {
    let target: String
    let ok: Bool
    let detail: String?
    let link: String?
}

struct SideloadApp: Decodable, Identifiable {
    let id: String
    let name: String
    let bundleId: String
    let published: Bool
    let state: SideloadState?
    /// itms-services link; the server builds it, including the install token.
    let installUrl: String?
}

struct SideloadState: Decodable {
    let tag: String
    let signedAt: Date
    let size: Int
    /// Chosen by hand, so the server's timer leaves it alone.
    let pinned: Bool?
}

struct SideloadBuild: Decodable, Identifiable {
    /// "tag:<release>" or "run:<id>", sent back as-is to pick this build.
    let selector: String
    let label: String
    /// "release" or "run"
    let kind: String
    let date: Date

    var id: String { selector }
    /// Releases without a publish date arrive as the zero time.
    var hasDate: Bool { date.timeIntervalSince1970 > 946_684_800 }
}

struct SideloadJob: Decodable, Identifiable {
    let id: String
    let app: String
    let state: SideloadJobState
    let changed: Bool
    let error: String?

    var isRunning: Bool { state == .running || state == .unknown }
}

enum SideloadJobState: String, Decodable {
    case running, done, failed, unknown

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = Self(rawValue: raw) ?? .unknown
    }
}
