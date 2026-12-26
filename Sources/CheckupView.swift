import SwiftUI

/// Screens that open from AI.
enum AIPlace: Hashable {
    case checkup
    case finding(String)
}

/// The way into the check-up, on the AI tab. The server without one shows none.
struct CheckupSection: View {
    let store: CheckupStore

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
            }
        }
    }

    private func detail(_ checkup: Checkup) -> String {
        let open = checkup.findings.filter { store.state(of: $0) == CheckupStore.new }.count
        let mode = checkup.modes.first { $0.id == store.mode }?.name ?? ""
        return [mode, open == 0 ? "" : open == 1 ? "1 to decide" : "\(open) to decide"].filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

/// What the server finds in our own apps at night: how much it may do, what it did, and
/// what it found. Nothing here builds or releases anything.
struct CheckupView: View {
    let store: CheckupStore

    @Environment(\.dynamicTypeSize) private var typeSize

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
            } else {
                ProgressView().controlSize(.large)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemGroupedBackground))
        .navigationTitle("App check-up")
        .refreshable { await store.load() }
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
            Label {
                VStack(alignment: .leading, spacing: 1) {
                    Text(checkup.line)
                    if let next = checkup.nextAt, next > Date() {
                        Text("Starts \(DateText.inline(next))").font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            } icon: {
                Image(systemName: symbol(checkup.state)).foregroundStyle(.secondary)
            }
            // what it says is about the mode before, until the server answers
            .opacity(store.isChanging(CheckupStore.modeKey) ? 0.4 : 1)
            .accessibilityElement(children: .combine)
            if let refusal = store.refusals[CheckupStore.modeKey] {
                Refusal(text: refusal, old: store.isChanging(CheckupStore.modeKey))
            }
        } footer: {
            Text(checkup.modes.first { $0.id == store.mode }?.detail ?? "")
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
        let over = checkup.findings.filter { ![CheckupStore.new, CheckupStore.wanted, CheckupStore.notWanted].contains(store.state(of: $0)) }
        Section("To decide") {
            if new.isEmpty { Text("Nothing to decide").foregroundStyle(.secondary) }
            ForEach(new) { FindingRow(finding: $0) }
        }
        if !wanted.isEmpty {
            Section {
                ForEach(wanted) { FindingRow(finding: $0) }
            } header: {
                Text("For the next version")
            } footer: {
                Text("Marked, with the change kept ready. Nothing is built or released by itself.")
            }
        }
        if !notWanted.isEmpty || !over.isEmpty {
            Section {
                if !over.isEmpty { fold("Over", over) }
                if !notWanted.isEmpty { fold("Not wanted", notWanted) }
            }
        }
    }

    private func fold(_ name: String, _ findings: [AppFinding]) -> some View {
        DisclosureGroup {
            ForEach(findings) { FindingRow(finding: $0) }
        } label: {
            LabeledContent(name, value: findings.count.formatted())
        }
    }

    // MARK: The morning

    private var message: some View {
        Section {
            Toggle("Morning message", isOn: Binding(get: { store.notify }, set: { store.setNotify($0) }))
            if let refusal = store.refusals[CheckupStore.notifyKey] {
                Refusal(text: refusal, old: store.isChanging(CheckupStore.notifyKey))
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
            if let progress { LabeledContent("Looked at since it changed", value: progress) }
        }
    }

    private var title: String {
        if night.running { return "Tonight" }
        // it starts after midnight, so last night is today's date
        return DateText.dayOffset(night.startedAt, now: Date(), calendar: .current) == 0 ? "Last night" : "Last look, \(DateText.day(night.startedAt))"
    }
}

private struct FindingRow: View {
    let finding: AppFinding

    var body: some View {
        NavigationLink(value: AIPlace.finding(finding.id)) {
            VStack(alignment: .leading, spacing: 2) {
                Text(finding.title)
                Text(finding.place).font(.subheadline).foregroundStyle(.secondary)
                if let note {
                    Text(note.words).font(.subheadline).foregroundStyle(note.color)
                }
            }
        }
    }

    private var note: (words: String, color: Color)? {
        switch finding.state {
        case "done": ("In the app since", .secondary)
        case "gone": ("The code was changed since", .secondary)
        default: finding.serious ? ("Serious: \(finding.kind.lowercased())", .red) : nil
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
            if let finding, let detail = store.details[id] {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(finding.title).font(.title3.bold()).accessibilityAddTraits(.isHeader)
                        Text(finding.serious ? "Serious: \(finding.kind.lowercased())" : finding.kind)
                            .font(.subheadline)
                            .foregroundStyle(finding.serious ? Color.red : Color.secondary)
                    }
                    Text(detail.what)
                } footer: {
                    if let sure = detail.sure { Text(sure) }
                }
                if !detail.see.isEmpty {
                    Section("How to see it") {
                        ForEach(Array(detail.see.enumerated()), id: \.offset) { step in
                            Label { Text(step.element) } icon: { Text("\(step.offset + 1)").foregroundStyle(.secondary) }
                        }
                    }
                }
                change(detail)
                decision(finding)
            } else if let error = store.detailErrors[id] {
                LoadFailure(error) { await store.loadDetail(id) }
            } else if store.checkup != nil, finding == nil {
                Text("This finding is no longer there.").foregroundStyle(.secondary)
            }
        }
        .readableList()
        .overlay { if store.details[id] == nil, store.detailErrors[id] == nil, finding != nil { ProgressView().controlSize(.large) } }
        .navigationTitle(finding?.place ?? "Finding")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: id) { await store.loadDetail(id) }
        .sensoryFeedback(.error, trigger: store.refused)
    }

    private func change(_ detail: AppFindingDetail) -> some View {
        Section("The change") {
            if let fix = detail.fix, !fix.isEmpty { Text(fix) }
            if let tests = detail.tests, !tests.isEmpty {
                Label {
                    Text(tests).font(.subheadline)
                } icon: {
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
        switch state {
        case CheckupStore.new, CheckupStore.wanted, CheckupStore.notWanted:
            Section {
                // one row each, always both: what was pressed has the check mark
                choice("Want it", "checkmark", chosen: state == CheckupStore.wanted) { store.want(finding, state == CheckupStore.wanted ? nil : true) }
                choice("Not wanted", "xmark", chosen: state == CheckupStore.notWanted) { store.want(finding, state == CheckupStore.notWanted ? nil : false) }
                if let refusal = store.refusals[finding.id] { Refusal(text: refusal, old: changing) }
            } footer: {
                Text("“Want it” marks this and keeps the change for the next version. Nothing is built or released by itself. “Not wanted” never comes back.")
            }
        default:
            Section {
                Text(state == "done" ? "This is in the app’s code now." : "The code this was about has been changed since.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func choice(_ name: String, _ symbol: String, chosen: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Label(name, systemImage: symbol)
                Spacer()
                if chosen { Image(systemName: "checkmark.circle.fill").accessibilityHidden(true) }
            }
        }
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

private struct PatchText: View {
    let lines: [PatchLine]

    var body: some View {
        ScrollView(.horizontal) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(lines) { line in
                    Text(line.text.isEmpty ? " " : line.text)
                        .font(line.kind == .file ? .caption.bold() : .caption.monospaced())
                        .padding(.horizontal, 6)
                        .padding(.top, line.kind == .file || line.kind == .gap ? 8 : 0)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(back(line.kind))
                        .accessibilityLabel(spoken(line))
                }
            }
            .textSelection(.enabled)
        }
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
