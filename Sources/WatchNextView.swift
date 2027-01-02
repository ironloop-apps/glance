import SwiftUI
import UIKit

@Observable
final class WatchNextStore {
    private(set) var data: WatchNext?
    private(set) var loadError: String?
    private(set) var regenerating = false
    private(set) var requesting: Set<String> = []
    /// Titles requested this session, and why a request failed, by title.
    private(set) var requested: Set<String> = []
    private(set) var requestErrors: [String: String] = [:]
    var actionError: String?
    /// Turned down here; the server may still list them for a moment.
    private var hidden: Set<String> = []
    /// The open sheet, and how many times "Another" was pressed. Here rather than in
    /// the view, so a link can close the one and leaving the tab keeps the other.
    var detail: WatchDetail?
    var turn = 0
    private var misses = 0
    private(set) var stale: String?

    var library: [WatchLibraryItem] { (data?.library ?? []).filter { !hidden.contains($0.id) } }
    var discover: [WatchDiscoverItem] { (data?.discover ?? []).filter { !hidden.contains($0.id) } }

    func closeDetail() { detail = nil }

    private let server: Connection

    init(server: Connection = AppSettings.shared.connection) {
        self.server = server
    }

    /// Whether the server answered.
    @MainActor @discardableResult
    func load() async -> Bool {
        guard server.isConfigured else { return false }
        do {
            data = try await server.client.watchNext()
            loadError = nil
            misses = 0
            stale = nil
            return true
        } catch {
            if isCancellation(error) { return false }
            misses += 1
            // keep showing what we have; only an empty screen becomes an error
            if data == nil { loadError = error.localizedDescription } else if misses >= 2 { stale = error.localizedDescription }
            return false
        }
    }

    /// Asks the server for a fresh run, then polls until it is done. The model is
    /// slow, so this takes minutes; the shelves stay on screen meanwhile.
    @MainActor
    func regenerate() {
        guard !regenerating else { return }
        regenerating = true
        Task {
            defer { regenerating = false }
            let before = data?.generatedAt
            do {
                try await server.client.refreshWatchNext()
                var seen = false
                var answered = 0
                for _ in 0..<360 {
                    try await Task.sleep(for: .seconds(5))
                    guard await load() else { continue }
                    answered += 1
                    // the list from before says "not refreshing" too, until the server gets going
                    if data?.refreshing ?? false { seen = true; continue }
                    if seen || data?.generatedAt != before {
                        if let error = data?.error { actionError = error }
                        return
                    }
                    if answered >= 5 {
                        actionError = data?.error ?? "The server didn't start making new picks."
                        return
                    }
                }
                actionError = "No new picks after 30 minutes. The server may still be working on them."
            } catch {
                if !isCancellation(error) { actionError = error.localizedDescription }
            }
        }
    }

    @MainActor
    func request(_ item: WatchDiscoverItem) {
        guard !requesting.contains(item.id) else { return }
        requesting.insert(item.id)
        requestErrors[item.id] = nil
        Task {
            defer { requesting.remove(item.id) }
            do {
                _ = try await server.client.requestTitle(tmdbId: item.tmdbId, mediaType: item.mediaType)
                requested.insert(item.id)
            } catch APIError.server(409, _) {
                // asked for earlier, which is what was wanted
                requested.insert(item.id)
            } catch {
                if !isCancellation(error) { requestErrors[item.id] = error.localizedDescription }
            }
            await load()
        }
    }

    @MainActor
    func dismiss(_ item: WatchLibraryItem) {
        hide(item.id, title: item.title) { try await $0.dismissWatchNext(embyId: item.embyId) }
    }

    @MainActor
    func dismiss(_ item: WatchDiscoverItem) {
        hide(item.id, title: item.title) { try await $0.dismissWatchNext(tmdbId: item.tmdbId, mediaType: item.mediaType) }
    }

