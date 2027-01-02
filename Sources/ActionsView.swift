import SwiftUI

/// Everything that can be run: groups first, so about forty actions fit one screen.
struct ActionsView: View {
    let store: ActionsStore
    let apps: SideloadStore
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.horizontalSizeClass) private var width
    @State private var query = ""
    @State private var searching = false

    var body: some View {
        Group {
            if AppSettings.shared.isConfigured {
                if width == .regular, !typeSize.isAccessibilitySize, query.isEmpty { ActionsBoard(store: store) } else { list }
            } else {
                ContentUnavailableView("Not connected", systemImage: "bolt",
                                       description: Text("Add the server in Settings first."))
            }
        }
        .overlay {
            if AppSettings.shared.isConfigured, query.isEmpty, !store.loaded, store.loadError == nil {
                ProgressView().controlSize(.large)
            }
        }
        .searchable(text: $query, isPresented: $searching, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search actions")
        .pullToRefresh { await store.load() }
        .refreshShortcut { await store.load() }
        .searchShortcut($searching)
        .navigationTitle("Actions")
        .navigationDestination(for: ActionPlace.self) { place in
            switch place {
            case .group(let name): ActionGroupView(name: name, store: store)
            case .runs: RunsView(store: store)
            case .installs: AppsView(store: apps)
            case .run(let id): RunScreen(id: id, store: store)
            case .builds(let id): BuildsScreen(id: id, store: apps)
            }
        }
    }

    private var list: some View {
        List {
            if let stale = store.stale { StaleNote(stale) }
            if let error = store.loadError { LoadFailure(error) { await store.load() } }
            if query.isEmpty {
                groups
                recent
            } else {
                results
            }
        }
        .readableList()
    }

    private var groups: some View {
        Section {
            ForEach(store.groups) { group in
                groupLink(group.name, symbol: group.symbol, color: group.color, detail: preview(group))
            }
            // installs need a home even when the server has no app actions
            if store.loaded, !store.groups.contains(where: \.isApps) {
                NavigationLink(value: ActionPlace.installs) {
                    groupLabel("Apps", symbol: "square.grid.2x2.fill", color: AreaColor.apps, detail: "Sign and install")
                }
            }
        }
    }

    private func preview(_ group: ActionGroup) -> String {
        let labels = group.actions.map(\.label)
        return ((group.isApps ? ["Install"] : []) + labels).joined(separator: ", ")
    }

    private func groupLink(_ name: String, symbol: String, color: Color, detail: String) -> some View {
        NavigationLink(value: ActionPlace.group(name)) {
            groupLabel(name, symbol: symbol, color: color, detail: detail)
        }
    }

    private func groupLabel(_ name: String, symbol: String, color: Color, detail: String) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 1) {
                Text(name)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
            }
        } icon: {
            AreaIcon(symbol: symbol, color: color)
        }
    }

    @ViewBuilder
    private var recent: some View {
        if !store.recent.isEmpty {
            Section("Recent runs") {
                ForEach(store.recent.prefix(3)) { RunRow(job: $0, store: store) }
                if store.recent.count > 3 {
                    NavigationLink("All recent runs", value: ActionPlace.runs)
                }
            }
        }
    }

    @ViewBuilder
    private var results: some View {
        let hits = store.listed.filter {
            $0.label.localizedCaseInsensitiveContains(query)
                || ($0.description ?? "").localizedCaseInsensitiveContains(query)
                || ($0.group ?? "").localizedCaseInsensitiveContains(query)
        }
        if hits.isEmpty {
            ContentUnavailableView.search(text: query).listRowBackground(Color.clear)
        } else {
            Section { ForEach(hits) { ActionRow(action: $0, store: store).equatable() } }
        }
    }
}

struct ActionGroupView: View {
    let name: String
    let store: ActionsStore

    private var group: ActionGroup? { store.groups.first { $0.name == name } }

