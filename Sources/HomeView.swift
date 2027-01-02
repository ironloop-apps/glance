import SwiftUI
import UIKit

/// The title answers the question the app is opened for: is everything fine?
struct HomeView: View {
    let status: StatusStore
    let services: ServicesStore
    let actions: ActionsStore
    let ai: AIStore
    let checkup: CheckupStore
    let problems: ProblemStore
    let ask: AskStore
    let buy: BuyStore
    let darkroom: DarkroomStore
    let history: HistoryStore
    @Binding var showingSettings: Bool
    let open: (HomePlace) -> Void
    let replaceTop: (HomePlace) -> Void
    let openAsk: () -> Void
    let openBuy: () -> Void
    let openDarkroom: () -> Void
    let openAI: () -> Void
    let openCheckup: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var settings = AppSettings.shared
    @State private var allProblems = false

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(.systemGroupedBackground))
            .navigationTitle(title)
            .navigationSubtitle(subtitle)
            .refreshShortcut(refresh)
            .navigationDestination(for: HomePlace.self) { place in
                destination(place)
            }
    }

    private var connected: Bool { settings.isConfigured }
    /// Room for cards beside each other. The largest text needs the whole width for a line.
    private var board: Bool { horizontalSizeClass == .regular && !typeSize.isAccessibilitySize }

    /// Still pressable while checking; that is often why the app was opened.
    private var presses: some View {
        quickActions
            .disabled(status.problem != nil)
            .opacity(status.problem == nil ? 1 : 0.5)
    }

    private var asksHome: Bool { connected && !ask.unsupported && !history.unsupported }
    private var shops: Bool { connected && buy.loaded && !buy.unsupported }
    private var sortsPhotos: Bool { connected && darkroom.state != nil && !darkroom.unsupported }

    @ViewBuilder
    private var tools: some View {
        if asksHome || shops || sortsPhotos {
            SectionTitle("Tools")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: 14)], spacing: 14) {
                if asksHome { ToolTile(symbol: "sparkle.magnifyingglass", color: AreaColor.ai, name: "Ask your home", detail: "What happened, and why", open: openAsk) }
                if shops { ToolTile(symbol: "cart.fill", color: AreaColor.shopping, name: "Should I buy this?", detail: buy.working ? "Looking it up…" : "Price and complaints", open: openBuy) }
                if sortsPhotos { ToolTile(symbol: "photo.stack.fill", color: AreaColor.photos, name: "Darkroom", detail: darkroom.line, open: openDarkroom) }
            }
        }
    }

    private var findings: [Finding] {
        guard let current = status.status else { return [] }
        return Findings.all(in: current, ai: ai.status, checkup: checkup.unseen)
    }

    // MARK: Verdict

    private var title: String {
        guard connected else { return "Glance" }
        guard status.status != nil, status.fresh else {
            if status.problem == nil { return "Checking" }
            if status.keyRefused { return "Key not accepted" }
            if status.answerUnreadable { return "Can't read answer" }
            return "Can't reach home"
        }
        let problems = findings.count { $0.level != .note }
        switch problems {
        case 0: return "All good"
        case 1: return "1 problem"
        default: return "\(problems) problems"
        }
    }

    private var subtitle: String {
        guard connected, let current = status.status else { return "" }
        return status.fresh
            ? "Checked at \(current.generatedAt.formatted(date: .omitted, time: .shortened))"
            : "Showing how it was \(DateText.inline(current.generatedAt))"
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        if !connected {
            ContentUnavailableView {
                Label("Connect to your server", systemImage: "server.rack")
            } description: {
                Text("Glance needs its address and key once.")
            } actions: {
                Button("Open Settings") { showingSettings = true }.buttonStyle(.borderedProminent)
            }
        } else if let current = status.status {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if status.fresh {
                        attention
                    } else if let problem = status.problem {
                        offline(problem)
                    }
                    if board {
                        OverviewBoard(status: current, open: open).opacity(status.fresh ? 1 : 0.5).padding(.top, 4)
                        presses
                        tools
                    } else {
                        askRow
                        presses
                        // old numbers must not look like current ones
                        overview(current).opacity(status.fresh ? 1 : 0.5)
                    }
                }
                .frame(maxWidth: .readable)
                .padding(.horizontal)
                .padding(.bottom)
                .frame(maxWidth: .infinity)
            }
            .pullToRefresh { await refresh() }
        } else if let problem = status.problem {
            ContentUnavailableView {
                Label(status.keyRefused ? "The server refused the key"
                      : status.answerUnreadable ? "The server's answer wasn't understood"
                      : "No answer from the server",
                      systemImage: status.keyRefused ? "key"
                      : status.answerUnreadable ? "exclamationmark.triangle"
                      : "wifi.slash")
            } description: {
                Text(problem)
            } actions: {
                if status.keyRefused {
                    Button("Settings") { showingSettings = true }.buttonStyle(.borderedProminent)
                } else {
                    RetryButton { await status.load() }.buttonStyle(.borderedProminent)
                    Button("Settings") { showingSettings = true }
                }
            }
        } else {
            ProgressView().controlSize(.large)
        }
    }

    private func refresh() async {
        guard connected else { return }
        async let s: Void = status.load()
        async let a: Void = actions.load()
        async let m = ai.load()
        async let c = checkup.load()
        async let h = history.load()
        async let b: Void = buy.load()
        async let d: Void = darkroom.load()
        _ = await (s, a, m, c, h, b, d)
    }

    private func offline(_ problem: String) -> some View {
        Card {
            let stacked = typeSize.isAccessibilitySize
            let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
            layout {
                InfoRow(icon: status.keyRefused ? "key" : status.answerUnreadable ? "exclamationmark.triangle" : "wifi.slash",
                        title: problem, emphasized: true,
                        detail: status.keyRefused ? "Check the key in Settings." : status.answerUnreadable ? "" : "Trying again automatically.") {}
                Group {
                    if status.keyRefused {
                        Button("Settings") { showingSettings = true }
                    } else {
                        RetryButton { await status.load() }
                    }
                }
                    .fontWeight(.semibold)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .padding(.trailing, 16)
                    .padding(.leading, stacked ? 16 : 0)
                    .padding(.bottom, stacked ? 12 : 0)
            }
        }
    }

    // MARK: Problems and notes

    @ViewBuilder
    private var attention: some View {
        let problems = findings.filter { $0.level != .note }
        let notes = findings.filter { $0.level == .note }
        // when a whole machine goes, everything on it goes; name a few, count the rest
        let limit = problems.count > 6 && !allProblems ? 5 : problems.count
        if !problems.isEmpty {
            Card {
                VStack(spacing: 0) {
                    ForEach(Array(problems.prefix(limit).enumerated()), id: \.element.id) { index, finding in
                        if index > 0 { rowDivider }
                        ProblemRow(finding: finding, services: services) { goFinding(finding) }
                    }
                    if problems.count > limit {
                        rowDivider
                        Button { withAnimation { allProblems = true } } label: {
                            InfoRow(icon: "ellipsis", title: "Show \(problems.count - limit) more", detail: "") {}
                        }
                        .buttonStyle(PressableStyle())
                        .hoverEffect()
                    }
                }
            }
        }
        if !notes.isEmpty {
            Card {
                VStack(spacing: 0) {
                    ForEach(Array(notes.enumerated()), id: \.element.id) { index, note in
                        if index > 0 { rowDivider }
                        Button { go(note.target) } label: {
                            InfoRow(icon: icon(of: note.target).symbol, area: icon(of: note.target).color,
                                    title: note.title, detail: note.detail) { Chevron() }
                        }
                        .buttonStyle(PressableStyle())
                        .hoverEffect()
                    }
                }
            }
        }
    }

    private func icon(of target: Finding.Target) -> (symbol: String, color: Color) {
        switch target {
        case .ai: ("sparkles", AreaColor.ai)
        case .checkup: ("stethoscope", AreaColor.checkup)
        default: ("creditcard.fill", AreaColor.renewals)
        }
    }

    private var rowDivider: some View { Divider().padding(.leading, 59).padding(.trailing, 16) }

    @ViewBuilder
    private var askRow: some View {
        let home = asksHome, shop = shops, photos = sortsPhotos
        if home || shop || photos {
            Card {
                VStack(spacing: 0) {
                    if home {
                        Button(action: openAsk) {
                            InfoRow(icon: "sparkle.magnifyingglass", area: AreaColor.ai, title: "Ask your home", detail: "") {
                                Chevron()
                            }
                        }
                    }
                    if home, shop { rowDivider }
                    if shop {
                        Button(action: openBuy) {
                            InfoRow(icon: "cart.fill", area: AreaColor.shopping, title: "Should I buy this?",
                                    detail: buy.working ? "Looking it up…" : "") { Chevron() }
                        }
                    }
                    if photos, home || shop { rowDivider }
                    if photos {
                        Button(action: openDarkroom) {
                            InfoRow(icon: "photo.stack.fill", area: AreaColor.photos, title: "Darkroom", detail: darkroom.line) { Chevron() }
                        }
                    }
                }
                .buttonStyle(PressableStyle())
                .hoverEffect()
            }
        }
    }

    private func goFinding(_ finding: Finding) {
        if let subject = finding.subject, !history.unsupported, !problems.unsupported {
            open(.problem(subject, title: finding.title, level: finding.level, target: finding.target))
            return
        }
        go(finding.target)
    }

    private func go(_ target: Finding.Target) {
        switch target {
        case .service(let name): open(.service(name))
        case .services: open(.services)
        case .backups: open(.backups)
        case .server: open(.server)
        case .renewals: open(.renewals)
        case .ai: openAI()
        case .checkup: openCheckup()
        }
    }

    static func homePlace(for target: Finding.Target) -> HomePlace? {
        switch target {
        case .service(let name): .service(name)
        case .services: .services
        case .backups: .backups
        case .server: .server
        case .renewals: .renewals
        case .ai, .checkup: nil
        }
    }

    // MARK: Quick actions

    @ViewBuilder
    private var quickActions: some View {
        let pinned = actions.pinned
        if !pinned.isEmpty {
            SectionTitle("Quick actions")
            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(pinned) { ActionTile(action: $0, store: actions).equatable() }
            }
        } else if actions.loaded {
            SectionTitle("Quick actions")
            Card {
                Text("Open a group in Actions, then swipe an action right or touch and hold it to put it here.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(16)
            }
        }
    }

    private var columns: [GridItem] {
        // two columns cut words in half at accessibility sizes
        if typeSize.isAccessibilitySize {
            return [GridItem(.flexible(), spacing: 10)]
        }
        if horizontalSizeClass == .regular {
            return [GridItem(.adaptive(minimum: 170), spacing: 10)]
        }
        return Array(repeating: GridItem(.flexible(), spacing: 10), count: 2)
    }

    // MARK: Overview

    private func overview(_ current: Status) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle("Overview")
            Card {
                VStack(spacing: 0) {
                    place(.services, "shippingbox.fill", AreaColor.services, "Services", servicesText(current))
                    rowDivider
                    place(.backups, "externaldrive.fill", AreaColor.backups, "Backups", backupsText(current.backup))
                    rowDivider
                    place(.server, "cpu.fill", AreaColor.server, "Server", serverText(current))
                    if let renewals = current.renewals {
                        rowDivider
                        place(.renewals, "creditcard.fill", AreaColor.renewals, "Renewals", renewalsText(renewals))
                    }
                }
            }
        }
    }

    private func place(_ place: HomePlace, _ icon: String, _ area: Color, _ name: String, _ detail: String) -> some View {
        Button { open(place) } label: {
            InfoRow(icon: icon, area: area, title: name, detail: detail) { Chevron() }
        }
        .buttonStyle(PressableStyle())
        .hoverEffect()
    }

    private func servicesText(_ current: Status) -> String {
        let total = current.services.total
        let bad = current.services.degraded.count
        if total == 0, current.services.error != nil { return "No data" }
        var parts = [bad == 0 ? "\(total) running" : "\(total - bad) of \(total) healthy"]
        if let uptime = current.uptime, uptime.total > 0 {
            parts.append(uptime.up == uptime.total ? "\(uptime.total) monitors up" : "\(uptime.up) of \(uptime.total) monitors up")
        }
        return parts.joined(separator: ", ")
    }

    private func backupsText(_ backup: Backup) -> String {
        guard let newest = backup.latestRuns.max(by: { $0.startedAt < $1.startedAt }) else { return "No runs recorded" }
        let name = newest.job.capitalized
        return newest.result == .running
            ? "\(name) is running"
            : "\(name) ran \(DateText.inline(newest.startedAt))"
    }

    private func serverText(_ current: Status) -> String {
        var parts: [String] = []
        if current.system.memTotal > 0 { parts.append("Memory \(percent(current.system.memFraction))") }
        if let fullest = current.system.disks.map(\.usedFraction).max() { parts.append("fullest disk \(percent(fullest))") }
        return parts.isEmpty ? "No data" : parts.joined(separator: ", ")
    }

    private func renewalsText(_ renewals: Renewals) -> String {
        guard let next = renewals.items.min(by: { $0.due < $1.due }) else {
            return renewals.error ?? "Nothing coming up"
        }
        return "\(next.name) \(DateText.day(next.due))"
    }

    private func percent(_ fraction: Double) -> String { "\(Int((fraction * 100).rounded()))%" }

    /// What the detail screens say when they show, or lack, old data.
    private var age: String? {
        guard !status.fresh, let problem = status.problem else { return nil }
        guard let current = status.status else { return problem }
        return "\(problem) This is how it was \(DateText.inline(current.generatedAt))."
    }

    @ViewBuilder
    private func destination(_ place: HomePlace) -> some View {
        switch place {
        case .problem(let subject, let title, let level, let target):
            ProblemView(
                subject: subject,
                initialTitle: title,
                initialLevel: level,
                fallbackTarget: target.flatMap(Self.homePlace(for:)) ?? subject.fallbackHomePlace,
                store: problems,
                openDetails: open,
                replaceWithDetails: replaceTop
            )
        default:
            HomeDestinationView(place: place, status: status, services: services, actions: actions, history: history)
        }
    }
}

