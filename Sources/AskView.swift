import SwiftUI

enum AskPlace: Hashable {
    case problem(ProblemSubject, title: String)
    case details(HomePlace)
}

struct AskSheet<DetailsContent: View>: View {
    let store: AskStore
    let problems: ProblemStore
    let findings: [Finding]
    @ViewBuilder let detailsView: (HomePlace) -> DetailsContent

    @Environment(\.dismiss) private var dismiss
    @State private var path: [AskPlace] = []
    @State private var draft = ""
    @Environment(\.verticalSizeClass) private var height
    @FocusState private var focused: Bool
    @State private var didFocusOnOpen = false

    private var trimmedDraft: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if store.unsupported {
                    ContentUnavailableView(
                        "Not on this server yet",
                        systemImage: "sparkle.magnifyingglass",
                        description: Text("The server does not answer questions yet.")
                    )
                } else {
                    conversation
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Ask Your Home")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !store.turns.isEmpty {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Clear") { store.clear() }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
            .navigationDestination(for: AskPlace.self) { place in
                switch place {
                case .problem(let subject, let title):
                    ProblemView(
                        subject: subject,
                        initialTitle: title,
                        initialLevel: nil,
                        fallbackTarget: subject.fallbackHomePlace,
                        store: problems,
                        openDetails: { path.append(.details($0)) }
                    )
                case .details(let homePlace):
                    detailsView(homePlace)
                }
            }
        }
        .presentationSizing(.form)
        .onAppear {
            guard !didFocusOnOpen, !store.unsupported else { return }
            didFocusOnOpen = true
            // An iPhone on its side has no room for the keyboard and the suggestions both.
            focused = height != .compact
        }
        .onChange(of: store.lastAnnouncement?.id) { _, _ in
            if let text = store.lastAnnouncement?.text {
                AccessibilityNotification.Announcement(text).post()
            }
        }
    }

    private var conversation: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if store.turns.isEmpty {
                        suggestions
                    } else {
                        ForEach(store.turns) { turn in
                            turnView(turn).id(turn.id)
                        }
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .frame(maxWidth: .readable)
                .padding(.horizontal)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity)
            }
            .safeAreaBar(edge: .bottom) { inputBar }
            .onChange(of: store.turns) { _, _ in
                withAnimation { proxy.scrollTo("bottom", anchor: .bottom) }
            }
        }
    }

    private var suggestions: some View {
        let items = AskStore.suggestions(for: findings)
        return Card {
            VStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.offset) { index, suggestion in
                    if index > 0 { Divider().padding(.horizontal, 16) }
                    Button {
                        focused = false
                        store.ask(suggestion)
                    } label: {
                        HStack(spacing: 12) {
                            Text(suggestion)
                                .foregroundStyle(.primary)
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Chevron()
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 13)
                        .contentShape(.rect)
                    }
                    .buttonStyle(PressableStyle())
                    .hoverEffect()
                }
            }
        }
    }

    private func turnView(_ turn: AskTurn) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Spacer(minLength: 48)
                Text(turn.question)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .foregroundStyle(.white)
                    .background(AreaColor.ai, in: .rect(cornerRadius: 18))
                    .textSelection(.enabled)
            }
            switch turn.status {
            case .asking:
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Looking around…")
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button("Stop") { store.cancel() }
                        .font(.subheadline.weight(.semibold))
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                }
                .padding(.vertical, 4)
            case .answered(let response):
                if !response.answer.isEmpty {
                    Text(response.answer)
                        .font(.body)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if !response.about.isEmpty {
                    Card {
                        VStack(spacing: 0) {
                            ForEach(Array(response.about.enumerated()), id: \.offset) { index, item in
                                if index > 0 { Divider().padding(.leading, 59).padding(.trailing, 16) }
                                Button {
                                    path.append(.problem(item.subject, title: item.displayTitle))
                                } label: {
                                    InfoRow(
                                        icon: aboutIcon(for: item.kind),
                                        area: aboutColor(for: item.kind),
                                        title: item.displayTitle,
                                        detail: ""
                                    ) {
                                        Chevron()
                                    }
                                }
                                .buttonStyle(PressableStyle())
                                .hoverEffect()
                            }
                        }
                    }
                }
                if let line = response.attributionLine {
                    Text(line)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            case .failed(let message):
                VStack(alignment: .leading, spacing: 8) {
                    Text(message)
                        .font(.subheadline)
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("Try Again") {
                        store.retry(turn.id)
                    }
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .disabled(store.isAsking)
                }
            }
        }
    }

    private var inputBar: some View {
        HStack(spacing: 10) {
            TextField("Ask a question", text: $draft)
                .focused($focused)
                .submitLabel(.send)
                .onSubmit { send() }
                .onChange(of: draft) { _, newValue in
                    if newValue.count > AskStore.maxCharacters {
                        draft = String(newValue.prefix(AskStore.maxCharacters))
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Color(.secondarySystemGroupedBackground), in: .capsule)
                .accessibilityIdentifier("Ask question field")
            Button(action: send) {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.title2)
                    .frame(width: 44, height: 44)
            }
            .disabled(trimmedDraft.isEmpty || store.isAsking)
            .accessibilityLabel("Send")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private func send() {
        let question = trimmedDraft
        guard !question.isEmpty, !store.isAsking else { return }
        draft = ""
        focused = false
        store.ask(question)
    }

    private func aboutIcon(for kind: ProblemSubject.Kind) -> String {
        switch kind {
        case .service: "shippingbox.fill"
        case .monitor: "waveform.path.ecg"
        case .backup: "externaldrive.fill"
        case .disk: "internaldrive.fill"
        case .host: "cpu.fill"
        case .unknown: "exclamationmark.triangle.fill"
        }
    }

    private func aboutColor(for kind: ProblemSubject.Kind) -> Color {
        switch kind {
        case .service, .monitor: AreaColor.services
        case .backup: AreaColor.backups
        case .disk, .host: AreaColor.server
        case .unknown: AreaColor.ai
        }
    }
}