    var body: some View {
        List {
            if let stale = store.stale { StaleNote(stale) }
            if group?.isApps == true {
                Section { NavigationLink("Install apps", value: ActionPlace.installs) }
            }
            if let actions = group?.actions, !actions.isEmpty {
                Section {
                    ForEach(actions) { ActionRow(action: $0, store: store).equatable() }
                } footer: {
                    Text("Swipe an action right, or touch and hold it, to put it on Home.")
                }
            }
        }
        .overlay {
            if group == nil {
                if store.loaded {
                    ContentUnavailableView("No actions here", systemImage: "bolt", description: Text("The server no longer lists this group."))
                } else {
                    ProgressView().controlSize(.large)
                }
            }
        }
        .readableList()
        .navigationTitle(name)
        .pullToRefresh { await store.load() }
        .refreshShortcut { await store.load() }
    }
}

/// A row that runs something ends in a play symbol; one that opens something has
/// the usual chevron.
struct ActionRow: View, Equatable {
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
    nonisolated static func == (a: ActionRow, b: ActionRow) -> Bool { a.action == b.action && a.source == b.source }

    var body: some View {
        RunButton(action: action, store: store, showOutput: action.kind == "command") {
            HStack(spacing: 12) {
                AreaIcon(symbol: action.symbol, color: action.color)
                VStack(alignment: .leading, spacing: 2) {
                    Text(action.label).foregroundStyle(.primary)
                    // "14 minutes ago" goes on by itself
                    TimelineView(.everyMinute) { _ in detail }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if store.isPinned(action.id) {
                    Image(systemName: "pin")
                        .font(.footnote)
                        .foregroundStyle(.tertiary)
                        .accessibilityLabel("On Home")
                }
                RowState(id: action.id, store: store)
            }
            // the whole row presses, not just its text
            .frame(minHeight: 44)
            .padding(.vertical, 8)
        }
        .listRowInsets(.vertical, 0)
        .buttonStyle(PressableStyle())
        .contextMenu { ActionMenu(action: action, store: store) }
        .swipeActions(edge: .leading) {
            Button(store.isPinned(action.id) ? "Remove from Home" : "Add to Home",
                   systemImage: store.isPinned(action.id) ? "pin.slash" : "pin") { store.togglePin(action.id) }
                .tint(.accentColor)
        }
    }

    @ViewBuilder
    private var detail: some View {
        if let summary = RunSummary(actionID: action.id, store: store) {
            Text(summary.text)
                .font(.subheadline)
                .foregroundStyle(summary.failed ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                .lineLimit(2)
        } else if let description = action.description, !description.isEmpty {
            Text(description).font(.subheadline).foregroundStyle(.secondary)
        }
    }
}

/// On its own, so that a run starting or ending anywhere leaves the row, and its open menu, alone.
private struct RowState: View {
    let id: String
    let store: ActionsStore

    var body: some View {
        if store.isRunning(id) {
            ProgressView()
        } else {
            Image(systemName: "play.fill")
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
        }
    }
}

struct RunRow: View {
    let job: Job
    let store: ActionsStore

    var body: some View {
        NavigationLink(value: ActionPlace.run(job.id)) {
            Label {
                VStack(alignment: .leading, spacing: 1) {
                    Text(store.label(for: job.action))
                    Text(RunSummary.describe(job)).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                }
            } icon: {
                JobSymbol(state: job.state)
            }
        }
    }
}

/// One run from the list. Keeps it, since the server's history is short.
struct RunScreen: View {
    let id: String
    let store: ActionsStore
    @State private var job: Job?

    var body: some View {
        Group {
            if let job = job ?? store.recent.first(where: { $0.id == id }) {
                RunOutputView(job: job, title: store.label(for: job.action), server: store.server)
            } else {
                ContentUnavailableView("No longer kept", systemImage: "clock", description: Text("The server only keeps the newest runs."))
            }
        }
        .onAppear { if job == nil { job = store.recent.first { $0.id == id } } }
    }
}

struct RunsView: View {
    let store: ActionsStore

    var body: some View {
        List(store.recent) { RunRow(job: $0, store: store) }
            .overlay {
                if store.recent.isEmpty { ContentUnavailableView("No recent runs", systemImage: "clock") }
            }
            .readableList()
            .navigationTitle("Recent runs")
            .pullToRefresh { await store.load() }
            .refreshShortcut { await store.load() }
    }
}
