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

    var body: some View {
        Button {
            if store.isRunning(action.id) {
                store.show(action.id)
            } else if action.needsConfirmation {
                confirming = true
            } else {
                start()
            }
        } label: {
            label.contentShape(.rect)
        }
        .confirmationDialog("\(action.label)?", isPresented: $confirming, titleVisibility: .visible) {
            Button(action.label, role: action.isDestructive ? .destructive : nil) { start() }
            Button("Cancel", role: .cancel) {}
        } message: {
            if let description = action.description { Text(description) }
        }
    }

    private func start() { store.run(action, showOutput: showOutput) }
}

/// Touch-and-hold menu shared by the tiles on Home and the rows in Actions.
struct ActionMenu: View {
    let action: HomelabAction
    let store: ActionsStore

    var body: some View {
        if store.latest(action.id) != nil || store.errors[action.id] != nil {
            Button("Show last run", systemImage: "text.alignleft") { store.show(action.id) }
        }
        if store.isPinned(action.id) {
            Button("Remove from Home", systemImage: "pin.slash") { store.togglePin(action.id) }
        } else {
            Button("Add to Home", systemImage: "pin") { store.togglePin(action.id) }
        }
    }
}

/// How the newest run of an action went, in one line.
struct RunSummary {
    let text: String
    let failed: Bool

    init?(actionID: String, store: ActionsStore) {
        if let error = store.errors[actionID] {
            text = error
            failed = true
        } else if store.isRunning(actionID) {
            text = "Running"
            failed = false
        } else if let job = store.latest(actionID),
                  // after a day the description says more than an old result
                  Date().timeIntervalSince(job.endedAt ?? job.startedAt) < 86_400 {
            text = Self.describe(job)
            failed = job.state == .failed
        } else {
            return nil
        }
    }

    static func describe(_ job: Job) -> String {
        guard let ended = job.endedAt, !job.isRunning else { return "Running" }
        let when = ended.formatted(.relative(presentation: .named))
        if job.state == .failed {
            let why = job.error ?? job.lastLine
            return why.map { "Failed \(when): \($0)" } ?? "Failed \(when)"
        }
        return "Finished \(when), took \(DateText.duration(ended.timeIntervalSince(job.startedAt)))"
    }
}

/// The running action, or the result it just had, above the tab bar on every tab.
struct RunBar: View {
    let store: ActionsStore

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
                                .frame(maxWidth: 72, alignment: .trailing)
                        }
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityHint("Shows the output")
            } else if let job = store.announced {
                Button {
                    store.show(job.action)
                } label: {
                    HStack(spacing: 12) {
                        JobSymbol(state: job.state)
                        Text(store.label(for: job.action)).font(.subheadline.weight(.semibold)).lineLimit(1)
                        Text(job.state == .failed ? "failed" : "finished").font(.subheadline).foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityHint("Shows the output")
                Button("Dismiss", systemImage: "xmark") { store.dismissAnnouncement() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 18)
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
                if let error = store.errors[run.id] {
                    ContentUnavailableView("No result", systemImage: "exclamationmark.triangle", description: Text(error))
                } else if store.isRunning(run.id), (store.running[run.id] ?? nil) == nil {
                    // started, but the server has not answered yet; never show an older run here
                    ProgressView("Starting")
                } else if let job = store.latest(run.id) {
                    RunOutputView(job: job, title: run.title).id(job.id)
                } else {
                    ProgressView()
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

    private let settings: AppSettings

    init(job: Job, title: String, settings: AppSettings = .shared) {
        _job = State(initialValue: job)
        self.title = title
        self.settings = settings
    }

    private var output: String { (job.tail ?? []).joined(separator: "\n") }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            state.padding(.horizontal, 20)
            ScrollView {
                Text(output.isEmpty ? (job.isRunning ? "No output yet" : "No output") : output)
                    .font(.footnote.monospaced())
                    .foregroundStyle(output.isEmpty ? .secondary : .primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
            }
            // stay at the newest line while output arrives
            .defaultScrollAnchor(.bottom, for: .sizeChanges)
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
            while job.isRunning, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                await refresh()
            }
        }
    }

    private var state: some View {
        HStack(spacing: 12) {
            JobSymbol(state: job.state)
            VStack(alignment: .leading, spacing: 2) {
                Text(headline).font(.headline)
                if job.isRunning {
                    Text("\(Text(job.startedAt, style: .timer)) so far. You can close this, it keeps going.")
                        .font(.subheadline).foregroundStyle(.secondary)
                } else {
                    Text(RunSummary.describe(job)).font(.subheadline).foregroundStyle(.secondary)
                }
                if let fetchError {
                    Text(fetchError).font(.subheadline).foregroundStyle(.orange)
                }
            }
        }
    }

    private var headline: String {
        switch job.state {
        case .running: return "Running"
        case .succeeded: return "Finished"
        case .failed:
            // zero says nothing; anything else helps to find the cause
            return job.exitCode.flatMap { $0 == 0 ? nil : "Failed with code \($0)" } ?? "Failed"
        }
    }

    @MainActor
    private func refresh() async {
        do {
            job = try await settings.client.job(id: job.id)
            fetchError = nil
        } catch {
            // the server only keeps a short history; keep what is on screen
            if !isCancellation(error) { fetchError = "Not updated: \(error.localizedDescription)" }
        }
    }
}