/// Renders the existing detail screens so both Home and the Ask sheet share them.
struct HomeDestinationView: View {
    let place: HomePlace
    let status: StatusStore
    let services: ServicesStore
    let actions: ActionsStore
    let history: HistoryStore

    private var age: String? {
        guard !status.fresh, let problem = status.problem else { return nil }
        guard let current = status.status else { return problem }
        return "\(problem) This is how it was \(DateText.inline(current.generatedAt))."
    }

    var body: some View {
        switch place {
        case .services:
            ServicesView(store: services, uptime: status.status?.uptime)
        case .service(let name):
            ServiceScreen(name: name, store: services, known: status.status?.services.degraded.first { $0.name == name })
        case .backups:
            // old data is measured against now, or an old backup would never become overdue
            BackupsView(backup: status.status?.backup, now: status.fresh ? status.status?.generatedAt ?? Date() : Date(),
                        actions: actions, age: age)
        case .server:
            ServerView(status: status.status, age: age, history: history)
        case .renewals:
            RenewalsView(renewals: status.status?.renewals, age: age)
        case .problem:
            EmptyView()
        }
    }
}

/// One problem, with its fix on the row when there is an obvious one.
private struct ProblemRow: View {
    let finding: Finding
    let services: ServicesStore
    let open: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // two buttons side by side, so the fix never opens the screen by accident
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
        layout {
            Button(action: open) {
                InfoRow(icon: finding.level == .broken ? "xmark.circle.fill" : "exclamationmark.triangle.fill",
                        iconStyle: AnyShapeStyle(finding.level == .broken ? Color.red : Color.orange),
                        title: finding.title, emphasized: true, detail: finding.detail) {
                    if finding.restart == nil { Chevron() }
                }
            }
            .buttonStyle(PressableStyle())
            .hoverEffect()
            .accessibilityLabel("\(finding.level == .broken ? "Broken" : "Warning"): \(finding.title). \(finding.detail)")
            if let name = finding.restart {
                RestartButton(name: name, store: services)
                    .padding(.trailing, 14)
                    .padding(.leading, typeSize.isAccessibilitySize ? 16 : 0)
                    .padding(.bottom, typeSize.isAccessibilitySize ? 12 : 0)
            }
        }
    }
}

