import SwiftUI
import UIKit

/// Runs an action, or opens its output while it is running. Owns the
/// confirmation, so the question appears at the button that was pressed.
struct RunButton<Content: View>: View {
    let action: HomelabAction
    let store: ActionsStore
    /// Whether the output opens by itself; otherwise the bar above the tabs reports.
    let showOutput: Bool
    @ViewBuilder let label: Content

    @State private var confirming = false

    private var mayBeRunning: Bool {
        store.uncertain.contains(action.id) || store.lost.contains(action.id)
    }

    var body: some View {
        Button {
            if store.isRunning(action.id) {
                store.show(action.id)
            } else if action.needsConfirmation || mayBeRunning {
                confirming = true
            } else {
                start()
            }
        } label: {
            label.contentShape(.rect)
        }
        .confirmationDialog(
            mayBeRunning ? "It may already be running. Run again?" : "\(action.label)?",
            isPresented: $confirming,
            titleVisibility: .visible
        ) {
            Button(mayBeRunning ? "Run again" : action.label, role: action.isDestructive ? .destructive : nil) { start() }
            Button("Cancel", role: .cancel) {}
        } message: {
            if mayBeRunning {
                Text(action.description ?? action.label)
            } else if let description = action.description {
                Text(description)
            }
        }
    }

    private func start() { store.run(action, showOutput: showOutput) }
}

/// Touch-and-hold menu shared by the tiles on Home and the rows in Actions.
/// Every refresh replaces the runs this reads. What the menu shows is worked out apart from its
/// buttons, so an open menu is only built again when it changes: rebuilt under a finger, it lost the tap.
struct ActionMenu: View {
    let action: HomelabAction
    let store: ActionsStore

    var body: some View {
        Items(id: action.id,
              hasRun: store.latest(action.id) != nil || store.errors[action.id] != nil,
              pinned: store.isPinned(action.id),
              source: ObjectIdentifier(store),
              store: store)
            .equatable()
    }

    private struct Items: View, Equatable {
        let id: String
        let hasRun: Bool
        let pinned: Bool
        /// Which store: another server has another one.
        let source: ObjectIdentifier
        let store: ActionsStore

        nonisolated static func == (a: Items, b: Items) -> Bool {
            a.id == b.id && a.hasRun == b.hasRun && a.pinned == b.pinned && a.source == b.source
        }

        var body: some View {
            if hasRun {
                Button("Show last run", systemImage: "text.alignleft") { store.show(id) }
            }
            Button(pinned ? "Remove from Home" : "Add to Home", systemImage: pinned ? "pin.slash" : "pin") { store.togglePin(id) }
        }
    }
}

/// How the newest run of an action went, in one line.
struct RunSummary {
    let text: String
    let failed: Bool

    init?(actionID: String, store: ActionsStore) {
        let uncertain = store.uncertain.contains(actionID) || store.lost.contains(actionID)
        if store.isRunning(actionID) {
            text = store.errors[actionID] ?? "Running"
            failed = false
        } else if let error = store.errors[actionID] {
            text = error
            failed = !uncertain
        } else if let job = store.latest(actionID),
                  // after a day the description says more than an old result
                  Date().timeIntervalSince(job.endedAt ?? job.startedAt) < 86_400 {
            text = Self.describe(job)
            failed = job.state == .failed
        } else {
            return nil
        }
    }

    /// Without the reason, where that is told in full below.
    static func describe(_ job: Job, reason: Bool = true) -> String {
        guard let ended = job.endedAt, !job.isRunning else { return "Running" }
        let when = ended.formatted(.relative(presentation: .named))
        switch job.state {
        case .failed:
            let why = reason ? job.error ?? job.lastLine : nil
            return why.map { "Failed \(when): \($0)" } ?? "Failed \(when)"
        case .succeeded:
            return "Finished \(when), took \(DateText.duration(ended.timeIntervalSince(job.startedAt)))"
        case .running, .unknown:
            return "Result unknown, \(when)"
        }
    }
}

/// The running action, or the result it just had, above the tab bar on every tab.
struct RunBar: View {
    let store: ActionsStore

    @ScaledMetric(relativeTo: .subheadline) private var timerWidth: CGFloat = 72

