import SwiftUI
import UIKit

/// Which accounts answer for every app at home, in the order they are asked, and what is
/// left of each; then what the server writes on its own with what is left.
struct AIView: View {
    let store: AIStore
    let background: BackgroundStore
    let checkup: CheckupStore
    let books: BookPoolStore

    @Environment(\.horizontalSizeClass) private var size
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Group {
            if !AppSettings.shared.isConfigured {
                ContentUnavailableView("Not connected", systemImage: "sparkles",
                                       description: Text("Add the server in Settings first."))
            } else if showList {
                if twoLists {
                    // an iPad has room for who answers beside what is written with it
                    HStack(spacing: 0) {
                        List { answering }.readableList()
                        List { writing }.readableList()
                    }
                    // a hard edge would fill only the half of the bar above the list that was scrolled
                    .scrollEdgeEffectStyle(.soft, for: .top)
                } else {
                    List { answering; writing }.readableList()
                }
            } else if store.unsupported {
                ContentUnavailableView("Not on this server yet", systemImage: "sparkles",
                                       description: Text("The server does not offer a choice of AI."))
            } else if let error = store.loadError {
                ContentUnavailableView {
                    Label("Can't load AI", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error)
                } actions: {
                    RetryButton { await loadBoth() }
                }
            } else {
                ProgressView().controlSize(.large)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemGroupedBackground))
        .navigationTitle("AI")
        // a large title follows one list, and the other would scroll under it
        .navigationBarTitleDisplayMode(twoLists ? .inline : .automatic)
        .navigationDestination(for: AIPlace.self) { place in
            switch place {
            case .checkup: CheckupView(store: checkup)
            case .finding(let id): FindingView(id: id, store: checkup)
            }
        }
        .pullToRefresh { await loadBoth() }
        .refreshShortcut { await loadBoth() }
        .autoRefresh(every: .seconds(60)) {
            await store.load()
            await checkup.load()
            await books.load()
        }
        .autoRefresh(every: .seconds(20)) { await background.load() }
        // it may wait for one assistant and not for the other
        .onChange(of: store.switched) { Task { await background.load() } }
        .sensoryFeedback(.success, trigger: store.switched)
        .sensoryFeedback(.error, trigger: store.refused)
        .sensoryFeedback(.error, trigger: background.refused)
        .sensoryFeedback(.error, trigger: checkup.refused)
        .sensoryFeedback(.error, trigger: books.refused)
    }

    @ViewBuilder
    private var answering: some View {
        if store.status != nil {
            if let error = store.loadError ?? staleBackground { StaleNote(error) }
            if store.accounts.isEmpty {
                ContentUnavailableView("No AI set up", systemImage: "sparkles", description: Text("The server lists none."))
                    .listRowBackground(Color.clear)
            } else {
                AccountsSection(store: store)
            }
        } else if store.unsupported {
            Section {
                ContentUnavailableView("Not on this server yet", systemImage: "sparkles",
                                       description: Text("The server does not offer a choice of AI."))
                    .listRowBackground(Color.clear)
            }
        } else if let error = store.loadError {
            Section("AI") {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                RetryButton { await store.load() }
            }
        } else {
            Section {
                HStack { Spacer(); ProgressView(); Spacer() }
                    .listRowBackground(Color.clear)
            }
        }
    }

    @ViewBuilder
    private var writing: some View {
        CheckupSection(store: checkup, title: twoLists ? "What it does" : "")
        BookPoolSection(store: books)
        BackgroundSections(store: background, assistant: store.status?.active)
    }

    private var twoLists: Bool { size == .regular && !typeSize.isAccessibilitySize }

    private var showList: Bool {
        store.status != nil
            || checkup.checkup != nil
            || books.pool != nil
            || background.work != nil
            || (store.unsupported && ((!checkup.unsupported && checkup.loadError != nil) || (!background.unsupported && background.loadError != nil)))
    }

    /// Without anything loaded, the background section says it itself.
    private var staleBackground: String? { background.work == nil ? nil : background.loadError }

    private func loadBoth() async {
        await background.load()
        await store.load()
        await checkup.load()
        await books.load()
    }
}

/// The switch of the book pool. The server without one shows none.
private struct BookPoolSection: View {
    let store: BookPoolStore