    /// Gone at once; back again when the server could not note it.
    @MainActor
    private func hide(_ id: String, title: String, tell: @escaping (APIClient) async throws -> Void) {
        hidden.insert(id)
        Task {
            do {
                try await tell(server.client)
            } catch {
                hidden.remove(id)
                if !isCancellation(error) { actionError = "\(title) is back in the list. \(error.localizedDescription)" }
            }
            await load()
        }
    }
}

/// Posters come from two places: a public URL and the library, which the API
/// proxies behind the key, so a plain AsyncImage cannot load those.
@MainActor
enum PosterCache {
    private static let cache = NSCache<NSString, UIImage>()

    /// Library posters are named by path, which means another picture on another server.
    static func clear() { cache.removeAllObjects() }

    static func image(for poster: String) async -> UIImage? {
        if let hit = cache.object(forKey: poster as NSString) { return hit }
        do {
            let data: Data
            if poster.hasPrefix("/") {
                data = try await AppSettings.shared.client.imageData(path: poster)
            } else if let url = URL(string: poster) {
                (data, _) = try await URLSession.shared.data(from: url)
            } else {
                return nil
            }
            guard let image = UIImage(data: data) else { return nil }
            cache.setObject(image, forKey: poster as NSString)
            return image
        } catch {
            return nil
        }
    }
}

/// Fills whatever frame it is given. Until there is an image, or without one, it
/// draws a quiet gradient from the title, so a shelf never shows grey holes.
struct PosterView: View {
    let poster: String
    let title: String
    /// Writes the title on the placeholder; not where the title is already over it.
    var named = true

    @State private var image: UIImage?

    var body: some View {
        Color.clear
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    placeholder
                }
            }
            .clipped()
            .accessibilityHidden(true)
            .task(id: poster) { image = await PosterCache.image(for: poster) }
    }

    private var placeholder: some View {
                    LinearGradient(
                        colors: [Color(hue: hue, saturation: 0.45, brightness: 0.6),
                                 Color(hue: hue, saturation: 0.6, brightness: 0.22)],
                        startPoint: .top, endPoint: .bottom
                    )
                    .overlay(alignment: .topLeading) {
                        if named {
                            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                                .minimumScaleFactor(0.7).padding(10)
                        }
                    }
    }

    // not hashValue, which changes with every launch
    private var hue: Double {
        Double(title.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) % 360 }) / 360
    }
}

enum WatchDetail: Identifiable {
    case library(WatchLibraryItem)
    case discover(WatchDiscoverItem)

    var id: String {
        switch self {
        case .library(let item): "library-\(item.id)"
        case .discover(let item): "discover-\(item.id)"
        }
    }
}

/// "2024, series"
private func facts(year: Int, series: Bool) -> String {
    let kind = series ? "series" : "film"
    return year > 0 ? "\(year), \(kind)" : kind.capitalized
}

/// One answer for tonight, then the shelves for when it is not the right one.
struct WatchNextView: View {
    @Bindable var store: WatchNextStore
    @Binding var showingSettings: Bool
    @State private var showingError = false

