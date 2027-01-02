import SwiftUI

/// Screens that open from AI.
enum AIPlace: Hashable {
    case checkup
    case finding(String)
}

/// The way into the check-up, on the AI tab. The server without one shows none.
struct CheckupSection: View {
    let store: CheckupStore
    /// Where it begins a list of its own, beside one with a title.
    var title = ""

    var body: some View {
        if let checkup = store.checkup {
            Section {
                NavigationLink(value: AIPlace.checkup) {
                    HStack(spacing: 13) {
                        AreaIcon(symbol: "stethoscope", color: AreaColor.checkup)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("App check-up")
                            Text(detail(checkup)).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }
            } header: { if !title.isEmpty { Text(title) } }
        } else if !store.unsupported, let error = store.loadError {
            Section("App check-up") {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                RetryButton { await store.load() }
            }
        }
    }

    private func detail(_ checkup: Checkup) -> String {
        let open = checkup.findings.filter { store.state(of: $0) == CheckupStore.new }.count
        let mode = checkup.modes.first { $0.id == store.mode }?.name ?? ""
        return [mode, open == 0 ? "" : open == 1 ? "1 to decide" : "\(open) to decide"].filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

/// What the server finds in our own apps: how much it may do, what it did, and
/// what it found. Nothing here builds or releases anything.
struct CheckupView: View {
    let store: CheckupStore

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.horizontalSizeClass) private var width

    var body: some View {
        Group {
            if let checkup = store.checkup {
                List {
                    if let error = store.loadError { StaleNote(error) }
                    speed(checkup)
                    found(checkup)
                    if let night = checkup.night { NightSection(night: night, progress: checkup.progress) }
                    message
                }
                .readableList()
            } else if store.unsupported {
                ContentUnavailableView("Not on this server yet", systemImage: "stethoscope",
                                       description: Text("The server does not look through apps."))
            } else if let error = store.loadError {
                ContentUnavailableView {
                    Label("Can't load the check-up", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error)
                } actions: {
                    RetryButton { await store.load() }
                }
            } else if !store.isConfigured {
                ContentUnavailableView("Not connected", systemImage: "stethoscope",
                                       description: Text("Add the server in Settings first."))
            } else {
                ProgressView().controlSize(.large)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemGroupedBackground))
        .navigationTitle("App check-up")
        // as the page before it: a large title after a small one is drawn over the list on iPad, and takes its taps
        .navigationBarTitleDisplayMode(width == .regular && !typeSize.isAccessibilitySize ? .inline : .automatic)
        .pullToRefresh { await store.load() }
        .refreshShortcut { await store.load() }
        .autoRefresh(every: .seconds(30)) {
            await store.load()
            store.markSeen()
        }
        .sensoryFeedback(.error, trigger: store.refused)
    }

    // MARK: How much

    private func speed(_ checkup: Checkup) -> some View {
        Section {
            dial(checkup)
            Group {
                // in the largest sizes the words would run around the symbol
                if typeSize.isAccessibilitySize {
                    now(checkup)
                } else {
                    Label { now(checkup) } icon: { Image(systemName: symbol(checkup.state)).foregroundStyle(Color.secondary) }
                }
            }
            // what it says is about the mode before, until the server answers
            .opacity(store.isChanging(CheckupStore.modeKey) ? 0.4 : 1)
            .accessibilityElement(children: .combine)
            if let refusal = store.refusals[CheckupStore.modeKey] {
                Refusal(text: refusal, unsure: store.unsure.contains(CheckupStore.modeKey), old: store.isChanging(CheckupStore.modeKey))
            }
        } footer: {
            Text(checkup.modes.first { $0.id == store.mode }?.detail ?? "")
        }
    }

    private func now(_ checkup: Checkup) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(checkup.line)
            if let next = checkup.nextAt, next > Date() {
                Text("Starts \(DateText.inline(next))").font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func dial(_ checkup: Checkup) -> some View {
        let picker = Picker("How much", selection: Binding(get: { store.mode }, set: { store.setMode($0) })) {
            ForEach(checkup.modes) { Text($0.name).tag($0.id) }
        }
        // four words side by side don't fit in the largest sizes
        if typeSize.isAccessibilitySize {
            picker.pickerStyle(.menu)
        } else {
            picker.pickerStyle(.segmented).labelsHidden()
        }
    }

    private func symbol(_ state: String?) -> String {
        switch state {
        case "off": "pause.circle"
        case "asleep": "moon.zzz"
        case "waiting": "clock"
        case "working": "magnifyingglass"
        default: "info.circle"
        }
    }

    // MARK: What it found

    @ViewBuilder
    private func found(_ checkup: Checkup) -> some View {
        let new = checkup.findings.filter { store.state(of: $0) == CheckupStore.new }
        let wanted = checkup.findings.filter { store.state(of: $0) == CheckupStore.wanted }
        let notWanted = checkup.findings.filter { store.state(of: $0) == CheckupStore.notWanted }
        let over = checkup.findings.filter { [CheckupStore.done, CheckupStore.gone].contains(store.state(of: $0)) }
        let other = checkup.findings.filter { !CheckupStore.knownStates.contains(store.state(of: $0)) }
        Section("To decide") {
            if new.isEmpty { Text("Nothing to decide").foregroundStyle(.secondary) }
            ForEach(new) { FindingRow(finding: $0, store: store) }
        }
        if !wanted.isEmpty {
            Section {
                ForEach(wanted) { FindingRow(finding: $0, store: store) }
            } header: {
                Text("For the next version")
            } footer: {
                Text("Marked for the next version. Nothing is built or released by itself.")
            }
        }
        if !notWanted.isEmpty || !over.isEmpty || !other.isEmpty {
            Section {
                if !over.isEmpty { fold("No longer open", over) }
                if !notWanted.isEmpty { fold("Not wanted", notWanted) }
                if !other.isEmpty { fold("Other", other) }
            }
        }
    }

    private func fold(_ name: String, _ findings: [AppFinding]) -> some View {
        DisclosureGroup {
            ForEach(findings) { FindingRow(finding: $0, store: store) }
        } label: {
            LabeledContent(name, value: findings.count.formatted())
        }
    }

    // MARK: The morning

    private var message: some View {
        Section {
            Toggle("Morning message", isOn: Binding(get: { store.notify }, set: { store.setNotify($0) }))
            if let refusal = store.refusals[CheckupStore.notifyKey] {
                Refusal(text: refusal, unsure: store.unsure.contains(CheckupStore.notifyKey), old: store.isChanging(CheckupStore.notifyKey))
            }
        } footer: {
            Text("One quiet message on a weekday morning, only when something serious is new.")
        }
    }
}

private struct NightSection: View {
    let night: Checkup.Night
    let progress: String?

    var body: some View {
        Section(title) {
            ForEach(Array(night.lines.enumerated()), id: \.offset) { Text($0.element) }
            ForEach(Array(night.troubles.enumerated()), id: \.offset) {
                Label($0.element, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            if !night.parts.isEmpty {
                DisclosureGroup("Parts looked at") {
                    ForEach(Array(night.parts.enumerated()), id: \.offset) { EdgePair(leading: $0.element.area, trailing: $0.element.app) }
                }
            }
            if let progress { LabeledContent("Checked since its last change", value: progress) }
        }
    }

    private var title: String {
        return DateText.dayOffset(night.startedAt, now: Date(), calendar: .current) == 0 ? "Today" : "Last look, \(DateText.day(night.startedAt))"
    }
}

private struct FindingRow: View {
    let finding: AppFinding
    let store: CheckupStore

    var body: some View {
        let changing = store.isChanging(finding.id)
        NavigationLink(value: AIPlace.finding(finding.id)) {
            VStack(alignment: .leading, spacing: 2) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(finding.title)
                    Text(finding.place).font(.subheadline).foregroundStyle(.secondary)
                    if let note = finding.rowNote {
                        Text(note.text).font(.subheadline).foregroundStyle(note.isSerious ? Color.red : Color.secondary)
                    }
                }
                .opacity(changing ? 0.6 : 1)
                if let saving = store.savingLabel(for: finding.id) {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Saving “\(saving)”…")
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                }
                if let refusal = store.refusals[finding.id] {
                    Refusal(text: refusal, unsure: store.unsure.contains(finding.id), old: changing)
                }
            }
        }
    }
}

/// One finding: what happens, how to see it, the change, and what is to become of it.
struct FindingView: View {
    let id: String
    let store: CheckupStore

    private var finding: AppFinding? { store.checkup?.findings.first { $0.id == id } }

    var body: some View {
        List {
            if let finding {
                if let detail = store.details[id] {
                    Section {
                        titleBlock(finding)
                        Text(detail.what)
                    } footer: {
                        if let sure = detail.sure { Text(sure) }
                    }
                    if !detail.see.isEmpty {
                        Section("How to see it") {
                            ForEach(Array(detail.see.enumerated()), id: \.offset) { step in
                                // .secondary alone would be a pale shade of the label's blue
                                Label { Text(step.element) } icon: { Text("\(step.offset + 1)").foregroundStyle(Color.secondary) }
                                    .accessibilityElement(children: .ignore)
                                    .accessibilityLabel("Step \(step.offset + 1): \(step.element)")
                            }
                        }
                    }
                    change(detail)
                } else if let error = store.detailErrors[id] {
                    Section {
                        titleBlock(finding)
                    }
                    LoadFailure(error) { await store.loadDetail(id) }
                } else {
                    Section {
                        titleBlock(finding)
                        HStack { Spacer(); ProgressView(); Spacer() }
                    }
                }
                decision(finding)
            } else if store.checkup != nil {
                Text("This finding is no longer there.").foregroundStyle(.secondary)
            } else if let error = store.detailErrors[id] ?? store.loadError {
                LoadFailure(error) {
                    await store.load()
                    await store.loadDetail(id)
                }
            } else {
                Section {
                    HStack { Spacer(); ProgressView(); Spacer() }
                        .listRowBackground(Color.clear)
                }
            }
        }
        .readableList()
        .navigationTitle(finding?.place ?? "Finding")
        .navigationBarTitleDisplayMode(.inline)
        .pullToRefresh {
            await store.load()
            await store.loadDetail(id)
        }
        .refreshShortcut {
            await store.load()
            await store.loadDetail(id)
        }
        .autoRefresh(every: .seconds(30)) { await store.load() }
        .task(id: id) { await store.loadDetail(id) }
        .sensoryFeedback(.error, trigger: store.refused)
    }

    private func titleBlock(_ finding: AppFinding) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(finding.title).font(.title3.bold()).accessibilityAddTraits(.isHeader)
            Text(finding.serious ? "Serious: \(finding.kind.lowercased())" : finding.kind)
                .font(.subheadline)
                .foregroundStyle(finding.serious ? Color.red : Color.secondary)
        }
    }

    private func change(_ detail: AppFindingDetail) -> some View {
        Section("The change") {
            if let fix = detail.fix, !fix.isEmpty { Text(fix) }
            if let tests = detail.tests, !tests.isEmpty {
                Label {
                    Text(tests).font(.subheadline)
                } icon: {
                    // not good is also what was never tested, so no warning: the words say which
                    Image(systemName: detail.good == true ? "checkmark.circle" : "info.circle")
                        .foregroundStyle(detail.good == true ? Color.green : Color.secondary)
                }
            }
            if let patch = detail.patch, !patch.isEmpty {
                DisclosureGroup("Show the code") { PatchText(lines: PatchLine.read(patch)) }
            }
        }
    }

    @ViewBuilder
    private func decision(_ finding: AppFinding) -> some View {
        let state = store.state(of: finding)
        let changing = store.isChanging(finding.id)
        let pending = store.pendingWant(for: finding.id)
        if CheckupStore.canDecide(finding) {
            Section {
                choice("Want it", "checkmark", chosen: state == CheckupStore.wanted,
                       saving: changing && pending == "yes", disabled: changing || state == CheckupStore.wanted) {
                    store.want(finding, true)
                }
                choice("Not wanted", "xmark", chosen: state == CheckupStore.notWanted,
                       saving: changing && pending == "no", disabled: changing || state == CheckupStore.notWanted) {
                    store.want(finding, false)
                }
                if state == CheckupStore.wanted || state == CheckupStore.notWanted {
                    choice("Decide later", "arrow.uturn.backward", chosen: false,
                           saving: changing && pending == "undecided", disabled: changing) {
                        store.want(finding, nil)
                    }
                }
                if let refusal = store.refusals[finding.id] {
                    Refusal(text: refusal, unsure: store.unsure.contains(finding.id), old: changing)
                }
            } footer: {
                Text(finding.decisionFooter)
            }
        } else {
            Section {
                Text(finding.closedNote).foregroundStyle(.secondary)
            }
        }
    }

    private func choice(_ name: String, _ symbol: String, chosen: Bool, saving: Bool, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Label(name, systemImage: symbol)
                Spacer()
                if saving {
                    HStack(spacing: 6) {
                        Text("Saving…").font(.subheadline).foregroundStyle(.secondary)
                        ProgressView()
                    }
                } else if chosen {
                    Image(systemName: "checkmark.circle.fill").accessibilityHidden(true)
                }
            }
        }
        .disabled(disabled)
        .accessibilityLabel(name)
        .accessibilityValue(saving ? "Saving" : "")
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

private struct PatchText: View {
    let lines: [PatchLine]
    @State private var width: CGFloat = 0
    /// How wide one character of this font is, a little generously.
    @ScaledMetric(relativeTo: .caption) private var character = 7.4

    /// A lazy stack is as wide as its first line, and longer ones would break.
    private var longest: CGFloat { CGFloat(lines.map(\.text.count).max() ?? 0) * character + 12 }

    var body: some View {
        ScrollView(.horizontal) {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(lines) { line in
                    Text(line.text.isEmpty ? " " : line.text)
                        .font(line.kind == .file ? .caption.bold() : .caption.monospaced())
                        .fixedSize()
                        .padding(.horizontal, 6)
                        .padding(.top, line.kind == .file || line.kind == .gap ? 8 : 0)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(back(line.kind))
                        .accessibilityLabel(spoken(line))
                }
            }
            .frame(width: max(width, longest), alignment: .leading)
            .textSelection(.enabled)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    private func back(_ kind: PatchLine.Kind) -> Color {
        switch kind {
        case .added: .green.opacity(0.18)
        case .removed: .red.opacity(0.15)
        case .file, .same, .gap: .clear
        }
    }

    private func spoken(_ line: PatchLine) -> String {
        switch line.kind {
        case .added: "Added: \(line.text)"
        case .removed: "Removed: \(line.text)"
        case .file, .same, .gap: line.text
        }
    }
}