    var body: some View {
        HStack(spacing: 12) {
            if let id = store.barAction {
                Button {
                    store.show(id)
                } label: {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text(store.label(for: id)).font(.subheadline.weight(.semibold)).lineLimit(1)
                        Spacer(minLength: 8)
                        if store.running.count > 1 {
                            Text("+\(store.running.count - 1)").font(.subheadline).foregroundStyle(.secondary)
                        }
                        if let job = store.running[id] ?? nil {
                            Text(job.startedAt, style: .timer)
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.trailing)
                                .frame(maxWidth: min(timerWidth, 110), alignment: .trailing)
                        }
                    }
                    .frame(maxHeight: .infinity)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .hoverEffect()
                .accessibilityHint("Shows the output")
            } else if let notice = store.announced {
                Button {
                    store.show(notice.action)
                } label: {
                    HStack(spacing: 12) {
                        JobSymbol(state: notice.state)
                        // one text, so large type can't squeeze the name out; the symbol says how it ended
                        Text(noticeText(notice))
                            .font(.subheadline.weight(.semibold)).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .frame(maxHeight: .infinity)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .hoverEffect()
                .accessibilityHint("Shows the output")
                Button { store.dismissAnnouncement() } label: {
                    Image(systemName: "xmark").frame(width: 44, height: 44).contentShape(.rect)
                }
                    .accessibilityLabel("Dismiss")
                    .buttonStyle(.plain)
                    .hoverEffect()
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 18)
    }

    private func noticeText(_ notice: Notice) -> String {
        let name = store.label(for: notice.action)
        if notice.uncertain { return "\(name) may have started" }
        switch notice.state {
        case .succeeded: return "\(name) finished"
        case .failed: return "\(name) failed"
        case .running, .unknown: return "\(name) result unknown"
        }
    }
}

struct JobSymbol: View {
    let state: JobState

    var body: some View {
        switch state {
        case .running:
            ProgressView()
        case .succeeded:
            Image(systemName: "checkmark").fontWeight(.bold).foregroundStyle(.green)
                .accessibilityLabel("Finished")
        case .failed:
            Image(systemName: "xmark").fontWeight(.bold).foregroundStyle(.red)
                .accessibilityLabel("Failed")
        case .unknown:
            Image(systemName: "questionmark").fontWeight(.bold).foregroundStyle(.secondary)
                .accessibilityLabel("Unknown")
        }
    }
}

/// Live output of one action. Closing it does not stop the run.
struct RunSheet: View {
    let run: ShownRun
    let store: ActionsStore

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if store.isRunning(run.id), (store.running[run.id] ?? nil) == nil {
                    // started, but the server has not answered yet; never show an older run here
                    ProgressView("Starting")
                } else if store.uncertain.contains(run.id) {
                    ContentUnavailableView(
                        "May already be running",
                        systemImage: "questionmark.circle",
                        description: Text(store.errors[run.id] ?? "No answer from the server; it may have started.")
                    )
                } else if let error = store.errors[run.id], !store.lost.contains(run.id) {
                    ContentUnavailableView("Couldn't run it", systemImage: "exclamationmark.triangle", description: Text(error))
                } else if let job = store.latest(run.id) {
                    RunOutputView(job: job, title: run.title, problem: store.errors[run.id], server: store.server).id(job.id)
                } else {
                    ContentUnavailableView("No longer kept", systemImage: "clock", description: Text("The server only keeps the newest runs."))
                }
            }
            .navigationTitle(run.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

/// Follows the job while it runs, so output appears as the script prints it.
/// The output comes first; that is why anyone opens this.
struct RunOutputView: View {
    let title: String
    @State private var job: Job
    @State private var fetchError: String?

    private let server: Connection

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var height
    /// The state would leave no room for the output, so it scrolls along with it.
    private var crowded: Bool { typeSize.isAccessibilitySize || height == .compact }

    /// What went wrong with following it, as opposed to the run itself.
    let problem: String?
    /// The server forgot it, so how it ended will not be known.
    @State private var forgotten = false

    init(job: Job, title: String, problem: String? = nil, server: Connection) {
        self.problem = problem
        _job = State(initialValue: job)
        self.title = title
        self.server = server
    }

    private var output: String { (job.tail ?? []).joined(separator: "\n") }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !crowded { state.padding(.horizontal, 20) }
            ScrollView {
                if crowded { state.frame(maxWidth: .infinity, alignment: .leading).padding([.horizontal, .top], 16) }
                if let why = job.error, !why.isEmpty, job.state == .failed {
                    Text(why)
                        .font(.subheadline)
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding([.horizontal, .top], 16)
                }
                Text(output.isEmpty ? (job.isRunning ? "No output yet" : "No output") : output)
                    .font(.footnote.monospaced())
                    .foregroundStyle(output.isEmpty ? .secondary : .primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
            }
            // stay at the newest line while output arrives
            .defaultScrollAnchor(.bottom, for: .sizeChanges)
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .background(Color(.secondarySystemFill), in: .rect(cornerRadius: 20))
            .padding(.horizontal, 16)
        }
        .padding(.vertical, 12)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !output.isEmpty {
                ToolbarItem(placement: .topBarTrailing) { ShareLink(item: output) }
            }
        }
        .whileVisible {
            await refresh()
            while job.isRunning, !forgotten, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                await refresh()
            }
        }
    }

    private var state: some View {
        HStack(spacing: 12) {
            if forgotten { Image(systemName: "questionmark.circle").foregroundStyle(.secondary) } else { JobSymbol(state: job.state) }
            VStack(alignment: .leading, spacing: 2) {
                Text(headline).font(.headline)
                if forgotten {
                    Text("The server no longer knows this run.").font(.subheadline).foregroundStyle(.secondary)
                } else if job.isRunning {
                    Text("\(Text(job.startedAt, style: .timer)) so far. You can close this, it keeps going.")
                        .font(.subheadline).foregroundStyle(.secondary)
                } else {
                    Text(RunSummary.describe(job, reason: (job.error ?? "").isEmpty)).font(.subheadline).foregroundStyle(.secondary).lineLimit(3)
                }
                if let fetchError = fetchError ?? problem {
                    Text(fetchError).font(.subheadline).foregroundStyle(.orange)
                }
            }
        }
    }

    private var headline: String {
        switch job.state {
        case .running: return forgotten ? "Result unknown" : "Running"
        case .succeeded: return "Finished"
        case .failed:
            // zero says nothing; anything else helps to find the cause
            return job.exitCode.flatMap { $0 == 0 ? nil : "Failed with code \($0)" } ?? "Failed"
        case .unknown:
            return "Result unknown"
        }
    }

    @MainActor
    private func refresh() async {
        do {
            job = try await server.client.job(id: job.id)
            fetchError = nil
        } catch APIError.server(404, _) {
            forgotten = job.isRunning
        } catch {
            // the server only keeps a short history; keep what is on screen
            if !isCancellation(error) { fetchError = "Not updated: \(error.localizedDescription)" }
        }
    }
}
