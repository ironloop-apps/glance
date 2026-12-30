import SwiftUI
import UIKit

struct BackupsView: View {
    let backup: Backup?
    /// The server's clock at generation, so staleness does not depend on the phone's.
    let now: Date
    let actions: ActionsStore
    /// Set when the data is old: why, and from when.
    let age: String?

    var body: some View {
        List {
            if backup != nil, let age { StaleNote(age) }
            if let backup {
                if let error = backup.error {
                    Section { Text(error).foregroundStyle(.orange) }
                }
                Section {
                    if backup.latestRuns.isEmpty { Text("No runs recorded").foregroundStyle(.secondary) }
                    ForEach(backup.latestRuns) { BackupRow(run: $0, stale: backup.isStale($0, now: now)).equatable() }
                    if let next = backup.nextRun {
                        LabeledContent("Next run", value: DateText.moment(next))
                    }
                } header: {
                    Text("Latest")
                }
                if !actions.backupActions.isEmpty {
                    Section("Run") {
                        ForEach(actions.backupActions) { ActionRow(action: $0, store: actions).equatable() }
                    }
                }
                if !backup.history.isEmpty {
                    Section("History") {
                        ForEach(backup.history.reversed()) { BackupRow(run: $0, stale: false).equatable() }
                    }
                }
            }
        }
        .readableList()
        .overlay { if backup == nil { Missing(why: age) } }
        .navigationTitle("Backups")
    }
}

/// Nothing to show yet, or why there is nothing.
private struct Missing: View {
    let why: String?

    var body: some View {
        if let why {
            ContentUnavailableView("No answer from the server", systemImage: "wifi.slash", description: Text(why))
        } else {
            ProgressView().controlSize(.large)
        }
    }
}

struct BackupRow: View, Equatable {
    let run: BackupRun
    let stale: Bool
    private let when: String

    @ScaledMetric(relativeTo: .body) private var symbolWidth: CGFloat = 22
    @State private var copied = 0
    @State private var showCopied = false

    init(run: BackupRun, stale: Bool) {
        self.run = run
        self.stale = stale
        when = DateText.moment(run.startedAt)
    }

    /// A refresh of the page around it must leave it alone: worked out again, it rebuilds its open
    /// menu, and a tap in that moment is lost.
    nonisolated static func == (a: BackupRow, b: BackupRow) -> Bool { a.run == b.run && a.stale == b.stale && a.when == b.when }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            BackupSymbol(result: run.result).frame(width: symbolWidth)
            VStack(alignment: .leading, spacing: 1) {
                Text(run.job.capitalized)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
                if stale {
                    Text("Overdue").font(.subheadline).foregroundStyle(.orange)
                }
                if !run.failedDestinations.isEmpty {
                    Text("Did not reach \(run.failedDestinationNames)")
                        .font(.subheadline)
                        .foregroundStyle(.orange)
                }
                if showCopied {
                    Text("Snapshot copied").font(.subheadline).foregroundStyle(.secondary)
                }
            }
        }
        .sensoryFeedback(.success, trigger: copied)
        .task(id: copied) {
            guard copied > 0 else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { withAnimation { showCopied = false } }
        }
        .contextMenu {
            if let id = run.snapshotId {
                Button("Copy snapshot \(id)", systemImage: "doc.on.doc") {
                    UIPasteboard.general.string = id
                    copied += 1
                    withAnimation { showCopied = true }
                }
            }
        }
    }

    private var detail: String {
        run.result == .running ? "\(when), running" : "\(when), took \(DateText.duration(run.durationS))"
    }
}

fileprivate struct BackupSymbol: View {
    let result: BackupResult

    var body: some View {
        switch result {
        case .ok: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityLabel("Fine")
        case .partial: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityLabel("Incomplete")
        case .failed: Image(systemName: "xmark.circle.fill").foregroundStyle(.red).accessibilityLabel("Failed")
        case .running: ProgressView()
        case .unknown: Image(systemName: "questionmark.circle").foregroundStyle(.secondary).accessibilityLabel("Unknown")
        }
    }
}

