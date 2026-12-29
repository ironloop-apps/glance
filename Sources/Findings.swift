import Foundation

/// One thing on Home that is not plain fine. Kept free of SwiftUI so the rules
/// can be checked without a simulator.
struct Finding: Identifiable {
    enum Level: Int, Comparable, Hashable {
        case broken, warning
        /// Worth knowing, but nothing is wrong; not counted as a problem.
        case note

        static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }
    }

    /// Where tapping it leads.
    enum Target: Hashable {
        case service(String)
        case services, backups, server, renewals, ai, checkup
    }

    let id: String
    let level: Level
    let title: String
    let detail: String
    let target: Target
    /// Set when restarting this service is the obvious fix.
    var restart: String?
    /// Set when the problem screen can ask the server about this item.
    var subject: ProblemSubject?
}

enum Findings {
    static let diskWarning = 0.9
    static let diskCritical = 0.97

    /// Worst first; the order inside a level is the order below, so rows do not
    /// jump around between updates.
    static func all(in status: Status, ai: AIStatus?, checkup: [AppFinding] = [], now: Date = Date()) -> [Finding] {
        var found: [Finding] = []
        // the server answers from a snapshot; an old one means its checks stopped
        if now.timeIntervalSince(status.generatedAt) > 15 * 60 {
            found.append(Finding(id: "old", level: .warning, title: "The server stopped checking",
                                 detail: "Last check \(DateText.inline(status.generatedAt, now: now)).", target: .server))
        }
        found += services(status)
        found += backups(status.backup, now: status.generatedAt)
        found += machines(status)
        found += assistant(ai, now: now)
        found += apps(checkup)
        found += renewals(status.renewals, now: now)
        return found.enumerated()
            .sorted { ($0.element.level, $0.offset) < ($1.element.level, $1.offset) }
            .map(\.element)
    }

    // A service and the monitor that watches it are one problem, not two.
    private static func services(_ status: Status) -> [Finding] {
        var found: [Finding] = []
        var down = (status.uptime?.down ?? []).filter { $0.state != "maintenance" }

        for service in status.services.degraded {
            let monitored = down.contains { same($0.name, service.name) }
            down.removeAll { same($0.name, service.name) }
            let suffix = monitored ? " Its monitor is down too." : ""
            found.append(service.isRunning
                ? Finding(id: "service-\(service.name)", level: .broken, title: "\(service.name) is unhealthy",
                          detail: "Running, but failing its check." + suffix,
                          target: .service(service.name), restart: service.name,
                          subject: ProblemSubject(kind: .service, name: service.name))
                : Finding(id: "service-\(service.name)", level: .broken, title: "\(service.name) is not running",
                          detail: (service.status ?? service.state.capitalized) + "." + suffix,
                          target: .service(service.name), restart: service.name,
                          subject: ProblemSubject(kind: .service, name: service.name)))
        }
        for monitor in down {
            let pending = monitor.state == "pending"
            found.append(Finding(id: "monitor-\(monitor.name)", level: pending ? .warning : .broken,
                                 title: "\(monitor.name) is \(pending ? "not answering yet" : "down")",
                                 detail: "Reported by its monitor.", target: .services,
                                 subject: ProblemSubject(kind: .monitor, name: monitor.name)))
        }
        if let error = status.services.error {
            found.append(Finding(id: "services-error", level: .warning, title: "Can't check services", detail: error, target: .services))
        }
        if let error = status.uptime?.error {
            found.append(Finding(id: "uptime-error", level: .warning, title: "Can't check monitors", detail: error, target: .services))
        }
        return found
    }

    private static func backups(_ backup: Backup, now: Date) -> [Finding] {
        var found: [Finding] = []
        for run in backup.latestRuns {
            let name = run.job.capitalized
            let when = DateText.moment(run.startedAt, now: now)
            let missed = run.failedDestinationNames
            let id = "backup-\(run.job)"
            let subject = ProblemSubject(kind: .backup, name: run.job)
            switch run.result {
            case .failed:
                found.append(Finding(id: id, level: .broken, title: "\(name) backup failed", detail: "\(when).", target: .backups, subject: subject))
            case .partial:
                // Only the B2 copy counts. Proton is a spare that fails now and then; the Backups page still shows it.
                let b2Missed = run.failedDestinations.contains { $0.lowercased() == "b2" }
                let onlySpare = !run.failedDestinations.isEmpty && !b2Missed
                if onlySpare { break }
                let detail = missed.isEmpty ? "Finished with errors. \(when)." : "Did not reach \(missed). \(when)."
                found.append(Finding(id: id, level: b2Missed ? .broken : .warning, title: "\(name) backup is incomplete", detail: detail, target: .backups, subject: subject))
            case .ok where backup.isStale(run, now: now):
                found.append(Finding(id: id, level: .warning, title: "\(name) backup is overdue", detail: "Last ran \(DateText.inline(run.startedAt, now: now)).", target: .backups, subject: subject))
            case .ok, .running, .unknown:
                break
            }
        }
        if let error = backup.error {
            found.append(Finding(id: "backup-error", level: .warning, title: "Can't check backups", detail: error, target: .backups))
        }
        return found
    }

