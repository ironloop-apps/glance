import SwiftUI

/// The tabs, and everything that can happen on any of them: links, the output
/// sheet, the bar for running actions and restart failures.
struct RootView: View {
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
    @State private var unknownLink: String?

    /// Raised when Settings closes with another server, to start over with it.
    @State private var connection = 0
    @State private var connectedTo = RootView.server

    var body: some View {
        TabView(selection: $tab) {
            Tab("Home", systemImage: "house", value: AppTab.home) {
                NavigationStack(path: $homePath) {
                    HomeView(status: status, services: services, actions: actions, ai: ai,
                             showingSettings: $showingSettings,
                             open: { homePath.append($0) },
                             openAI: { tab = .ai },
                             settingsClosed: applySettings)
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
        .whileVisible(restart: connection) { await status.run() }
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
        .alert("Restart failed", isPresented: isPresent($services.lastError), presenting: services.lastError) { _ in
            Button("OK", role: .cancel) {}
        } message: { error in
            Text(error)
        }
    }

    private static var server: [String] {
        let settings = AppSettings.shared
        return [settings.baseURL, settings.apiKey, settings.sideloadURL, settings.sideloadKey]
    }

    /// Nothing changes while an address is being typed; closing Settings applies it.
    private func applySettings() {
        guard connectedTo != Self.server else { return }
        connectedTo = Self.server
        status.reset(); services.reset(); actions.reset(); ai.reset(); watch.reset(); apps.reset()
        homePath = []
        actionsPath = []
        connection += 1
        Task {
            await actions.load()
            await ai.load()
            await watch.load()
        }
    }

    private func isPresent<Value>(_ value: Binding<Value?>) -> Binding<Bool> {
        Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
    }

    @MainActor
    private func follow(_ route: Route) async {
        let covered = showingSettings || actions.shown != nil || watch.detail != nil
        showingSettings = false
        actions.shown = nil
        watch.closeDetail()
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
            if actions.actions.isEmpty { await actions.load() }
            // an alert cannot appear while a sheet is still leaving
            if covered { try? await Task.sleep(for: .milliseconds(700)) }
            ask(about: id)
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

/// `isEnabled` needs iOS 26.1. Before that an accessory cannot be hidden without
/// leaving an empty bar, so 26.0 goes without; tiles and rows still show progress.
private struct RunAccessory: ViewModifier {
    let store: ActionsStore

    func body(content: Content) -> some View {
        if #available(iOS 26.1, *) {
            content.tabViewBottomAccessory(isEnabled: store.barVisible) { RunBar(store: store) }
        } else {
            content
        }
    }
}
