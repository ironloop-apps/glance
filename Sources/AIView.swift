import SwiftUI
import UIKit

/// Who answers for every app at home, what is left of each quota, and one tap to
/// change it; then what the server writes on its own with what is left. The order
/// never changes, so a card does not move under the finger.
struct AIView: View {
    let store: AIStore
    let background: BackgroundStore
    let checkup: CheckupStore
    let books: BookPoolStore

    var body: some View {
        Group {
            if !AppSettings.shared.isConfigured {
                ContentUnavailableView("Not connected", systemImage: "sparkles",
                                       description: Text("Add the server in Settings on Home first."))
            } else if showList {
                List {
                    if let status = store.status {
                        if let error = store.loadError ?? staleBackground { StaleNote(error) }
                        if status.choices.isEmpty {
                            ContentUnavailableView("No AI set up", systemImage: "sparkles", description: Text("The server lists none."))
                                .listRowBackground(Color.clear)
                        }
                        ForEach(status.choices) { choice in
                            Section { AIChoiceCard(choice: choice, active: status.active, store: store) }
                                .listSectionSpacing(12)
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
                    CheckupSection(store: checkup)
                    BookPoolSection(store: books)
                    BackgroundSections(store: background, assistant: store.status?.active)
                }
                .readableList()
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
        .navigationSubtitle("Answers for every app at home")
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
                Text("Novels from an open library, for You Might Like. They are compared with your books at home.")
            }
        }
    }
}

private extension AIChoice {
    var color: Color {
        switch id {
        case "claude": .brown
        case "gemini": .blue
        default: AreaColor.ai
        }
    }

    var symbol: String {
        switch id {
        case "claude": "asterisk"
        case "gemini": "sparkle"
        default: "sparkles"
        }
    }
}

private struct AIChoiceCard: View {
    let choice: AIChoice
    let active: AIChoice?
    let store: AIStore

    @Environment(\.dynamicTypeSize) private var typeSize

    private var inUse: Bool { active?.id == choice.id }
    private var testing: Bool { store.switching == choice.id && !inUse }
    private var keepsAnswering: String { active?.label ?? "The current one" }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // not ViewThatFits: a long model name would move one card's button and not the next one's
            if typeSize.isAccessibilitySize {
                name
                control
            } else {
                HStack(alignment: .top, spacing: 12) {
                    name
                    Spacer(minLength: 0)
                    control
                }
            }
            messages
            if choice.severalAccounts.isEmpty {
                ForEach(choice.quotas) { QuotaMeter(quota: $0, tint: choice.color) }
            } else {
                ForEach(choice.severalAccounts) { account in
                    Divider()
                    AccountRows(account: account, choice: choice, store: store)
                }
            }
        }
        .listRowInsets(EdgeInsets(top: 18, leading: 18, bottom: 18, trailing: 18))
        .animation(.default, value: testing)
        .animation(.default, value: inUse)
    }

