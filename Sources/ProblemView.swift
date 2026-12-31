import SwiftUI

struct ProblemView: View {
    let subject: ProblemSubject
    let initialTitle: String
    let initialLevel: Finding.Level?
    let fallbackTarget: HomePlace?
    let store: ProblemStore
    let openDetails: (HomePlace) -> Void
    var replaceWithDetails: ((HomePlace) -> Void)? = nil

    @State private var confirmingFix: ProblemFix?
    @State private var logExpanded = false

    private var entry: ProblemStore.Entry { store.entry(for: subject) }
    private var detail: ProblemDetail? { entry.detail }
    private var displayTitle: String {
        // what Home called it stays while it is true
        if initialLevel != nil, !initialTitle.isEmpty, detail?.state != .fine { return initialTitle }
        if let title = detail?.title, !title.isEmpty { return title }
        return initialTitle.isEmpty ? subject.name : initialTitle
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                summaryCard
                if let detail {
                    fixSection(detail)
                    if let advice = detail.advice?.trimmingCharacters(in: .whitespacesAndNewlines), !advice.isEmpty {
                        Card {
                            Text(advice)
                                .font(.body)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(16)
                        }
                    }
                    if !detail.checked.isEmpty {
                        SectionTitle("What was checked")
                        Card {
                            VStack(spacing: 0) {
                                ForEach(Array(detail.checked.enumerated()), id: \.offset) { index, item in
                                    if index > 0 { Divider().padding(.horizontal, 16) }
                                    EdgePair(leading: item.label, trailing: item.value)
                                        .padding(.horizontal, 16)
                                        .padding(.vertical, 12)
                                }
                            }
                        }
                    }
                    if !detail.log.isEmpty {
                        Card {
                            DisclosureGroup("From its log", isExpanded: $logExpanded) {
                                Text(detail.log.joined(separator: "\n"))
                                    .font(.footnote.monospaced())
                                    .foregroundStyle(.primary)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.top, 8)
                            }
                            .padding(16)
                        }
                    }
                }
                if let fallbackTarget {
                    Card {
                        Button { openDetails(fallbackTarget) } label: {
                            InfoRow(icon: detailsIcon(for: fallbackTarget), title: "Details", detail: "") {
                                Chevron()
                            }
                        }
                        .buttonStyle(PressableStyle())
                        .hoverEffect()
                    }
                }
            }
            .frame(maxWidth: .readable)
            .padding(.horizontal)
            .padding(.bottom)
            .frame(maxWidth: .infinity)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(subject.name)
        .navigationBarTitleDisplayMode(.inline)
        .pullToRefresh { await store.load(subject, manualRefresh: true) }
        .refreshShortcut { await store.load(subject, manualRefresh: true) }
        .task(id: subject) { await store.load(subject) }
        .onChange(of: store.unsupported) { _, unsupported in
            if unsupported, let fallbackTarget {
                replaceWithDetails?(fallbackTarget)
            }
        }
        .onChange(of: store.lastAnnouncement?.id) { _, _ in
            if let text = store.lastAnnouncement?.text {
                AccessibilityNotification.Announcement(text).post()
            }
        }
    }

    // MARK: What is wrong

    private var summaryCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                if let detail {
                    summaryHeader(detail: detail)
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel(spokenSummary(detail))
                } else {
                    titleRow
                    if let error = entry.loadError {
                        Text(error)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Button("Try Again") {
                            Task { await store.load(subject, manualRefresh: true) }
                        }
                        .fontWeight(.semibold)
                        .buttonStyle(.borderedProminent)
                        .buttonBorderShape(.capsule)
                    } else {
                        HStack {
                            ProgressView()
                            Spacer()
                        }
                        .padding(.top, 2)
                    }
                }
            }
            .padding(16)
        }
    }

    private var titleRow: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: statusIcon.symbol)
                .font(.title3)
                .foregroundStyle(statusIcon.color)
                .accessibilityHidden(true)
            Text(displayTitle)
                .font(.title3.bold())
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func summaryHeader(detail: ProblemDetail) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            titleRow
            if !detail.cause.isEmpty {
                Text(detail.cause)
                    .font(.body)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            let since = detail.sinceLine()
            if detail.confidenceNote != nil || since != nil {
                VStack(alignment: .leading, spacing: 2) {
                    if let confidence = detail.confidenceNote {
                        Text(confidence)
                    }
                    if let since {
                        Text(since)
                    }
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
            }
        }
    }

    private var statusIcon: (symbol: String, color: Color, label: String) {
        if let state = detail?.state {
            switch state {
            case .broken: return ("xmark.circle.fill", .red, "Broken")
            case .warning: return ("exclamationmark.triangle.fill", .orange, "Warning")
            case .fine: return ("checkmark.circle.fill", .green, "Working")
            case .unknown: return ("questionmark.circle.fill", .secondary, "Unknown")
            }
        }
        switch initialLevel {
        case .broken?: return ("xmark.circle.fill", .red, "Broken")
        case .warning?: return ("exclamationmark.triangle.fill", .orange, "Warning")
        case .note?, nil: return ("questionmark.circle.fill", .secondary, "Unknown")
        }
    }

    private func spokenSummary(_ detail: ProblemDetail) -> String {
        let parts: [String?] = [
            statusIcon.label + ": " + displayTitle,
            detail.cause,
            detail.confidenceNote,
            detail.sinceLine(),
        ]
        return parts
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: ". ")
    }

    // MARK: Fixes

    @ViewBuilder
    private func fixSection(_ detail: ProblemDetail) -> some View {
        let phase = entry.followUp.phase
        let working = entry.followUp.isWorking

        if case .fixed = phase {
            fixedBanner
        } else if working, detail.state == .fine {
            HStack(spacing: 8) {
                ProgressView()
                Text("Making sure it stays that way…").foregroundStyle(.secondary)
            }
            .font(.subheadline)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .accessibilityElement(children: .combine)
        } else if detail.state != .fine || working {
            if case .notFixed(_, let reason) = phase {
                VStack(alignment: .leading, spacing: 4) {
                    Label("That didn't fix it", systemImage: "xmark.circle.fill")
                        .font(.headline)
                        .foregroundStyle(.red)
                    if let reason, !reason.isEmpty {
                        Text(reason)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 6)
            } else if let recommended = detail.recommendedFix {
                prominentFixButton(recommended, working: working)
            }

            // after one that didn't help, the new answer may well recommend another
            let rows = if case .notFixed = phase { detail.fixes } else { detail.otherFixes }
            if !rows.isEmpty {
                otherFixesCard(rows, phase: phase, working: working)
            }
        }
    }

    private var fixedBanner: some View {
        Label("Working again", systemImage: "checkmark.circle.fill")
            .font(.headline)
            .foregroundStyle(.green)
            .frame(maxWidth: .infinity, minHeight: 50)
    }

    private func prominentFixButton(_ fix: ProblemFix, working: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                trigger(fix)
            } label: {
                Text(fix.label)
                    .opacity(working ? 0 : 1)
                    .overlay {
                        if working { ProgressView().tint(.white) }
                    }
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .disabled(working || !fix.isRunnable)
            .accessibilityLabel(working ? "Fixing \(fix.label)" : fix.label)
            .confirmationDialog(
                confirmTitle(for: fix),
                isPresented: confirmationBinding(for: fix),
                titleVisibility: .visible
            ) {
                Button(confirmButtonTitle(for: fix), role: .destructive) {
                    confirmingFix = nil
                    store.applyFix(fix, for: subject)
                }
                Button("Cancel", role: .cancel) { confirmingFix = nil }
            } message: {
                Text(confirmMessage(for: fix))
            }
            if !fix.detail.isEmpty {
                Text(fix.detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
            }
        }
    }

    private func otherFixesCard(_ fixes: [ProblemFix], phase: FixFollowUp.Phase, working: Bool) -> some View {
        Card {
            VStack(spacing: 0) {
                ForEach(Array(fixes.enumerated()), id: \.element.id) { index, fix in
                    if index > 0 { Divider().padding(.leading, 59).padding(.trailing, 16) }
                    let thisWorking = isFixActive(fix, in: phase)
                    Button {
                        trigger(fix)
                    } label: {
                        InfoRow(icon: fix.service != nil ? "arrow.clockwise" : "bolt.fill",
                                title: fix.label,
                                detail: fix.detail) {
                            if thisWorking {
                                ProgressView()
                            } else {
                                Chevron()
                            }
                        }
                    }
                    .buttonStyle(PressableStyle())
                    .hoverEffect()
                    .disabled(working || !fix.isRunnable)
                    .confirmationDialog(
                        confirmTitle(for: fix),
                        isPresented: confirmationBinding(for: fix),
                        titleVisibility: .visible
                    ) {
                        Button(confirmButtonTitle(for: fix), role: .destructive) {
                            confirmingFix = nil
                            store.applyFix(fix, for: subject)
                        }
                        Button("Cancel", role: .cancel) { confirmingFix = nil }
                    } message: {
                        Text(confirmMessage(for: fix))
                    }
                }
            }
        }
    }

    private func trigger(_ fix: ProblemFix) {
        if fix.confirm {
            confirmingFix = fix
        } else {
            store.applyFix(fix, for: subject)
        }
    }

    private func confirmationBinding(for fix: ProblemFix) -> Binding<Bool> {
        Binding(
            get: { confirmingFix == fix },
            set: { if !$0 { confirmingFix = nil } }
        )
    }

    private func isFixActive(_ fix: ProblemFix, in phase: FixFollowUp.Phase) -> Bool {
        switch phase {
        case .applying(let active), .polling(let active, _): active == fix
        case .idle, .fixed, .notFixed: false
        }
    }

    private func confirmTitle(for fix: ProblemFix) -> String {
        if let service = fix.service, !service.isEmpty { return "Restart \(service)?" }
        return "\(fix.label)?"
    }

    private func confirmButtonTitle(for fix: ProblemFix) -> String {
        if let service = fix.service, !service.isEmpty { return "Restart" }
        return fix.label
    }

    private func confirmMessage(for fix: ProblemFix) -> String {
        if let service = fix.service, !service.isEmpty {
            let stop = "This will stop \(service) while it restarts."
            return fix.detail.isEmpty ? stop : "\(stop) \(fix.detail)"
        }
        return fix.detail.isEmpty ? "This may briefly stop \(subject.name)." : fix.detail
    }

    private func detailsIcon(for place: HomePlace) -> String {
        switch place {
        case .services, .service: "shippingbox.fill"
        case .backups: "externaldrive.fill"
        case .server: "cpu.fill"
        case .renewals: "creditcard.fill"
        case .problem: "exclamationmark.triangle"
        }
    }
}

extension ProblemSubject {
    var fallbackHomePlace: HomePlace? {
        switch kind {
        case .service: .service(name)
        case .monitor: .services
        case .backup: .backups
        case .disk, .host: .server
        case .unknown: nil
        }
    }
}