    var body: some View {
        Group {
            if !AppSettings.shared.isConfigured {
                ContentUnavailableView(
                    "Not connected",
                    systemImage: "play.tv",
                    description: Text("Add the server in Settings first.")
                )
            } else if let data = store.data {
                content(data)
            } else if let message = store.loadError {
                ContentUnavailableView {
                    Label("Can't load picks", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(message)
                } actions: {
                    RetryButton { await store.load() }
                }
            } else {
                ProgressView().controlSize(.large)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Tonight")
        .settingsButton($showingSettings) // before the page's own button, so the gear stays in its corner
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if store.regenerating || store.data?.refreshing == true {
                    ProgressView()
                } else {
                    Button("Make new picks", systemImage: "arrow.clockwise") { store.regenerate() }
                        .disabled(store.data == nil)
                }
            }
        }
        .pullToRefresh { await store.load() }
        .refreshShortcut { await store.load() }
        .autoRefresh(every: .seconds(120)) { await store.load() }
        .sheet(item: $store.detail) { WatchDetailSheet(detail: $0, store: store) }
        .sensoryFeedback(.selection, trigger: store.turn)
        // an alert can't appear over the details, nor while they are leaving, and would be lost
        .task(id: PendingError(text: store.actionError, covered: store.detail != nil)) {
            guard store.actionError != nil, store.detail == nil else { return }
            try? await Task.sleep(for: .milliseconds(700))
            if !Task.isCancelled { showingError = true }
        }
        .alert("Something went wrong", isPresented: $showingError, presenting: store.actionError) { _ in
            Button("OK", role: .cancel) { store.actionError = nil }
        } message: { error in
            Text(error)
        }
    }

    private struct PendingError: Equatable {
        let text: String?
        let covered: Bool
    }

    private func content(_ data: WatchNext) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if store.library.isEmpty, store.discover.isEmpty {
                    ContentUnavailableView(
                        "No picks yet",
                        systemImage: "play.tv",
                        description: Text(data.refreshing
                            ? "Picking titles for you now. This takes a few minutes."
                            : "Picks are made every night. The button at the top makes them now.")
                    )
                } else {
                    library(store.library)
                    if !store.discover.isEmpty {
                        shelfTitle("Not in your library yet")
                        shelf(store.discover) { item in
                            PosterCard(item: item, title: item.title, poster: item.poster,
                                       caption: store.requested.contains(item.id) ? "Requested" : facts(year: item.year, series: item.isSeries),
                                       show: { store.detail = .discover(item) },
                                       dismiss: { withAnimation { store.dismiss(item) } }).equatable()
                        }
                    }
                }
                footer(data)
            }
            .frame(maxWidth: .readable)
            .padding(.bottom)
            .frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder
    private func library(_ items: [WatchLibraryItem]) -> some View {
        if items.isEmpty {
            Text("Nothing left unwatched in your library.")
                .foregroundStyle(.secondary)
                .padding(.horizontal, 20)
        } else {
            let index = store.turn % items.count
            let pick = items[index]
            TonightCard(
                item: pick,
                another: items.count > 1 ? { withAnimation { store.turn += 1 } } : nil,
                show: { store.detail = .library(pick) },
                dismiss: { withAnimation { store.dismiss(pick) } }
            )
            .id(pick.id)
            .transition(.opacity)
            .padding(.horizontal)

            let rest = items.filter { $0.id != pick.id }
            if !rest.isEmpty {
                shelfTitle("Also in your library")
                shelf(rest) { item in
                    PosterCard(item: item, title: item.title, poster: item.poster, caption: facts(year: item.year, series: item.isSeries),
                               show: { store.detail = .library(item) },
                               dismiss: { withAnimation { store.dismiss(item) } }).equatable()
                }
            }
        }
    }

    private func shelfTitle(_ text: String) -> some View {
        SectionTitle(text).padding(.horizontal)
    }

    private func shelf<Item: Identifiable, Content: View>(
        _ items: [Item],
        @ViewBuilder card: @escaping (Item) -> Content
    ) -> some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 12) {
                ForEach(items) { item in card(item) }
            }
            .padding(.horizontal)
        }
        .scrollIndicators(.hidden)
    }

    private func footer(_ data: WatchNext) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if let made = data.generatedAt {
                Text(data.model == "heuristic"
                     ? "Ranked by your taste \(DateText.inline(made)); the AI was not available."
                     : "Picked by AI \(DateText.inline(made)).")
            }
            if let stale = store.stale { Text("Not updated: \(stale)") }
            if data.refreshing || store.regenerating { Text("New picks take a few minutes. These stay until then.") }
            if let error = data.error { Text("The last update failed: \(error)").foregroundStyle(.orange) }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 20)
        .padding(.top, 12)
    }
}

/// The answer: one title, why, and a way to start it or move on. Text sits on the
/// artwork, so its colours are fixed for both appearances.
private struct TonightCard: View {
    let item: WatchLibraryItem
    let another: (() -> Void)?
    let show: () -> Void
    let dismiss: () -> Void