struct ServerView: View {
    let status: Status?
    let age: String?
    let history: HistoryStore

    @State private var showAllEvents = false

    var body: some View {
        List {
            if status != nil, let age { StaleNote(age) }
            if let system = status?.system {
                if let error = system.error {
                    Section { Text(error).foregroundStyle(.orange) }
                }
                Section {
                    if system.memTotal > 0 {
                        Meter(label: "Memory", fraction: system.memFraction,
                              value: "\(ByteText.memory(system.memUsed)) of \(ByteText.memory(system.memTotal))", warnAt: 0.95, criticalAt: 1.01)
                    }
                    LabeledContent("Load", value: String(format: "%.2f now, %.2f over 5 min", system.load1, system.load5))
                }
                if !system.disks.isEmpty {
                    Section("Storage") {
                        ForEach(system.disks.sorted { $0.mount < $1.mount }) { disk in
                            Meter(label: disk.mount.capitalized, fraction: disk.usedFraction,
                                  value: "\(ByteText.file(disk.free)) free", tint: .teal)
                        }
                    }
                }
            }
            ForEach(status?.hosts ?? []) { host in
                Section {
                    if host.status == "up" {
                        meter("CPU", host.cpuPercent, .blue)
                        meter("Memory", host.memPercent, AreaColor.server)
                        meter("Disk", host.diskPercent, .teal)
                    } else {
                        Label("Not reporting (\(host.status))", systemImage: "xmark.circle.fill").foregroundStyle(.red)
                    }
                } header: {
                    Text(host.name)
                } footer: {
                    if host.status == "up" { Text(facts(host)) }
                }
            }
            if !history.unsupported, !history.events.isEmpty {
                let shown = showAllEvents ? history.events : Array(history.events.prefix(8))
                Section("This week") {
                    ForEach(Array(shown.enumerated()), id: \.offset) { _, event in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(event.sentence)
                            if let at = event.at {
                                Text(DateText.moment(at))
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    if !showAllEvents, history.events.count > 8 {
                        Button("Show all") { showAllEvents = true }
                    }
                }
            }
        }
        .readableList()
        .overlay { if status == nil { Missing(why: age) } }
        .navigationTitle("Server")
        .navigationSubtitle(status.map { "Up \(DateText.duration($0.system.uptimeS))" } ?? "")
        .task { if !history.loaded { await history.load() } }
    }

    private func meter(_ label: String, _ percent: Double, _ tint: Color) -> some View {
        Meter(label: label, fraction: percent / 100, value: "\(Int(percent.rounded()))%", tint: tint)
    }

    private func facts(_ host: HostSystem) -> String {
        var parts = ["Up \(DateText.duration(host.uptimeS))"]
        if let load = host.load1 { parts.append(String(format: "load %.2f", load)) }
        if let temp = host.tempC { parts.append(String(format: "%.0f °C", temp)) }
        return parts.joined(separator: ", ")
    }
}

/// Editing lives in the subscription tracker; rows open it there.
struct RenewalsView: View {
    let renewals: Renewals?
    let age: String?

    var body: some View {
        List {
            if renewals != nil, let age { StaleNote(age) }
            if let error = renewals?.error {
                Section { Text(error).foregroundStyle(.orange) }
            }
            ForEach(items) { renewal in
                if let url = renewal.url {
                    Link(destination: url) { row(renewal) }.foregroundStyle(.primary)
                } else {
                    row(renewal)
                }
            }
        }
        .overlay {
            if renewals == nil, let age {
                Missing(why: age)
            } else if items.isEmpty, renewals?.error == nil {
                ContentUnavailableView("Nothing coming up", systemImage: "creditcard")
            }
        }
        .readableList()
        .navigationTitle("Renewals")
    }

    private var items: [Renewal] { (renewals?.items ?? []).sorted { $0.due < $1.due } }

    private func row(_ renewal: Renewal) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            EdgePair(leading: renewal.name, trailing: renewal.amount ?? "")
            Text("\(renewal.due.formatted(date: .abbreviated, time: .omitted)), \(DateText.day(renewal.due))")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .contentShape(.rect)
    }
}