private struct ActionTile: View, Equatable {
    let action: HomelabAction
    let store: ActionsStore
    /// Which store: another server has another one.
    private let source: ObjectIdentifier

    init(action: HomelabAction, store: ActionsStore) {
        self.action = action
        self.store = store
        source = ObjectIdentifier(store)
    }

    /// A refresh of the page around it must leave it alone: worked out again, it rebuilds its open
    /// menu, and a tap in that moment is lost.
    nonisolated static func == (a: ActionTile, b: ActionTile) -> Bool { a.action == b.action && a.source == b.source }

    var body: some View {
        // A lookup is run for its output, so that opens by itself. Longer or riskier
        // actions report in the bar above the tabs instead.
        RunButton(action: action, store: store, showOutput: action.kind == "command" && !action.needsConfirmation) {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    AreaIcon(symbol: action.symbol, color: action.color)
                    Spacer()
                    TileIndicator(id: action.id, store: store)
                }
                Spacer(minLength: 14)
                Text(action.label)
                    .font(.subheadline.weight(.semibold))
                    .multilineTextAlignment(.leading)
                    .lineLimit(3)
            }
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 92, maxHeight: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 22))
        }
        .buttonStyle(PressableStyle())
        .contentShape([.hoverEffect, .contextMenuPreview], .rect(cornerRadius: 22))
        .hoverEffect()
        .contextMenu { ActionMenu(action: action, store: store) }
    }

}

/// Only this session's result: an old check mark would read as "is on". On its own, so that a run
/// starting or ending anywhere leaves the tile, and its open menu, alone.
private struct TileIndicator: View {
    let id: String
    let store: ActionsStore

    var body: some View {
        if store.isRunning(id) {
            ProgressView()
        } else if store.uncertain.contains(id) || store.lost.contains(id) {
            JobSymbol(state: .unknown)
        } else if store.errors[id] != nil {
            JobSymbol(state: .failed)
        } else if let result = store.results[id] {
            JobSymbol(state: result.state)
        }
    }
}