    private var name: some View {
        HStack(alignment: .top, spacing: 12) {
            AreaIcon(symbol: choice.symbol, color: choice.color)
            VStack(alignment: .leading, spacing: 1) {
                Text(choice.label).font(.title3.bold())
                Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }

    private var subtitle: String {
        let count = choice.today ?? 0
        let answers = count == 0 ? "No answers today" : count == 1 ? "1 answer today" : "\(count) answers today"
        guard let model = choice.model, !model.isEmpty else { return answers }
        return "\(answers), \(model)"
    }

    @ViewBuilder
    private var control: some View {
        if inUse {
            Label { Text("In use") } icon: { Image(systemName: "checkmark").foregroundStyle(.green) }
                .font(.subheadline.weight(.semibold))
        } else if !choice.available, !testing {
            Text("Not available").font(.subheadline).foregroundStyle(.secondary)
        } else if !choice.choosesAccounts {
            UseControl(label: choice.label, name: choice.id, store: store) { store.use(choice) }
        }
    }

    private var noQuota: String {
        if let detail = choice.detail, !detail.isEmpty { return detail }
        return "Quota not reported."
    }

    @ViewBuilder
    private var messages: some View {
        if !inUse { UseNews(label: choice.label, name: choice.id, keepsAnswering: keepsAnswering, store: store) }
        if !choice.available {
            if let detail = choice.detail, !detail.isEmpty {
                Text(detail).font(.subheadline).foregroundStyle(inUse ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
            }
        } else if choice.quotas.isEmpty, choice.severalAccounts.isEmpty {
            Text(noQuota)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }
}

/// The button that lets a provider or one of its accounts answer, or how long its test runs.
private struct UseControl: View {
    let label: String
    /// What the store calls it: the provider, or the account's slot.
    let name: String
    let store: AIStore
    let use: () -> Void

    @ScaledMetric(relativeTo: .subheadline) private var timerWidth: CGFloat = 56

    var body: some View {
        if store.switching == name {
            HStack(spacing: 10) {
                Text(store.switchingSince, style: .timer)
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: timerWidth, alignment: .trailing)
                ProgressView()
            }
        } else {
            let retried = store.refusals[name] != nil || store.unconfirmed.contains(name)
            Button(retried ? "Try again" : "Use", action: use)
                .fontWeight(.semibold)
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .fixedSize()
                .disabled(store.switching != nil)
                .accessibilityLabel(retried ? "Try again with \(label)" : "Use \(label)")
                // Voice Control: what is written on it works too
                .accessibilityInputLabels(retried
                    ? ["Try again", "Try again with \(label)"] : ["Use \(label)", "Use"])
        }
    }
}

/// What became of the last try to let it answer.
private struct UseNews: View {
    let label: String
    let name: String
    let keepsAnswering: String
    let store: AIStore

    var body: some View {
        if store.switching == name {
            Text("Testing \(label) first. This can take a minute; \(keepsAnswering) keeps answering until then.")
                .font(.subheadline)
        } else if let refusal = store.refusals[name] {
            Text("Not switched. \(refusal) \(keepsAnswering) is still answering.")
                .font(.subheadline)
                .foregroundStyle(.red)
        } else if store.unconfirmed.contains(name) {
            Text("Couldn't confirm the switch. Refresh to check which AI is in use.")
                .font(.subheadline)
                .foregroundStyle(.orange)
        }
    }
}

/// One sign-in of a provider that has several: its switch, what it is doing, and its limits.
private struct AccountRows: View {
    let account: AIAccount
    let choice: AIChoice
    let store: AIStore

    @Environment(\.dynamicTypeSize) private var typeSize

    private var slot: String { AIStore.slot(account, of: choice) }
    private var inUse: Bool { store.isInUse(choice.id, account.key) }
    /// The account that answers now, or the provider where it has just one.
    private var keepsAnswering: String {
        guard let active = store.status?.active else { return "The current one" }
        return active.severalAccounts.first(where: \.inUse)?.label ?? active.label
    }

    private var stateColor: AnyShapeStyle { account.signedIn ? AnyShapeStyle(.secondary) : AnyShapeStyle(.orange) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if account.key != nil {
                if account.canUse == true {
                    let large = typeSize.isAccessibilitySize
                    let layout = large ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12)) : AnyLayout(HStackLayout(spacing: 12))
                    layout {
                        words
                        if !large { Spacer(minLength: 0) }
                        HStack(spacing: 12) {
                            if inUse {
                                Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.green)
                                    .accessibilityHidden(true) // the words say it
                            } else {
                                UseControl(label: account.label, name: slot, store: store) { store.use(choice, account: account) }
                            }
                            onOff { Text(account.label) }.labelsHidden()
                        }
                    }
                    if !inUse { UseNews(label: account.label, name: slot, keepsAnswering: keepsAnswering, store: store) }
                } else {
                    onOff { words }
                }
            } else {
                words.accessibilityElement(children: .combine)
            }
            // One that is off keeps its limits in view, in grey: they say whether it is worth switching on.
            Group {
                ForEach(account.quotas) { QuotaMeter(quota: $0, tint: store.isOn(account, of: choice) ? choice.color : .gray, account: account.label) }
                if account.signedIn, account.quotas.isEmpty {
                    Text("Quota not reported.").font(.subheadline).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func onOff(@ViewBuilder _ label: () -> some View) -> some View {
        Toggle(isOn: Binding(get: { store.isOn(account, of: choice) }, set: { store.turn(account, of: choice, on: $0) }), label: label)
            .tint(choice.color)
            .disabled(!store.turning.isEmpty)
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(account.label).font(.headline)
            Text(account.state()).font(.subheadline).foregroundStyle(stateColor)
                // what it says is about before, until the server answers
                .opacity(store.turning[AIStore.slot(account, of: choice)] == nil ? 1 : 0.4)
            if let refusal = store.accountRefusals[AIStore.slot(account, of: choice)] {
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

    private var used: String { "\(Int(quota.usedPercent.rounded()))% used" }
    private var resets: String? {
        guard let date = quota.resetsAt else { return nil }
        return date > Date() ? "Resets \(DateText.inline(date))" : "Resets any moment"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Meter(label: quota.label, fraction: quota.fraction, value: used, tint: tint, warnAt: 0.85, criticalAt: 1)
            if let resets {
                Text(resets).font(.subheadline).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([account, "\(quota.label) limit"].compactMap { $0 }.joined(separator: ", "))
        .accessibilityValue([used, resets].compactMap { $0 }.joined(separator: ", "))
    }
}
