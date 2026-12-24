import SwiftUI

/// Starts over when Settings closes with another server, so nothing about the old one
/// stays on screen, and nothing still on its way from it can arrive in the new one.
struct ConnectedRoot: View {
    @State private var server = AppSettings.shared.connection
    @State private var starts = 0

    var body: some View {
        RootView {
            let now = AppSettings.shared.connection
            guard now.baseURL != server.baseURL || now.apiKey != server.apiKey else { return }
            StatusStore.forget()
            PosterCache.clear()
            server = now
            starts += 1
        }
        .id(starts)
    }
}

/// The tabs, and everything that can happen on any of them: links, the output
/// sheet, the bar for running actions and restart failures.
struct RootView: View {
    let settingsClosed: () -> Void

    @State private var status = StatusStore()
    @State private var services = ServicesStore()
    @State private var actions = ActionsStore()
    @State private var ai = AIStore()
    @State private var watch = WatchNextStore()
    @State private var apps = SideloadStore()

    @State private var tab: AppTab = .home
    @State private var homePath: [HomePlace] = []
    @State private var actionsPath: [ActionPlace] = []
    @State private var showingSettings = false

    /// Set by a link: the action it asks about, once the list has loaded.
    @State private var linked: HomelabAction?
    @State private var pendingLink: String?
    @State private var unknownLink: String?
    @State private var showingRestartError = false
    @State private var settingsEdited = false

    var body: some View {
        TabView(selection: $tab) {
            Tab("Home", systemImage: "house", value: AppTab.home) {
                NavigationStack(path: $homePath) {
                    HomeView(status: status, services: services, actions: actions, ai: ai,
                             showingSettings: $showingSettings, settingsEdited: $settingsEdited,
                             open: { if homePath.last != $0 { homePath.append($0) } },
                             openAI: { tab = .ai },
                             settingsClosed: {
                                 let now = AppSettings.shared.connection
                                 if now.sideloadURL != apps.server.sideloadURL || now.sideloadKey != apps.server.sideloadKey {
                                     apps = SideloadStore(server: now)
                                 }
                                 settingsClosed()
                             })
                }
            }
            Tab("Actions", systemImage: "bolt", value: AppTab.actions) {
                NavigationStack(path: $actionsPath) { ActionsView(store: actions, apps: apps) }
            }
            Tab("Watch", systemImage: "play.tv", value: AppTab.watch) {
                NavigationStack { WatchNextView(store: watch) }
            }
            Tab("AI", systemImage: "sparkles", value: AppTab.ai) {
                NavigationStack { AIView(store: ai) }
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        .modifier(RunAccessory(store: actions))
        .whileVisible { await status.run() }
        .autoRefresh(every: .seconds(60)) { await actions.load() }
        // quota moves slowly; the AI tab itself asks more often
        .autoRefresh(every: .seconds(300)) { await ai.load() }
        .onOpenURL { url in
            guard let route = Route(url: url) else { return }
            Task { await follow(route) }
        }
        .sheet(item: $actions.shown) { RunSheet(run: $0, store: actions) }
        // the list of actions waits a minute between tries; the server just came back
        .onChange(of: status.fresh) { _, fresh in
            if fresh, !actions.loaded { Task { await actions.load() } }
        }
        .task(id: PendingLink(id: pendingLink, loaded: actions.loaded, covered: covered)) {
            guard let id = pendingLink, actions.loaded, !covered else { return }
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled, pendingLink == id else { return }
            pendingLink = nil
            tab = .actions
            ask(about: id)
        }
        .sensoryFeedback(.error, trigger: actions.refused)
        .sensoryFeedback(trigger: actions.finished?.id) { _, _ in
            actions.finished.map { $0.state == .failed ? .error : .success }
        }
        // Only for links, which have no button to anchor to; taps ask at their own row.
        .alert(
            linked.map { "\($0.label)?" } ?? "",
            isPresented: isPresent($linked),
            presenting: linked
        ) { action in
            Button(action.label, role: action.isDestructive ? .destructive : nil) {
                actions.run(action, showOutput: action.kind == "command")
            }
            Button("Cancel", role: .cancel) {}
        } message: { action in
            if let description = action.description { Text(description) }
        }
        .alert("Unknown action", isPresented: isPresent($unknownLink), presenting: unknownLink) { _ in
            Button("OK", role: .cancel) {}
        } message: { id in
            Text("The server has no action called \(id).")
        }
        // an alert can't appear over a sheet, nor while one is leaving, and would be lost
        .task(id: RestartError(text: services.lastError, covered: covered)) {
            guard services.lastError != nil, !covered else { return }
            try? await Task.sleep(for: .milliseconds(700))
            if !Task.isCancelled { showingRestartError = true }
        }
        .alert(services.errorTitle, isPresented: $showingRestartError, presenting: services.lastError) { _ in
            Button("OK", role: .cancel) { services.lastError = nil }
        } message: { error in
            Text(error)
        }
    }

    private struct RestartError: Equatable {
        let text: String?
        let covered: Bool
    }

    private struct PendingLink: Equatable {
        let id: String?
        let loaded: Bool
        let covered: Bool
    }

    private var covered: Bool { showingSettings || actions.shown != nil || watch.detail != nil }

    private func isPresent<Value>(_ value: Binding<Value?>) -> Binding<Bool> {
        Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
    }

    @MainActor
    private func follow(_ route: Route) async {
        // a link must not throw away what is being typed
        if showingSettings, settingsEdited { return }
        let covered = self.covered
        showingSettings = false
        actions.shown = nil
        watch.closeDetail()
        if case .action = route {} else { pendingLink = nil }
        switch route {
        case .home: tab = .home; homePath = []
        case .services: tab = .home; homePath = [.services]
        case .backups: tab = .home; homePath = [.backups]
        case .server: tab = .home; homePath = [.server]
        case .watchNext: tab = .watch
        case .ai: tab = .ai
        case .actions: tab = .actions; actionsPath = []
        case .apps: tab = .actions; actionsPath = [.installs]
        case .action(let id):
            tab = .actions
            actionsPath = []
            pendingLink = id
            if actions.actions.isEmpty { await actions.load() }
            // an alert cannot appear while a sheet is still leaving
            if covered { try? await Task.sleep(for: .milliseconds(700)) }
            if actions.loaded, pendingLink == id {
                pendingLink = nil
                ask(about: id)
            }
        }
    }

    /// A link only ever asks. Any app or page can open one, so it must never run
    /// an action by itself, even one that needs no confirmation when tapped.
    private func ask(about id: String) {
        // without a list the error on the Actions screen says enough
        guard actions.loaded else { return }
        if let action = actions.actions.first(where: { $0.id == id }) {
            if let group = action.group, actions.groups.contains(where: { $0.name == group }) { actionsPath = [.group(group)] }
            // already going: its output is the answer
            guard !actions.isRunning(id) else { return actions.show(id) }
            linked = action
        } else {
            unknownLink = id
        }
    }
}

/// What is running, and how it ended, above the tabs. `isEnabled` needs iOS 26.1, the oldest supported.
private struct RunAccessory: ViewModifier {
    let store: ActionsStore

    func body(content: Content) -> some View {
        content.tabViewBottomAccessory(isEnabled: store.barVisible) { RunBar(store: store) }
    }
}