    @Environment(\.openURL) private var openURL

    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.verticalSizeClass) private var height
    @Environment(\.dynamicTypeSize) private var typeSize

    /// A tall poster card only suits an upright phone; elsewhere the poster stands beside the text.
    private var beside: Bool { width == .regular || height == .compact }

    var body: some View {
        Group {
            if beside { wide } else { tall }
        }
        .clipShape(.rect(cornerRadius: 28))
        .contentShape(.rect(cornerRadius: 28))
        .onTapGesture(perform: show)
        .hoverEffect()
        .overlay(alignment: .topTrailing) { more }
    }

    private var tall: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 170)
            // the shade belongs to the text, so however long it gets it never sits on bright artwork
            VStack(alignment: .leading, spacing: 4) { words; buttons }
                .foregroundStyle(.white)
                .padding(18)
                .padding(.top, 70)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black.opacity(0.85), location: 0.4)],
                                           startPoint: .top, endPoint: .bottom))
        }
        .frame(minHeight: 380)
        .background { PosterView(poster: item.poster, title: item.title, named: false) }
    }

    private var wide: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 16)) : AnyLayout(HStackLayout(alignment: .top, spacing: 20))
        return layout {
            PosterView(poster: item.poster, title: item.title)
                .frame(width: 150, height: 225)
                .clipShape(.rect(cornerRadius: 16))
            VStack(alignment: .leading, spacing: 4) {
                words.padding(.trailing, 44)
                buttons.frame(maxWidth: 360)
            }
            .frame(maxWidth: .infinity, minHeight: 225, alignment: .leading)
        }
        .padding(18)
        .background(Color(.secondarySystemGroupedBackground))
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(item.title).font(.title.bold())
            Text(facts(year: item.year, series: item.isSeries)).font(.subheadline).opacity(0.8)
            Text(item.reason).font(.subheadline).padding(.top, 2)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { show() }
    }

    private var buttons: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
        return layout {
            if let link = item.url, let url = URL(string: link) {
                Button { openURL(url) } label: {
                    pill("Open", "play.fill")
                        .foregroundStyle(beside ? Color(.systemBackground) : .black)
                        .background(beside ? Color.primary : .white, in: .capsule)
                }
                .contentShape(.hoverEffect, .capsule)
                .hoverEffect()
                .accessibilityHint("Opens it in the player")
            }
            if let another {
                Button(action: another) {
                    pill("Another", "shuffle")
                        .background(beside ? Color(.secondarySystemFill) : .white.opacity(0.22), in: .capsule)
                }
                .contentShape(.hoverEffect, .capsule)
                .hoverEffect()
            }
        }
        .buttonStyle(PressableStyle())
        .padding(.top, 12)
    }

    private var more: some View {
        Menu {
            Button("Details", systemImage: "info.circle", action: show)
            Button("Not interested", systemImage: "eye.slash", role: .destructive, action: dismiss)
        } label: {
            Image(systemName: "ellipsis")
                .fontWeight(.semibold)
                .dynamicTypeSize(...DynamicTypeSize.accessibility1) // the circle keeps its size
                .foregroundStyle(beside ? Color.primary : .white)
                .frame(width: 44, height: 44)
                .background(beside ? Color(.secondarySystemFill) : .black.opacity(0.4), in: .circle)
        }
        .accessibilityLabel("More")
        .padding(10)
    }

    private func pill(_ title: String, _ symbol: String) -> some View {
        Label(title, systemImage: symbol)
            .font(.headline)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(maxWidth: .infinity, minHeight: 46)
    }
}

/// Poster, title and year. The reason is in the sheet, where there is room for it.
private struct PosterCard: View, Equatable {
    /// All of it: a tap opens it as it was given.
    let item: AnyHashable
    let title: String
    let poster: String
    let caption: String
    let show: () -> Void
    let dismiss: () -> Void

    @ScaledMetric(relativeTo: .subheadline) private var scaled: CGFloat = 112
    @Environment(\.dynamicTypeSize) private var typeSize
    // past this a poster is as tall as the screen
    private var width: CGFloat { wide == .regular ? min(scaled * 1.5, 220) : min(scaled, 180) }
    @Environment(\.horizontalSizeClass) private var wide

