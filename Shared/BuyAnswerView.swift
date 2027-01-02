import SwiftUI

extension BuyAnswer.Verdict {
    var word: String {
        switch self {
        case .buy: "Buy it"
        case .wait: "Wait"
        case .skip: "Skip it"
        case .unsure: "Hard to say"
        }
    }

    var symbol: String {
        switch self {
        case .buy: "checkmark.circle.fill"
        case .wait: "clock.fill"
        case .skip: "xmark.circle.fill"
        case .unsure: "questionmark.circle.fill"
        }
    }

    var color: Color {
        switch self {
        case .buy: .green
        case .wait: .orange
        case .skip: .red
        case .unsure: .gray
        }
    }
}

private extension BuyAnswer.Level {
    var words: (String, Color)? {
        switch self {
        case .low: ("Low right now", .green)
        case .normal: ("The usual price", .secondary)
        case .high: ("High right now", .orange)
        case .unknown: nil
        }
    }
}

/// The half page. The same in the app and over the shop it was shared from.
struct BuyAnswerView: View {
    let store: BuyStore
    let id: String

    var body: some View {
        List {
            if let check = store.check(id) {
                if let refusal = store.refusal {
                    Section { Label(refusal, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                }
                state(check)
                if let answer = check.answer {
                    BuyAnswerSections(answer: answer, at: check.state == .done ? check.at : nil)
                        .opacity(check.state == .working ? 0.5 : 1)
                }
            }
        }
        .task(id: store.check(id)?.state == .working) { await store.follow() }
        .onChange(of: store.check(id)?.state) { old, new in
            guard old == .working, new == .done, let answer = store.check(id)?.answer else { return }
            AccessibilityNotification.Announcement("\(answer.advice.word). \(answer.headline)").post()
        }
    }

    @ViewBuilder
    private func state(_ check: BuyCheck) -> some View {
        switch check.state {
        case .working:
            Section {
                HStack(spacing: 14) {
                    ProgressView()
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Looking it up…").font(.headline)
                        if check.answer == nil { Text(check.title).font(.subheadline).foregroundStyle(.secondary).lineLimit(3) }
                    }
                }
                .padding(.vertical, 4)
                .accessibilityElement(children: .combine)
            } footer: {
                Text(store.loadError.map { "No news from the server: \($0)" } ?? "About a minute. You can close this, the answer waits in Glance.")
            }
        case .failed:
            Section {
                Label(check.error ?? "No answer this time.", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                Button("Try Again") { Task { await store.again(check.id) } }.disabled(store.starting)
            } header: {
                if check.answer == nil { Text(check.title) }
            }
        case .done:
            EmptyView()
        }
    }
}

private struct BuyAnswerSections: View {
    @Environment(\.dynamicTypeSize) private var type
    let answer: BuyAnswer
    let at: Date?

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Label(answer.advice.word, systemImage: answer.advice.symbol)
                    .font(.title2.bold())
                    .foregroundStyle(answer.advice.color)
                    .accessibilityAddTraits(.isHeader)
                Text(answer.headline)
                Text(answer.product).font(.subheadline).foregroundStyle(.secondary)
            }
            .padding(.vertical, 6)
        }
        Section("Price") {
            if let (words, color) = answer.level.words {
                Text(words).font(.headline).foregroundStyle(color)
            }
            price("Now", answer.price.now)
            price("Usually", answer.price.usual)
            price("Lowest", answer.price.lowest)
            if let note = answer.price.note, !note.isEmpty { Text(note).font(.subheadline).foregroundStyle(.secondary) }
        }
        list("What goes wrong later", answer.complaints, "exclamationmark.bubble", .orange)
        list("What owners like", answer.good, "hand.thumbsup", .green)
        if let fit = answer.fit, !fit.isEmpty {
            Section("With what you have") { Text(fit) }
        }
        if let others = answer.others, !others.isEmpty {
            Section("Instead") {
                ForEach(Array(others.enumerated()), id: \.offset) { _, other in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(other.name).font(.headline)
                        if let price = other.price, !price.isEmpty { Text(price).font(.subheadline) }
                        if let why = other.why, !why.isEmpty { Text(why).font(.subheadline).foregroundStyle(.secondary) }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
        if let unknown = answer.unknown, !unknown.isEmpty {
            Section("Not found out") { Text(unknown).foregroundStyle(.secondary) }
        }
        if let sources = answer.sources, !sources.isEmpty {
            Section {
                ForEach(Array(sources.enumerated()), id: \.offset) { _, source in
                    if let page = source.page {
                        Link(destination: page) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(source.title).foregroundStyle(.tint)
                                Text(source.site).font(.footnote).foregroundStyle(.secondary)
                            }
                            .multilineTextAlignment(.leading)
                        }
                    }
                }
            } header: {
                Text("Where it is from")
            } footer: {
                if let at { Text("Looked up \(DateText.inline(at)). Prices change, so look at the shop's page before you pay.") }
            }
        }
    }

    @ViewBuilder
    private func price(_ name: String, _ amount: String?) -> some View {
        if let amount, !amount.isEmpty {
            // Large text puts the amount under its name, where it reads from the left.
            LabeledContent(name) { Text(amount).foregroundStyle(.primary).multilineTextAlignment(type.isAccessibilitySize ? .leading : .trailing) }
        }
    }

    @ViewBuilder
    private func list(_ title: String, _ lines: [String]?, _ symbol: String, _ color: Color) -> some View {
        if let lines, !lines.isEmpty {
            Section(title) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    Label { Text(line) } icon: { Image(systemName: symbol).foregroundStyle(color) }
                }
            }
        }
    }
}
