import SwiftUI

/// The sections for the server's background work, under the assistants: how fast it
/// goes, what it writes, and its part of the limits.
struct BackgroundSections: View {
    let store: BackgroundStore
    /// Who answers now.
    let assistant: AIChoice?

    /// Wild is chosen, but not yet for how long.
    @State private var asking = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if let work = store.work {
            speed(work)
            kinds(work)
            share
        } else if !store.unsupported, let error = store.loadError {
            Section("Background work") {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                RetryButton { await store.load() }
            }
        }
    }

    // MARK: How fast

    private func speed(_ work: BackgroundWork) -> some View {
        Section {
            dial(work)
                .confirmationDialog("Go wild for how long?", isPresented: $asking, titleVisibility: .visible) {
                    ForEach(work.wildFor ?? []) { length in
                        Button(length.name) { store.setMode(BackgroundStore.wild, lasting: length.id) }
                    }
                    Button("Cancel", role: .cancel) {}
                }
            now(work)
            if work.mode == BackgroundStore.wild, store.mode == BackgroundStore.wild {
                LabeledContent("Ends") {
                    Button(ends(work)) { asking = true }.multilineTextAlignment(.trailing)
                }
            }
            if let refusal = store.refusals[BackgroundStore.modeKey] {
                Refusal(text: refusal, unsure: store.unsure.contains(BackgroundStore.modeKey), old: store.changingMode)
            }
        } header: {
            Text("Background work")
        } footer: {
            Text(work.modes.first { $0.id == shownMode }?.detail ?? "")
        }
    }

    /// The dial stands on Wild while it asks, and goes back when nothing is chosen.
    private var shownMode: String { asking ? BackgroundStore.wild : store.mode }

    @ViewBuilder
    private func dial(_ work: BackgroundWork) -> some View {
        let picker = Picker("Speed", selection: Binding(get: { shownMode }, set: { choose($0, work) })) {
            ForEach(work.modes) { Text($0.name).tag($0.id) }
        }
        // four words side by side don't fit in the largest sizes
        if typeSize.isAccessibilitySize {
            picker.pickerStyle(.menu)
        } else {
            picker.pickerStyle(.segmented).labelsHidden()
        }
    }

    private func choose(_ mode: String, _ work: BackgroundWork) {
        guard mode != store.mode else { return }
        if mode == BackgroundStore.wild, work.wildFor?.isEmpty == false {
            asking = true
        } else {
            store.setMode(mode)
        }
    }

    private func now(_ work: BackgroundWork) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 1) {
                // what it does, and under it what it did: on one line they don't fit a phone
                let parts = work.line.components(separatedBy: " · ")
                Text(parts[0])
                if parts.count > 1 {
                    Text(parts.dropFirst().joined(separator: " · ").capitalizedFirst).font(.subheadline).foregroundStyle(.secondary)
                }
                if let resumes = work.resumesAt, resumes > Date() {
                    Text("Resumes \(DateText.inline(resumes))").font(.subheadline).foregroundStyle(.secondary)
                }
            }
        } icon: {
            Image(systemName: symbol(work.state)).foregroundStyle(.secondary)
        }
        // what it says is about the mode before, until the server answers
        .opacity(store.changingMode ? 0.4 : 1)
        .accessibilityElement(children: .combine)
    }

    private func symbol(_ state: String?) -> String {
        switch state {
        case "writing": "pencil.line"
        case "waiting": "clock"
        case "off", "stopping": "pause.circle"
        case "done": "checkmark.circle"
        default: "info.circle"
        }
    }

    private func ends(_ work: BackgroundWork) -> String {
        guard let until = work.until else { return "When you stop it" }
        let time = DateText.moment(until)
        guard let after = work.name(of: work.modeBefore) else { return time }
        return "\(time), then \(after)"
    }

    // MARK: What it writes

    private func kinds(_ work: BackgroundWork) -> some View {
        let open = work.work.filter { !$0.isFinished }
        let finished = work.work.filter(\.isFinished)
        let leaders = open.filter { $0.canLead == true }
        return Section {
            // whatever is on: a switch that took a row away made the list jump to its top
            if leaders.count > 1 { order(leaders.filter { store.isOn($0) }) }
            if let refusal = store.refusals[BackgroundStore.firstKey] {
                Refusal(text: refusal, unsure: store.unsure.contains(BackgroundStore.firstKey), old: store.changingFirst)
            }
            ForEach(open) { KindRow(kind: $0, store: store) }
            if !finished.isEmpty { fold(finished) }
        } header: {
            Text("What it writes")
        } footer: {
            Text("What is already written stays.")
        }
    }

    private func order(_ leaders: [BackgroundWork.Kind]) -> some View {
        let first = leaders.contains(where: { $0.id == store.first }) ? store.first : ""
        return Picker("Do first", selection: Binding(get: { first }, set: { store.putFirst($0) })) {
            Text("Usual order").tag("")
            ForEach(leaders) { Text($0.name).tag($0.id) }
        }
        .pickerStyle(.menu)
    }

    private func fold(_ finished: [BackgroundWork.Kind]) -> some View {
        DisclosureGroup {
            ForEach(finished) { KindRow(kind: $0, store: store) }
        } label: {
            LabeledContent("Finished", value: finished.count.formatted())
        }
    }

    // MARK: Its part of the limits

    @ViewBuilder
    private var share: some View {
        if let assistant, !assistant.shares.isEmpty {
            Section {
                ForEach(assistant.shares) { ShareRow(limit: $0) }
            } header: {
                Text("Used by background work")
            } footer: {
                Text("Of what \(assistant.label) did for your apps at home.")
            }
        }
    }
}

