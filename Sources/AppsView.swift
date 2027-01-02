import SwiftUI
import UIKit

@Observable
final class SideloadStore {
    private(set) var apps: [SideloadApp] = []
    private(set) var loadError: String?
    private(set) var updating: Set<String> = []
    /// How the last update of each app went.
    private(set) var outcomes: [String: Outcome] = [:]
    private(set) var loaded = false
    /// Each app's own icon, once the server sent it.
    private(set) var icons: [String: Data] = [:]
    /// The signed build an icon was asked for: another one may have another icon.
    private var iconBuilds: [String: Date] = [:]
    private var updateTasks: [String: Task<Void, Never>] = [:]

    struct Outcome {
        let text: String
        let failed: Bool
    }

    let server: Connection

    init(server: Connection = AppSettings.shared.connection) {
        self.server = server
    }

    @MainActor
    func cancelUpdates() {
        updateTasks.values.forEach { $0.cancel() }
        updateTasks.removeAll()
        updating.removeAll()
    }

    @MainActor
    func load() async {
        guard server.isSideloadConfigured else { return }
        do {
            apps = try await server.sideloadClient.sideloadApps()
            loadError = nil
            loaded = true
            await loadIcons()
        } catch is CancellationError {
            // a restarted refresh task; keep what is on screen
        } catch {
            loadError = error.localizedDescription
        }
    }

    /// One that fails leaves the plain symbol, and is asked for again with the next load.
    @MainActor
    private func loadIcons() async {
        for app in apps {
            guard let build = app.state?.signedAt, iconBuilds[app.id] != build else { continue }
            do {
                let data = try await server.sideloadClient.sideloadIcon(app: app.id)
                guard still(app.id, build) else { continue }
                icons[app.id] = data
                iconBuilds[app.id] = build
            } catch APIError.server(404, _) {
                guard still(app.id, build) else { continue }
                icons[app.id] = nil
                iconBuilds[app.id] = build // it has none
            } catch {}
        }
    }

    /// A newer build may have come in while its icon was on the way: that one asks for its own.
    private func still(_ id: String, _ build: Date) -> Bool { apps.first { $0.id == id }?.state?.signedAt == build }

    /// Fires the refresh and polls its job, so the tap never waits on a
    /// download and a signing run, and other apps stay usable.
    @MainActor
    func update(_ app: SideloadApp, select: String? = nil) {
        guard !updating.contains(app.id) else { return }
        updating.insert(app.id)
        outcomes[app.id] = nil
        updateTasks[app.id] = Task {
            defer {
                updating.remove(app.id)
                updateTasks.removeValue(forKey: app.id)
            }
            do {
                let client = server.sideloadClient
                var job = try await client.refreshSideload(app: app.id, select: select)
                let deadline = Date().addingTimeInterval(900)
                var misses = 0
                while job.isRunning, Date() < deadline {
                    try await Task.sleep(for: .seconds(2))
                    do {
                        job = try await client.sideloadJob(id: job.id)
                        misses = 0
                    } catch {
                        // the server keeps going when the phone loses signal or sleeps
                        misses += 1
                        if misses >= 15 || isCancellation(error) { throw error }
                    }
                }
                switch job.state {
                case .done: outcomes[app.id] = Outcome(text: job.changed ? "Updated, ready to install" : "Already up to date", failed: false)
                case .failed: outcomes[app.id] = Outcome(text: job.error ?? "Update failed", failed: true)
                case .running: outcomes[app.id] = Outcome(text: "Still updating after 15 minutes. Check again later.", failed: true)
                case .unknown: outcomes[app.id] = Outcome(text: "The server's answer wasn't understood. Glance may need an update.", failed: true)
                }
                await load()
            } catch {
                if !isCancellation(error) {
                    outcomes[app.id] = Outcome(text: error.localizedDescription, failed: true)
                }
            }
        }
    }
}

/// Finds the app by its ID, so a link or a refresh cannot leave a dead screen.
struct BuildsScreen: View {
    let id: String
    let store: SideloadStore

    var body: some View {
        if let app = store.apps.first(where: { $0.id == id }) {
            BuildsView(app: app, store: store)
        } else if !store.loaded, store.loadError == nil {
            ProgressView().controlSize(.large).task { await store.load() }
        } else {
            ContentUnavailableView("No such app", systemImage: "square.grid.2x2")
        }
    }
}

struct AppsView: View {
    /// Outlives this screen, so an update is still shown after leaving and coming back.
    let store: SideloadStore
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Group {
            if !AppSettings.shared.isSideloadConfigured {
                ContentUnavailableView(
                    "App installs not set up",
                    systemImage: "square.and.arrow.down",
                    description: Text("Add the address and key under App installs in Settings, on the Home tab.")
                )
            } else {
                list
            }
        }
        .navigationTitle("Install apps")
    }

    private var list: some View {
        List {
            if let loadError = store.loadError { LoadFailure(loadError) { await store.load() } }
            ForEach(store.apps) { app in
                Section {
                    row(app)
                    NavigationLink("Choose a build", value: ActionPlace.builds(app.id))
                        .accessibilityLabel("Choose a build of \(app.name)")
                        .disabled(store.updating.contains(app.id))
                }
            }
        }
        .overlay {
            if !store.loaded, store.loadError == nil {
                ProgressView()
            } else if store.loaded, store.apps.isEmpty {
                ContentUnavailableView("No apps", systemImage: "square.grid.2x2")
            }
        }
        .readableList()
        .pullToRefresh { await store.load() }
        .refreshShortcut { await store.load() }
        .autoRefresh(every: .seconds(60)) { await store.load() }
    }

    private func row(_ app: SideloadApp) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                AppIcon(data: store.icons[app.id], id: app.id)
                VStack(alignment: .leading, spacing: 2) {
                    Text(app.name).font(.headline)
                    Text(state(of: app)).font(.subheadline).foregroundStyle(.secondary)
                    if let outcome = store.outcomes[app.id] {
                        Text(outcome.text)
                            .font(.subheadline)
                            .foregroundStyle(outcome.failed ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                    }
                }
            }
            if store.updating.contains(app.id) {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Fetching and signing").font(.subheadline).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            } else {
                let layout = typeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
                layout {
                    if let link = app.installUrl, let url = URL(string: link) {
                        Button("Install") { openURL(url) }.buttonStyle(.borderedProminent)
                            .accessibilityLabel("Install \(app.name)")
                    }
                    Button(app.state == nil ? "Sign" : "Update") { store.update(app) }.buttonStyle(.bordered)
                        .accessibilityLabel("\(app.state == nil ? "Sign" : "Update") \(app.name)")
                }
                .fontWeight(.semibold)
                .buttonBorderShape(.capsule)
            }
        }
        .padding(.vertical, 4)
    }

    private func state(of app: SideloadApp) -> String {
        guard let state = app.state else { return "Not signed yet" }
        let chosen = state.pinned == true ? " (chosen by you)" : ""
        return "\(state.tag)\(chosen), signed \(state.signedAt.formatted(.relative(presentation: .named)))"
    }
}

