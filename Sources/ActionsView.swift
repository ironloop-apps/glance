import SwiftUI

/// Everything that can be run: groups first, so about forty actions fit one screen.
struct ActionsView: View {
    let store: ActionsStore
    let apps: SideloadStore
    @State private var query = ""

    var body: some View {
        List {
            if let error = store.loadError {
                Section {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
            }
            if query.isEmpty {
                groups
                recent
            } else {
                results
            }
        }
        .overlay {
            if !AppSettings.shared.isConfigured {
                ContentUnavailableView("Not connected", systemImage: "bolt",
                                       description: Text("Add the server in Settings on Home first."))
            } else if query.isEmpty, !store.loaded, store.loadError == nil {
                ProgressView().controlSize(.large)
            }
        }
        .readableList()
        .navigationTitle("Actions")
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search actions")
        .refreshable { await store.load() }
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

    private var groups: some View {
        Section {
            ForEach(store.groups) { group in
                groupLink(group.name, symbol: group.symbol, detail: preview(group))
            }
            // installs need a home even when the server has no app actions
            if store.loaded, !store.groups.contains(where: \.isApps) {
                NavigationLink(value: ActionPlace.installs) {
                    groupLabel("Apps", symbol: "square.grid.2x2", detail: "Sign and install")
                }
            }
        }
    }

    private func preview(_ group: ActionGroup) -> String {
        let labels = group.actions.map(\.label)
        return ((group.isApps ? ["Install"] : []) + labels).joined(separator: ", ")
    }

    private func groupLink(_ name: String, symbol: String, detail: String) -> some View {
        NavigationLink(value: ActionPlace.group(name)) {
            groupLabel(name, symbol: symbol, detail: detail)
        }
    }

    private func groupLabel(_ name: String, symbol: String, detail: String) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 1) {
                Text(name)
                Text(detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
        } icon: {
            Image(systemName: symbol).foregroundStyle(.tint)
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
            Section { ForEach(hits) { ActionRow(action: $0, store: store) } }
        }
    }
}

struct ActionGroupView: View {
    let name: String
    let store: ActionsStore

    private var group: ActionGroup? { store.groups.first { $0.name == name } }

    var body: some View {
        List {
            if group?.isApps ?? false {
                Section {
                    NavigationLink(value: ActionPlace.installs) {
                        Label("Install and update", systemImage: "square.and.arrow.down")
                    }
                }
            }
            Section {
                ForEach(group?.actions ?? []) { ActionRow(action: $0, store: store) }
            } footer: {
                Text("Swipe an action right, or touch and hold it, to put it on Home.")
            }
        }
        .readableList()
        .navigationTitle(name)
        .refreshable { await store.load() }
    }
}

/// A row that runs something ends in a play symbol; one that opens something has
/// the usual chevron.
struct ActionRow: View {
    let action: HomelabAction
    let store: ActionsStore

    var body: some View {
        RunButton(action: action, store: store, showOutput: action.kind == "command") {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(action.label).foregroundStyle(.primary)
                    detail
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if store.isPinned(action.id) {
                    Image(systemName: "pin")
                        .font(.footnote)
                        .foregroundStyle(.tertiary)
                        .accessibilityLabel("On Home")
                }
                if store.isRunning(action.id) {
                    ProgressView()
                } else {
                    Image(systemName: "play.fill")
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                }
            }
            // the whole row presses, not just its text
            .frame(minHeight: 44)
            .padding(.vertical, 4)
        }
        .listRowInsets(.vertical, 0)
        .buttonStyle(.plain)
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

struct RunRow: View {
    let job: Job
    let store: ActionsStore

    var body: some View {
        NavigationLink(value: ActionPlace.run(job.id)) {
            Label {
                VStack(alignment: .leading, spacing: 1) {
                    Text(store.label(for: job.action))
                    Text(RunSummary.describe(job)).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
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
                RunOutputView(job: job, title: store.label(for: job.action))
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
            .readableList()
            .navigationTitle("Recent runs")
            .refreshable { await store.load() }
    }
}