    private static func machines(_ status: Status) -> [Finding] {
        var found: [Finding] = []
        var full: Set<Int> = []
        for disk in status.system.disks where disk.usedFraction > diskWarning {
            let percent = Int((disk.usedFraction * 100).rounded())
            full.insert(percent)
            found.append(Finding(id: "disk-\(disk.mount)", level: disk.usedFraction > diskCritical ? .broken : .warning,
                                 title: "\(disk.mount.capitalized) disk is \(percent)% full",
                                 detail: "\(ByteText.file(disk.free)) free.", target: .server,
                                 subject: ProblemSubject(kind: .disk, name: disk.mount)))
        }
        for host in status.hosts ?? [] {
            if host.status != "up" {
                found.append(Finding(id: "host-\(host.name)", level: .broken, title: "\(host.name) is \(host.status)",
                                     detail: "The machine does not report.", target: .server,
                                     subject: ProblemSubject(kind: .host, name: host.name)))
                continue
            }
            // the same disk is usually listed under the server as well
            let percent = Int(host.diskPercent.rounded())
            if host.diskPercent > diskWarning * 100, !full.contains(percent) {
                found.append(Finding(id: "host-disk-\(host.name)", level: host.diskPercent > diskCritical * 100 ? .broken : .warning,
                                     title: "\(host.name) disk is \(percent)% full", detail: "", target: .server,
                                     subject: ProblemSubject(kind: .host, name: host.name)))
            }
        }
        if status.hostsError != nil {
            found.append(Finding(id: "hosts-error", level: .note, title: "Machine data can't be read",
                                 detail: "The other machines are not shown.", target: .server))
        }
        if let error = status.system.error {
            found.append(Finding(id: "system-error", level: .warning, title: "Can't check the server", detail: error, target: .server))
        }
        return found
    }

    /// Only the provider in use matters here; the others are on the AI tab.
    private static func assistant(_ ai: AIStatus?, now: Date) -> [Finding] {
        guard let active = ai?.active else { return [] }
        if !active.available {
            let why = active.detail.flatMap { $0.isEmpty ? nil : $0 } ?? "It does not answer."
            return [Finding(id: "ai", level: .warning, title: "\(active.label) is not available", detail: why, target: .ai)]
        }
        guard let quota = active.tightest, quota.isLow else { return [] }
        let resets = quota.resetsAt.map { "Resets \(DateText.inline($0, now: now))." } ?? ""
        let name = "\(active.label) \(quota.label.lowercased()) limit"
        return [quota.isUsedUp
            ? Finding(id: "ai", level: .warning, title: "\(name) is used up", detail: resets, target: .ai)
            : Finding(id: "ai", level: .note, title: "\(name) \(Int(quota.usedPercent.rounded()))% used", detail: resets, target: .ai)]
    }

    /// What the nightly check-up found that hasn't been seen here yet.
    private static func apps(_ new: [AppFinding]) -> [Finding] {
        guard let first = new.first else { return [] }
        let lead = new.first(where: \.serious) ?? first
        let serious = new.filter(\.serious).count
        let title: String
        if serious > 0 {
            if new.count == 1 {
                title = "1 serious finding in your apps"
            } else if serious == new.count {
                title = "\(new.count) serious findings in your apps"
            } else {
                title = "\(new.count) new findings in your apps, \(serious) serious"
            }
        } else {
            title = new.count == 1 ? "1 new finding in your apps" : "\(new.count) new findings in your apps"
        }
        return [Finding(id: "checkup", level: .note, title: title, detail: lead.title, target: .checkup)]
    }

    private static func renewals(_ renewals: Renewals?, now: Date) -> [Finding] {
        (renewals?.items ?? [])
            .filter { (0...3).contains(DateText.dayOffset($0.due, now: now, calendar: .current)) }
            .map {
                Finding(id: "renewal-\($0.name)", level: .note, title: "\($0.name) renews \(DateText.day($0.due, now: now))",
                        detail: $0.amount ?? "", target: .renewals)
            }
    }

    private static func same(_ a: String, _ b: String) -> Bool { key(a) == key(b) }

    private static func key(_ name: String) -> String {
        String(name.lowercased().filter { $0.isLetter || $0.isNumber })
    }
}

enum ByteText {
    static func file(_ value: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: value), countStyle: .file)
    }

    static func memory(_ value: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: value), countStyle: .memory)
    }
}
