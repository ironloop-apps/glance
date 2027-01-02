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

    @State private var status: StatusStore
    @State private var services: ServicesStore
    @State private var actions: ActionsStore
    @State private var problems: ProblemStore
    @State private var ask = AskStore()
    @State private var buy = BuyStore()
    @State private var buyPath: [BuyPlace] = []
    @State private var history = HistoryStore()
    @State private var ai = AIStore()
    @State private var background = BackgroundStore()
    @State private var checkup = CheckupStore()
    @State private var books = BookPoolStore()
    @State private var watch = WatchNextStore()
    @State private var apps = SideloadStore()

    @State private var tab: AppTab = .home
    @State private var homePath: [HomePlace] = []
    @State private var actionsPath: [ActionPlace] = []
    @State private var aiPath: [AIPlace] = []
    @State private var showingSettings = false
    @State private var showingAsk = false
    @State private var showingBuy = false
    @State private var darkroom = DarkroomStore()
    @State private var showingDarkroom = false

    /// Set by a link: the action it asks about, once the list has loaded.
    @State private var linked: HomelabAction?
    @State private var pendingLink: PendingActionLink?
    @State private var unknownLink: String?
    @State private var unavailableLink: HomelabAction?
    @State private var showingRestartError = false
    @State private var settingsEdited = false

    @Environment(\.scenePhase) private var scenePhase

    init(settingsClosed: @escaping () -> Void) {
        self.settingsClosed = settingsClosed
        let status = StatusStore()
        let services = ServicesStore()
        let actions = ActionsStore()
        _status = State(initialValue: status)
        _services = State(initialValue: services)
        _actions = State(initialValue: actions)
        _problems = State(initialValue: ProblemStore(services: services, actions: actions) {
            await status.load()
            await services.load()
        })
    }

    private var homeFindings: [Finding] {
        guard let current = status.status else { return [] }
        return Findings.all(in: current, ai: ai.status, checkup: checkup.unseen)
    }

    // In three parts: as one chain the compiler gives up on it.
    var body: some View { withAlerts }

    private var tabs: some View {
        TabView(selection: $tab) {
            Tab("Home", systemImage: "house", value: AppTab.home) {
                NavigationStack(path: $homePath) {
                    HomeView(status: status, services: services, actions: actions, ai: ai, checkup: checkup,
                             problems: problems, ask: ask, buy: buy, darkroom: darkroom, history: history,
                             showingSettings: $showingSettings,
                             open: { if homePath.last != $0 { homePath.append($0) } },
                             replaceTop: { place in
                                 if !homePath.isEmpty { homePath[homePath.count - 1] = place }
                             },
                             openAsk: { showingAsk = true },
                             openBuy: { showingBuy = true },
                             openDarkroom: { showingDarkroom = true },
                             openAI: { tab = .ai; aiPath = [] },
                             openCheckup: { tab = .ai; aiPath = [.checkup] })
                        .settingsButton($showingSettings)
                }
            }
            Tab("Actions", systemImage: "bolt", value: AppTab.actions) {
                NavigationStack(path: $actionsPath) { ActionsView(store: actions, apps: apps).settingsButton($showingSettings) }
            }
            Tab("Watch", systemImage: "play.tv", value: AppTab.watch) {
                NavigationStack { WatchNextView(store: watch, showingSettings: $showingSettings) }
            }
            Tab("AI", systemImage: "sparkles", value: AppTab.ai) {
                NavigationStack(path: $aiPath) { AIView(store: ai, background: background, checkup: checkup, books: books).settingsButton($showingSettings) }
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        .modifier(RunAccessory(store: actions))
    }

    private var withWork: some View {
        tabs
        .whileVisible { await status.run() }
        .autoRefresh(every: .seconds(60)) { await actions.load() }
        // quota moves slowly; the AI tab itself asks more often
        .autoRefresh(every: .seconds(300)) {
            await ai.load()
            await checkup.load()
            await history.load()
            await buy.load()
            await darkroom.load()
        }
        .onOpenURL { url in
            guard let route = Route(url: url) else { return }
            Task { await follow(route) }
        }
        .sheet(isPresented: $showingSettings, onDismiss: closeSettings) { SettingsView(settings: .shared, edited: $settingsEdited) }
        .sheet(item: $actions.shown) { RunSheet(run: $0, store: actions) }
        .sheet(isPresented: $showingAsk) {
            AskSheet(store: ask, problems: problems, findings: homeFindings) { place in
                HomeDestinationView(place: place, status: status, services: services, actions: actions, history: history)
            }
        }
        .sheet(isPresented: $showingBuy, onDismiss: { buyPath = [] }) { BuySheet(store: buy, path: $buyPath) }
        // What was put off comes again the next time.
        .fullScreenCover(isPresented: $showingDarkroom, onDismiss: { darkroom.startOver() }) { DarkroomView(store: darkroom) }
        // the list of actions waits a minute between tries; the server just came back
        .onChange(of: status.fresh) { _, fresh in
            if fresh, !actions.loaded { Task { await actions.load() } }
            if fresh, !history.loaded { Task { await history.load() } }
            if fresh, !buy.loaded { Task { await buy.load() } }
            if fresh, darkroom.state == nil { Task { await darkroom.load() } }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { pendingLink = nil }
        }
        .onChange(of: tab) { _, newTab in
            if newTab != .actions { pendingLink = nil }
        }
        .task(id: PendingLinkKey(link: pendingLink, loaded: actions.loaded, covered: covered)) {
            await askPendingLink()
        }
        .sensoryFeedback(.error, trigger: actions.refused)
        .sensoryFeedback(trigger: actions.finished?.id) { _, _ in finishFeedback }
    }

    private var withAlerts: some View {
        withWork
        // Only for links, which have no button to anchor to; taps ask at their own row.
        .alert(
            linkedTitle,
            isPresented: isPresent($linked),
            presenting: linked
        ) { action in
            Button(mayBeRunning(action) ? "Run again" : action.label, role: action.isDestructive ? .destructive : nil) {
                actions.run(action, showOutput: action.kind == "command")
            }
            Button("Cancel", role: .cancel) {}
        } message: { action in
            if mayBeRunning(action) {
                Text(action.description ?? action.label)
            } else if let description = action.description {
                Text(description)
            }
        }
        .alert("Unknown action", isPresented: isPresent($unknownLink), presenting: unknownLink) { _ in
            Button("OK", role: .cancel) {}
        } message: { id in
            Text("The server has no action called \(id).")
        }
        .alert("Action unavailable", isPresented: isPresent($unavailableLink), presenting: unavailableLink) { _ in
            Button("OK", role: .cancel) {}
        } message: { action in
            Text("\(action.label) isn't available right now.")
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

    private func closeSettings() {
        let now = AppSettings.shared.connection
        if now.sideloadURL != apps.server.sideloadURL || now.sideloadKey != apps.server.sideloadKey {
            apps.cancelUpdates()
            apps = SideloadStore(server: now)
        }
        settingsClosed()
    }

    private var finishFeedback: SensoryFeedback? {
        switch actions.finished?.state {
        case .succeeded?: return .success
        case .failed?: return .error
        case .running?, .unknown?, nil: return nil
        }
    }

    private func mayBeRunning(_ action: HomelabAction) -> Bool {
        actions.uncertain.contains(action.id) || actions.lost.contains(action.id)
    }

    private var linkedTitle: String {
        guard let linked else { return "" }
        return mayBeRunning(linked) ? "It may already be running. Run again?" : "\(linked.label)?"
    }

    /// Asks about a link's action once the list is there and nothing covers the screen, for a minute.
    @MainActor
    private func askPendingLink() async {
        guard let pending = pendingLink else { return }
        let remaining = 60 - Date().timeIntervalSince(pending.receivedAt)
        guard remaining > 0 else {
            pendingLink = nil
            return
        }
        guard actions.loaded, !covered else {
            try? await Task.sleep(for: .seconds(remaining))
            if !Task.isCancelled, pendingLink == pending { pendingLink = nil }
            return
        }
        try? await Task.sleep(for: .milliseconds(700))
        guard !Task.isCancelled, pendingLink == pending else { return }
        pendingLink = nil
        guard Date().timeIntervalSince(pending.receivedAt) < 60 else { return }
        tab = .actions
        ask(about: pending.id)
    }

    private struct RestartError: Equatable {
        let text: String?
        let covered: Bool
    }

    private struct PendingActionLink: Equatable {
        let id: String
        let receivedAt: Date
    }

    private struct PendingLinkKey: Equatable {
        let link: PendingActionLink?
        let loaded: Bool
        let covered: Bool
    }

    private var covered: Bool {
        showingSettings || showingAsk || showingBuy || showingDarkroom || actions.shown != nil || watch.detail != nil
            || linked != nil || unknownLink != nil || unavailableLink != nil || showingRestartError
    }

    private func isPresent<Value>(_ value: Binding<Value?>) -> Binding<Bool> {
        Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
    }

    @MainActor
    private func follow(_ route: Route) async {
        // a link must not throw away what is being typed
        if showingSettings, settingsEdited { return }
        let covered = self.covered
        showingSettings = false
        showingAsk = false
        showingDarkroom = false
        // what is being typed or looked at there stays
        if route != .buy { showingBuy = false }
        actions.shown = nil
        watch.closeDetail()
        linked = nil
        unknownLink = nil
        unavailableLink = nil
        showingRestartError = false
        if case .action = route {} else { pendingLink = nil }
        switch route {
        case .home: tab = .home; homePath = []
        case .services: tab = .home; homePath = [.services]
        case .backups: tab = .home; homePath = [.backups]
        case .server: tab = .home; homePath = [.server]
        case .watchNext: tab = .watch
        case .ai: tab = .ai; aiPath = []
        case .checkup: tab = .ai; aiPath = [.checkup]
        case .actions: tab = .actions; actionsPath = []
        case .apps: tab = .actions; actionsPath = [.installs]
        case .ask:
            tab = .home
            homePath = []
            showingAsk = true
        case .buy:
            tab = .home
            homePath = []
            showingBuy = true
        case .problem(let subject):
            tab = .home
            let match = homeFindings.first { $0.subject == subject }
            if history.unsupported || problems.unsupported {
                if let place = match.flatMap({ HomeView.homePlace(for: $0.target) }) ?? subject.fallbackHomePlace {
                    homePath = [place]
                } else {
                    homePath = []
                }
            } else {
                homePath = [.problem(subject, title: match?.title ?? subject.name, level: match?.level, target: match?.target)]
            }
        case .action(let id):
            tab = .actions
            actionsPath = []
            let pending = PendingActionLink(id: id, receivedAt: Date())
            pendingLink = pending
            if actions.actions.isEmpty { await actions.load() }
            // an alert cannot appear while a sheet is still leaving
            if covered { try? await Task.sleep(for: .milliseconds(700)) }
            if actions.loaded, !self.covered, pendingLink == pending,
               Date().timeIntervalSince(pending.receivedAt) < 60 {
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
            if action.id.hasPrefix("ai-") {
                tab = .ai
                return
            }
            // already going: its output is the answer
            guard !actions.isRunning(id) else { return actions.show(id) }
            guard action.isAvailable else {
                unavailableLink = action
                return
            }
            if let group = action.group, actions.groups.contains(where: { $0.name == group }) { actionsPath = [.group(group)] }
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