    /// A refresh of the page around it must leave it alone: worked out again, it rebuilds its open
    /// menu, and a tap in that moment is lost.
    nonisolated static func == (a: PosterCard, b: PosterCard) -> Bool {
        a.item == b.item && a.caption == b.caption
    }

    var body: some View {
        Button(action: show) {
            VStack(alignment: .leading, spacing: 2) {
                PosterView(poster: poster, title: title)
                    .frame(width: width, height: width * 1.5)
                    .clipShape(.rect(cornerRadius: 16))
                    .padding(.bottom, 5)
                Text(title).font(.subheadline.weight(.semibold)).lineLimit(typeSize.isAccessibilitySize ? 4 : 2, reservesSpace: true)
                Text(caption).font(.footnote).foregroundStyle(.secondary).lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
            }
            .frame(width: width, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(PressableStyle())
        .hoverEffect()
        .accessibilityElement(children: .combine)
        .contextMenu {
            Button("Details", systemImage: "info.circle", action: show)
            Button("Not interested", systemImage: "eye.slash", role: .destructive, action: dismiss)
        }
    }
}

private struct WatchDetailSheet: View {
    let detail: WatchDetail
    let store: WatchNextStore

    @Environment(\.dynamicTypeSize) private var typeSize

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        NavigationStack {
            ScrollView {
                Group {
                    switch detail {
                    case .library(let item):
                        content(poster: item.poster, title: item.title, facts: facts(year: item.year, series: item.isSeries),
                                reason: item.reason, overview: item.overview ?? "")
                    case .discover(let item):
                        content(poster: item.poster, title: item.title, facts: facts(year: item.year, series: item.isSeries),
                                reason: item.reason, overview: item.overview)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.bottom)
            }
            // the one thing to do, where the thumb is
            .safeAreaBar(edge: .bottom) { action.padding(.horizontal, 20).padding(.bottom, 8) }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu("More", systemImage: "ellipsis") {
                        Button("Not interested", systemImage: "eye.slash", role: .destructive) {
                            hide()
                            dismiss()
                        }
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func hide() {
        switch detail {
        case .library(let item): store.dismiss(item)
        case .discover(let item): store.dismiss(item)
        }
    }

    @ViewBuilder
    private var action: some View {
        switch detail {
        case .library(let item):
            if let link = item.url, let url = URL(string: link) {
                Button { openURL(url) } label: {
                    Label("Open", systemImage: "play.fill").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
            }
        case .discover(let item):
            request(item)
        }
    }

    // The sheet says what will happen, so the button needs no second question.
    private func request(_ item: WatchDiscoverItem) -> some View {
        VStack(spacing: 6) {
            if store.requested.contains(item.id) {
                Label("Requested", systemImage: "checkmark")
                    .font(.headline)
                    .foregroundStyle(.green)
                    .frame(maxWidth: .infinity, minHeight: 50)
            } else {
                Button { store.request(item) } label: {
                    Group {
                        if store.requesting.contains(item.id) { ProgressView() } else { Text("Request") }
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
                .disabled(store.requesting.contains(item.id))
                if let error = store.requestErrors[item.id] {
                    Text(error).font(.footnote).foregroundStyle(.red)
                } else {
                    Text(item.isSeries ? "Asks for every season." : "Asks for this film.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder
    private func content(poster: String, title: String, facts: String, reason: String, overview: String) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 16)) : AnyLayout(HStackLayout(alignment: .top, spacing: 16))
            layout {
                PosterView(poster: poster, title: title)
                    .frame(width: 112, height: 168)
                    .clipShape(.rect(cornerRadius: 16))
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.title2.bold())
                    Text(facts).font(.subheadline).foregroundStyle(.secondary)
                    Text(reason).font(.subheadline).padding(.top, 4)
                }
            }
            if !overview.isEmpty {
                Text(overview).foregroundStyle(.secondary)
            }
        }
    }
}
