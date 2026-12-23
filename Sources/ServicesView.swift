import SwiftUI

@Observable
final class ServicesStore {
    enum State {
        case loading
        case loaded([Service])
        case failed(String)
    }

    private(set) var state: State = .loading
    private(set) var restarting: Set<String> = []
    var lastError: String?
    /// Why the list on screen is not the latest, after more than one miss.
    private(set) var stale: String?

    // One failure on an empty screen is usually a restarted task or a slow
    // first connection; only a second one is worth showing.
    private var consecutiveFailures = 0

    private let settings: AppSettings

    init(settings: AppSettings = .shared) {
        self.settings = settings
    }

    @MainActor
    func load() async {
        do {
            let list = try await settings.client.services()
            // the server answers even when it cannot see its services
            if let why = list.error, !why.isEmpty, list.services.isEmpty { throw APIError.transport(why.asSentence) }
            state = .loaded(list.services)
            consecutiveFailures = 0
            stale = nil
        } catch {
            if isCancellation(error) { return }
            // keep showing what we have; only an empty screen becomes an error
            consecutiveFailures += 1
            if case .loaded = state {
                if consecutiveFailures >= 2 { stale = error.localizedDescription }
                return
            }
            if consecutiveFailures >= 2 {
                state = .failed(error.localizedDescription)
            } else {
                state = .loading
                try? await Task.sleep(for: .seconds(1))
                await load()
            }
        }
    }

    /// Fires the restart and returns at once; the row shows it in flight and the
    /// next poll reflects the real state.
    @MainActor
    func restart(_ name: String) {
        guard !restarting.contains(name) else { return }
        restarting.insert(name)
        Task {
            do {
                try await settings.client.restart(service: name)
            } catch APIError.transport {
                // restarting what carries the connection drops the answer, not the restart
                lastError = "The connection dropped before the server answered. \(name) may have restarted; its state here will tell."
            } catch {
                lastError = "\(name): \(error.localizedDescription)"
            }
            await load()
            restarting.remove(name)
        }
    }

    @MainActor
    func reset() { state = .loading; stale = nil; consecutiveFailures = 0; lastError = nil }
}

/// Trouble first, with the fix on the row. Healthy services only show what they use.
struct ServicesView: View {
    let store: ServicesStore
    let uptime: Uptime?
    @State private var query = ""
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Group {
            switch store.state {
            case .loading:
                ProgressView().controlSize(.large)
            case .failed(let message):
                ContentUnavailableView {
                    Label("Can't load services", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(message)
                } actions: {
                    Button("Retry") { Task { await store.load() } }
                }
            case .loaded(let services):
                list(services)
            }
        }
        .readableList()
        .navigationTitle("Services")
        .searchable(text: $query, prompt: "Search services")
        .refreshable { await store.load() }
        .autoRefresh(every: .seconds(15)) { await store.load() }
    }

    private func list(_ services: [Service]) -> some View {
        let shown = services.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }
        let attention = shown.filter(\.needsAttention)
        let healthy = shown.filter { !$0.needsAttention }
        let down = (uptime?.down ?? []).filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }

        return List {
            if let stale = store.stale { StaleNote(stale) }
            if !attention.isEmpty {
                Section("Needs attention") {
                    ForEach(attention) { row($0) }
                }
            }
            if !down.isEmpty {
                Section("Monitors down") {
                    ForEach(down) { monitor in
                        Label {
                            EdgePair(leading: monitor.name, trailing: monitor.state)
                        } icon: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
                        }
                    }
                }
            }
            if !healthy.isEmpty {
                Section {
                    ForEach(healthy) { row($0) }
                } header: {
                    Text("\(healthy.count) healthy")
                } footer: {
                    if let uptime, uptime.total > 0 { Text("\(uptime.up) of \(uptime.total) monitors up") }
                }
            }
        }
        .overlay {
            if shown.isEmpty, down.isEmpty, !query.isEmpty { ContentUnavailableView.search(text: query) }
        }
    }

    private func row(_ service: Service) -> some View {
        NavigationLink(value: HomePlace.service(service.name)) {
            let layout = typeSize.isAccessibilitySize && service.needsAttention
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 12))
            layout {
                if service.needsAttention {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.red).accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(service.name)
                    if service.needsAttention {
                        Text(service.status ?? service.stateLabel).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                if service.needsAttention {
                    RestartButton(name: service.name, store: store)
                } else if store.restarting.contains(service.name) {
                    ProgressView()
                } else if service.hasStats {
                    Text(ByteText.memory(service.memUsage ?? 0))
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// Asks at the button, then shows the restart in place.
struct RestartButton: View {
    let name: String
    let store: ServicesStore

    @State private var confirming = false

    var body: some View {
        if store.restarting.contains(name) {
            ProgressView()
        } else {
            Button("Restart") { confirming = true }
                .font(.subheadline.weight(.semibold))
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .fixedSize()
                .frame(minHeight: 44)
                .contentShape(.rect)
                .accessibilityLabel("Restart \(name)")
                .confirmationDialog("Restart \(name)?", isPresented: $confirming, titleVisibility: .visible) {
                    Button("Restart", role: .destructive) { store.restart(name) }
                    Button("Cancel", role: .cancel) {}
                }
        }
    }
}

/// Finds the service by name, so a link from Home stays live while it restarts.
struct ServiceScreen: View {
    let name: String
    let store: ServicesStore
    /// From the status summary, until the full list has loaded.
    let known: Service?

    private var service: Service? {
        if case .loaded(let list) = store.state, let found = list.first(where: { $0.name == name }) { return found }
        return known
    }

    var body: some View {
        List {
            if service != nil, let stale = store.stale { StaleNote(stale) }
            if let service {
                Section {
                    LabeledContent("State", value: service.state.capitalized)
                    if let health = service.health {
                        LabeledContent("Health", value: health.capitalized)
                    }
                    if let status = service.status {
                        LabeledContent("Status", value: status)
                    }
                    if service.hasStats {
                        LabeledContent("CPU", value: String(format: "%.1f%%", service.cpuPercent ?? 0))
                        LabeledContent("Memory", value: ByteText.memory(service.memUsage ?? 0))
                    }
                }
                Section {
                    HStack {
                        Text("Restart this service")
                        Spacer()
                        RestartButton(name: name, store: store)
                    }
                }
                Section {
                    if let image = service.image {
                        LabeledContent("Image", value: image)
                    }
                    if let project = service.project {
                        LabeledContent("Project", value: project)
                    }
                    if let created = service.createdAt {
                        LabeledContent("Created", value: DateText.moment(created))
                    }
                }
            }
        }
        .overlay {
            if service == nil {
                switch store.state {
                case .loading: ProgressView()
                case .loaded: ContentUnavailableView("\(name) is gone", systemImage: "shippingbox", description: Text("The server no longer has a service with this name."))
                case .failed(let message): ContentUnavailableView("Can't load it", systemImage: "exclamationmark.triangle", description: Text(message))
                }
            }
        }
        .readableList()
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await store.load() }
        .autoRefresh(every: .seconds(15)) { await store.load() }
    }
}
