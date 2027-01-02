import SwiftUI

// On an iPad the pages are boards of cards that already show what the phone opens a page for.

extension View {
    /// The gear, at the same place on every tab.
    func settingsButton(_ showing: Binding<Bool>) -> some View {
        toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Settings", systemImage: "gearshape") { showing.wrappedValue = true }
            }
        }
    }
}

/// A card with its area's icon and name on top, which opens as a whole.
private struct BoardCard<Content: View>: View {
    let symbol: String
    let color: Color
    let name: String
    let open: () -> Void
    @ViewBuilder let content: Content

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 10) {
                    AreaIcon(symbol: symbol, color: color)
                    Text(name).font(.headline)
                    Spacer(minLength: 8)
                    Chevron()
                }
                content
            }
            .multilineTextAlignment(.leading)
            .foregroundStyle(.primary)
            .padding(18)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 26))
            .contentShape(.rect(cornerRadius: 26))
        }
        .buttonStyle(PressableStyle())
        .contentShape(.hoverEffect, .rect(cornerRadius: 26))
        .hoverEffect()
    }
}

/// Services, backups, server and renewals at a glance.
struct OverviewBoard: View {
    let status: Status
    let open: (HomePlace) -> Void

    var body: some View {
        Grid(horizontalSpacing: 14, verticalSpacing: 14) {
            GridRow {
                services
                server
            }
            GridRow {
                if let renewals = status.renewals {
                    backups
                    self.renewals(renewals)
                } else {
                    backups.gridCellColumns(2)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var services: some View {
        BoardCard(symbol: "shippingbox.fill", color: AreaColor.services, name: "Services") { open(.services) } content: {
            let total = status.services.total, bad = status.services.degraded
            if total == 0, status.services.error != nil {
                Text("No data").foregroundStyle(.secondary)
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("\(total - bad.count)").font(.system(.largeTitle, design: .rounded, weight: .semibold)).monospacedDigit()
                    Text(bad.isEmpty ? "running" : "of \(total) healthy").foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(bad.prefix(3)) { service in
                        Label { Text(service.name) } icon: { Image(systemName: "xmark.circle.fill").foregroundStyle(.red) }.lineLimit(1)
                    }
                    if let uptime = status.uptime, uptime.total > 0 {
                        Label {
                            Text(uptime.up == uptime.total ? "All \(uptime.total) monitors up" : "\(uptime.up) of \(uptime.total) monitors up")
                        } icon: {
                            Image(systemName: uptime.up == uptime.total ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .foregroundStyle(uptime.up == uptime.total ? .green : .orange)
                        }
                    }
                }
                .font(.subheadline)
            }
        }
    }

    private var server: some View {
        BoardCard(symbol: "cpu.fill", color: AreaColor.server, name: "Server") { open(.server) } content: {
            let system = status.system
            if system.memTotal == 0, system.disks.isEmpty {
                Text("No data").foregroundStyle(.secondary)
            } else {
                VStack(spacing: 12) {
                    if system.memTotal > 0 {
                        Meter(label: "Memory", fraction: system.memFraction, value: "\(Int((system.memFraction * 100).rounded()))%", warnAt: 0.95, criticalAt: 1.01)
                    }
                    ForEach(system.disks.sorted { $0.usedFraction > $1.usedFraction }.prefix(3)) { disk in
                        Meter(label: disk.mount.capitalized, fraction: disk.usedFraction, value: "\(ByteText.file(disk.free)) free", tint: .teal)
                    }
                }
                .font(.subheadline)
            }
        }
    }

    private var backups: some View {
        BoardCard(symbol: "externaldrive.fill", color: AreaColor.backups, name: "Backups") { open(.backups) } content: {
            let runs = status.backup.latestRuns
            VStack(alignment: .leading, spacing: 12) {
                if runs.isEmpty { Text("No runs recorded").foregroundStyle(.secondary) }
                ForEach(runs.prefix(4)) { run in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        BackupSymbol(result: run.result)
                        EdgePair(leading: run.job.capitalized, trailing: run.result == .running ? "Running" : DateText.moment(run.startedAt))
                    }
                }
                if let next = status.backup.nextRun {
                    Divider()
                    EdgePair(leading: "Next", trailing: DateText.moment(next)).foregroundStyle(.secondary)
                }
            }
            .font(.subheadline)
        }
    }

    private func renewals(_ renewals: Renewals) -> some View {
        BoardCard(symbol: "creditcard.fill", color: AreaColor.renewals, name: "Renewals") { open(.renewals) } content: {
            let items = renewals.items.sorted { $0.due < $1.due }
            VStack(alignment: .leading, spacing: 12) {
                if items.isEmpty { Text(renewals.error ?? "Nothing coming up").foregroundStyle(.secondary) }
                ForEach(items.prefix(4)) { item in
                    VStack(alignment: .leading, spacing: 1) {
                        EdgePair(leading: item.name, trailing: item.amount ?? "")
                        Text(DateText.day(item.due)).foregroundStyle(.secondary)
                    }
                }
            }
            .font(.subheadline)
        }
    }
}

/// A tool of its own, beside others of its kind.
struct ToolTile: View {
    let symbol: String
    let color: Color
    let name: String
    let detail: String
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            InfoRow(icon: symbol, area: color, title: name, emphasized: true, detail: detail) {}
                .padding(.vertical, 4)
                .frame(maxHeight: .infinity)
                .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 22))
        }
        .buttonStyle(PressableStyle())
        .contentShape(.hoverEffect, .rect(cornerRadius: 22))
        .hoverEffect()
    }
}