/// The app's own icon, or a plain one in its place.
private struct AppIcon: View {
    let data: Data?
    let id: String

    @ScaledMetric(relativeTo: .body) private var side: CGFloat = 40

    var body: some View {
        if let data, let image = UIImage(data: data) {
            let size = min(side, 60)
            let shape = RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .frame(width: size, height: size)
                .clipShape(shape)
                .overlay { shape.strokeBorder(.primary.opacity(0.12), lineWidth: 0.5) }
                .accessibilityHidden(true)
        } else {
            AreaIcon(symbol: "app.fill", color: AreaColor.pick(id), full: 40)
        }
    }
}

struct BuildsView: View {
    let app: SideloadApp
    let store: SideloadStore

    @Environment(\.dismiss) private var dismiss
    @State private var builds: [SideloadBuild] = []
    @State private var loading = true
    @State private var loadError: String?
    @State private var page = 1
    @State private var hasMore = true
    @State private var manual = ""

    var body: some View {
        List {
            if let loadError { LoadFailure(loadError) { await load() } }
            Section {
                TextField("Tag, run ID or run URL", text: $manual)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .onSubmit(useManual)
                Button("Use this build", action: useManual)
                    .disabled(Self.selector(from: manual) == nil)
            } header: {
                Text("Pick any build")
            } footer: {
                Text("A release tag, an Actions run ID, or a link copied from GitHub. It need not be in the lists below.")
            }
            section("Releases", kind: "release")
            section("Actions runs", kind: "run")
            if !loading, loadError == nil, builds.isEmpty {
                Text("No builds found").foregroundStyle(.secondary)
            }
            if hasMore, !builds.isEmpty {
                Button(loading ? "Loading" : "Load more") { Task { await load(page: page + 1) } }
                    .disabled(loading)
            }
        }
        .overlay { if loading, builds.isEmpty { ProgressView() } }
        .readableList()
        .navigationTitle(app.name)
        .navigationBarTitleDisplayMode(.inline)
        .pullToRefresh { await load() }
        .refreshShortcut { await load() }
        // coming back from another tab must not fetch, or drop, the pages already here
        .task { if builds.isEmpty { await load() } }
    }

    @ViewBuilder
    private func section(_ title: String, kind: String) -> some View {
        let items = builds.filter { $0.kind == kind }
        if !items.isEmpty {
            Section(title) {
                ForEach(items) { build in
                    Button {
                        store.update(app, select: build.selector)
                        dismiss()
                    } label: {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(build.label).foregroundStyle(.primary)
                            if build.hasDate {
                                Text(build.date, format: .relative(presentation: .named))
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
    }

    private func useManual() {
        guard let selector = Self.selector(from: manual) else { return }
        store.update(app, select: selector)
        dismiss()
    }

    /// Accepts "tag:x" / "run:123" as typed, a bare run ID, a run or release
    /// URL pasted from GitHub, or a bare tag name.
    static func selector(from raw: String) -> String? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if ["tag:", "run:", "eas:"].contains(where: text.hasPrefix) { return text }
        if text.allSatisfy(\.isNumber) { return "run:" + text }
        if UUID(uuidString: text) != nil { return "eas:" + text.lowercased() }
        if let range = text.range(of: "/actions/runs/") {
            let digits = String(text[range.upperBound...].prefix(while: \.isNumber))
            if !digits.isEmpty { return "run:" + digits }
        }
        if let range = text.range(of: "/releases/tag/") {
            let tag = String(text[range.upperBound...].prefix(while: { $0 != "/" && $0 != "?" && $0 != "#" }))
            if !tag.isEmpty { return "tag:" + tag }
        }
        return text.contains("/") || text.contains(" ") ? nil : "tag:" + text
    }

    @MainActor
    private func load(page next: Int = 1) async {
        loading = true
        defer { loading = false }
        do {
            let fetched = try await store.server.sideloadClient.sideloadBuilds(app: app.id, page: next)
            // the first page again is a refresh: what is new belongs at the top
            let known = next == 1 ? [] : Set(builds.map(\.id))
            let fresh = fetched.filter { !known.contains($0.id) }
            builds = next == 1 ? fresh : builds + fresh
            page = next
            hasMore = next == 1 ? !builds.isEmpty : !fresh.isEmpty
            loadError = nil
        } catch is CancellationError {
        } catch {
            loadError = error.localizedDescription
        }
    }
}