struct Refusal: View {
    let text: String
    var unsure = false
    /// It is being tried again: out of sight, but its place stays.
    let old: Bool

    var body: some View {
        Text(unsure ? "May not have changed: \(text)" : "Not changed. \(text)")
            .font(.subheadline)
            .foregroundStyle(.red)
            .opacity(old ? 0 : 1)
    }
}

private struct KindRow: View {
    let kind: BackgroundWork.Kind
    let store: BackgroundStore

    var body: some View {
        WithOrder(id: kind.id,
                  isFirst: store.first == kind.id,
                  canGoFirst: kind.canLead == true && !kind.isFinished && store.isOn(kind),
                  source: ObjectIdentifier(store),
                  kind: kind,
                  store: store)
            .equatable()
    }

    /// The counts go on every few seconds. Only what the menu shows may rebuild it: a tap in that moment is lost.
    private struct WithOrder: View, Equatable {
        let id: String
        let isFirst: Bool
        let canGoFirst: Bool
        /// Which store: another server has another one.
        let source: ObjectIdentifier
        let kind: BackgroundWork.Kind
        let store: BackgroundStore

        nonisolated static func == (a: WithOrder, b: WithOrder) -> Bool {
            a.id == b.id && a.isFirst == b.isFirst && a.canGoFirst == b.canGoFirst && a.source == b.source
        }

        var body: some View {
            KindSwitch(known: kind, store: store)
                .swipeActions(edge: .leading) { if canGoFirst { orderButton } }
                .contextMenu { if canGoFirst { orderButton } }
        }

        private var orderButton: some View {
            Button(isFirst ? "Usual order" : "Do this first", systemImage: isFirst ? "arrow.uturn.backward" : "arrow.up.to.line") {
                store.putFirst(isFirst ? "" : id)
            }
            .tint(.accentColor)
        }
    }
}

private struct KindSwitch: View {
    /// As it was when the row was made; the store has it as it is.
    let known: BackgroundWork.Kind
    let store: BackgroundStore

    private var kind: BackgroundWork.Kind { store.work?.work.first { $0.id == known.id } ?? known }

    var body: some View {
        let kind = kind
        return Toggle(isOn: Binding(get: { store.isOn(kind) }, set: { store.turn(kind, on: $0) })) {
            VStack(alignment: .leading, spacing: 3) {
                Text(kind.name)
                if let detail = kind.detail, !detail.isEmpty {
                    Text(detail).font(.subheadline).foregroundStyle(.secondary)
                }
                if let progress = kind.progress, !kind.isFinished || kind.detail?.isEmpty != false || (kind.failed ?? 0) > 0 {
                    Text(progress).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                }
                // grey when off, not gone: the row keeps its height under the finger
                if let fraction = kind.fraction, !kind.isFinished {
                    ProgressView(value: fraction).tint(store.isOn(kind) ? AreaColor.ai : .gray).accessibilityHidden(true)
                }
                if let refusal = store.refusal(of: kind) {
                    Refusal(text: refusal, unsure: store.isUnsure(kind), old: store.isChanging(kind))
                }
            }
        }
        .disabled(kind.locked == true)
    }
}

private struct ShareRow: View {
    let limit: AIQuota

    var body: some View {
        if let share = limit.background {
            VStack(alignment: .leading, spacing: 1) {
                EdgePair(leading: limit.label, trailing: share.answers + share.others == 0 ? "–" : "\(share.percent)%")
                Text(counts(share)).font(.subheadline).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
        }
    }

    private func counts(_ share: AIShare) -> String {
        if share.answers + share.others == 0 { return "No answers yet" }
        return "\(share.answers.formatted()) \(share.answers == 1 ? "answer" : "answers"), \(share.others.formatted()) for everything else"
    }
}