    var body: some View {
        if let pool = store.pool {
            Section {
                Toggle(isOn: Binding(get: { store.isOn }, set: { store.turn(on: $0) })) {
                    HStack(spacing: 13) {
                        AreaIcon(symbol: "books.vertical", color: AreaColor.books)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Book pool")
                            // what it says is about before, until the server answers
                            Text(pool.line).font(.subheadline).foregroundStyle(.secondary)
                                .opacity(store.isChanging ? 0.4 : 1)
                            if let refusal = store.refusal {
                                Refusal(text: refusal, unsure: store.unsure, old: store.isChanging)
                            }
                        }
                    }
                }
            } footer: {
                Text("Novels from an open library, for You Might Like.")
            }
        }
    }
}

private extension AIAccount {
    var color: Color {
        switch provider {
        case "claude": .brown
        case "gemini": .blue
        default: AreaColor.ai
        }
    }

    var symbol: String {
        switch provider {
        case "claude": "asterisk"
        case "gemini": "sparkle"
        default: "sparkles"
        }
    }
}

/// The accounts, held and dragged into the order they are to be asked.
private struct AccountsSection: View {
    let store: AIStore

    var body: some View {
        Section {
            ForEach(store.accounts) { AccountRow(account: $0, store: store) }
                .onMove { store.move(from: $0, to: $1) }
        } header: {
            Text("Asked in this order")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                if let why = store.orderRefusal {
                    Text("The order was not changed. \(why)").foregroundStyle(.orange)
                }
                Text("Hold and drag to change the order.")
            }
        }
    }
}

private struct AccountRow: View {
    let account: AIAccount
    let store: AIStore

    private var on: Bool { store.isOn(account) }
    private var state: String {
        if account.inUse, on, let today = account.today, today > 0 { return "Answering now, \(today) today" }
        return [account.state(), account.answers].compactMap(\.self).joined(separator: ", ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle(isOn: Binding(get: { on }, set: { store.turn(account, on: $0) })) {
                HStack(spacing: 13) {
                    AreaIcon(symbol: account.symbol, color: account.color)
                    words
                }
            }
            .tint(account.color)
            .accessibilityAction(named: "Move up") { store.move(account, up: true) }
            .accessibilityAction(named: "Move down") { store.move(account, up: false) }
            // One that is off keeps its limits in view, in grey: they say whether it is worth switching on.
            if !account.quotas.isEmpty {
                ForEach(account.quotas) { QuotaMeter(quota: $0, tint: on ? account.color : .gray, account: account.label) }
            } else if account.signedIn {
                Text("Quota not reported.").font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 6)
        // the limits start at the edge, and so does the line under them
        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(account.label).font(.headline)
            Text(state)
                .font(.subheadline)
                .foregroundStyle(account.signedIn ? account.inUse && on ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary) : AnyShapeStyle(.orange))
                // what it says is about before, until the server answers
                .opacity(store.isChanging ? 0.4 : 1)
            if let refusal = store.refusals[account.id] {
                Text(refusal).font(.subheadline).foregroundStyle(.orange)
            }
        }
        // the largest text goes on another line instead of ending in dots
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct QuotaMeter: View {
    let quota: AIQuota
    let tint: Color
    var account: String? = nil

    private var percent: String { "\(Int(quota.usedPercent.rounded()))%" }
    private var resets: String? {
        guard let date = quota.resetsAt else { return nil }
        return date > Date() ? "resets \(DateText.ahead(date))" : "resets any moment"
    }
    private var color: Color { quota.fraction >= 1 ? .red : quota.fraction >= 0.85 ? .orange : tint }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            // one line with the whole width to itself; the largest text stacks instead of breaking
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(quota.label)
                    if let resets { Text(resets).font(.subheadline).foregroundStyle(.secondary) }
                    Spacer(minLength: 0)
                    Text(percent).foregroundStyle(.secondary).monospacedDigit()
                }
                .lineLimit(1)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 12) { Text(quota.label); Spacer(minLength: 0); Text(percent).foregroundStyle(.secondary).monospacedDigit() }
                    if let resets { Text(resets).font(.subheadline).foregroundStyle(.secondary) }
                }
            }
            ProgressView(value: min(max(quota.fraction, 0), 1)).tint(color)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([account, "\(quota.label) limit"].compactMap { $0 }.joined(separator: ", "))
        .accessibilityValue(["\(percent) used", resets].compactMap { $0 }.joined(separator: ", "))
    }
}