/// Every group with its actions, to be run from here.
struct ActionsBoard: View {
    let store: ActionsStore

    private enum Piece: Identifiable {
        case group(ActionGroup), installs, recent

        var id: String {
            switch self {
            case .group(let group): "group " + group.name
            case .installs: "installs"
            case .recent: "recent"
            }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let stale = store.stale {
                    Label("Not updated: \(stale)", systemImage: "wifi.slash").font(.subheadline).foregroundStyle(.secondary).padding(.horizontal, 4)
                }
                if let error = store.loadError {
                    Card {
                        HStack {
                            Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                            Spacer()
                            RetryButton { await store.load() }.buttonStyle(.bordered).buttonBorderShape(.capsule)
                        }
                        .padding(18)
                    }
                }
                let (left, right) = columns
                HStack(alignment: .top, spacing: 14) {
                    VStack(spacing: 14) { ForEach(left) { card($0) } }.frame(maxWidth: .infinity)
                    VStack(spacing: 14) { ForEach(right) { card($0) } }.frame(maxWidth: .infinity)
                }
                if store.loaded {
                    Text("Touch and hold an action to put it on Home.").font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 4)
                }
            }
            .frame(maxWidth: .readable)
            .padding(.horizontal)
            .padding(.bottom)
            .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemGroupedBackground))
    }

    /// Each card goes under the shorter column, so both end at about the same height.
    private var columns: ([Piece], [Piece]) {
        var pieces: [(Piece, Int)] = []
        if !store.recent.isEmpty { pieces.append((.recent, min(store.recent.count, 4) + 1)) }
        pieces += store.groups.map { (.group($0), $0.actions.count + ($0.isApps ? 2 : 1)) }
        if store.loaded, !store.groups.contains(where: \.isApps) { pieces.append((.installs, 2)) }
        var left: [Piece] = [], right: [Piece] = [], heights = (0, 0)
        for (piece, height) in pieces {
            if heights.0 <= heights.1 { left.append(piece); heights.0 += height } else { right.append(piece); heights.1 += height }
        }
        return (left, right)
    }

    @ViewBuilder
    private func card(_ piece: Piece) -> some View {
        switch piece {
        case .group(let group):
            titled(group.name) {
                if group.isApps { installs }
                ForEach(Array(group.actions.enumerated()), id: \.element.id) { index, action in
                    if index > 0 || group.isApps { divider }
                    ActionRow(action: action, store: store).equatable().padding(.horizontal, 16)
                }
            }
        case .installs:
            titled("Apps") { installs }
        case .recent:
            titled("Recent runs") {
                ForEach(Array(store.recent.prefix(4).enumerated()), id: \.element.id) { index, job in
                    if index > 0 { divider }
                    NavigationLink(value: ActionPlace.run(job.id)) {
                        HStack(spacing: 12) {
                            JobSymbol(state: job.state).frame(width: 30)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(store.label(for: job.action))
                                Text(RunSummary.describe(job)).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                            }
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            Chevron()
                        }
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .contentShape(.rect)
                    }
                    .buttonStyle(PressableStyle())
                }
                if store.recent.count > 4 {
                    divider
                    NavigationLink("All recent runs", value: ActionPlace.runs).padding(16)
                }
            }
        }
    }

    private var installs: some View {
        NavigationLink(value: ActionPlace.installs) {
            InfoRow(icon: "square.grid.2x2.fill", area: AreaColor.apps, title: "Install apps", detail: "Sign and install") { Chevron() }
        }
        .buttonStyle(PressableStyle())
    }

    private var divider: some View { Divider().padding(.leading, 58).padding(.trailing, 16) }

    private func titled(_ name: String, @ViewBuilder _ rows: () -> some View) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 0) {
                Text(name).font(.headline).accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, 16).padding(.top, 16).padding(.bottom, 6)
                rows()
            }
            .padding(.bottom, 6)
        }
    }
}
