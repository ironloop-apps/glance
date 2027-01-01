import SwiftUI
import UIKit

struct ShareView: View {
    let load: () async -> CapturePayload
    let done: () -> Void

    @State private var payload = CapturePayload()
    @State private var targets: [CaptureTarget] = []
    @State private var suggestions: [CaptureSuggestion] = []
    @State private var looking = false
    @State private var status: String?
    @State private var loading = true
    @State private var loadError: String?
    @State private var sending: String?
    @State private var sent = false
    /// The suggested place it went to.
    @State private var sentTo: String?
    @State private var settings = AppSettings.shared
    @State private var buy = BuyStore()
    /// The product being looked up: its answer takes the place of the list.
    @State private var product: String?

    var body: some View {
        NavigationStack {
            Group {
                if let product { BuyAnswerView(store: buy, id: product) } else { places }
            }
            .navigationTitle(product == nil ? "Glance" : "Should I Buy This?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(sent || product != nil ? "Done" : sending == nil ? "Cancel" : "Close") { done() }
                }
            }
            .task {
                payload = await load()
                async let places: Void = look()
                await loadTargets()
                await places
            }
        }
    }

    private var places: some View {
        Form {
            Section("Sharing") {
                if !payload.url.isEmpty {
                    Text(payload.url).font(.caption).lineLimit(3)
                }
                if !payload.text.isEmpty {
                    Text(payload.text).font(.caption).lineLimit(3)
                }
                if payload.hasFile {
                    LabeledContent(payload.filename, value: fileSize)
                        .font(.caption)
                }
                if let name = payload.tooLarge {
                    Text("\(name) is over 12 MB, too big to send from here.").foregroundStyle(.orange)
                } else if payload.isEmpty, loading {
                    ProgressView()
                } else if payload.isEmpty {
                    Text("Nothing to share").foregroundStyle(.secondary)
                }
            }

            if !settings.isConfigured {
                Section {
                    Text("Open Glance and set the server address first.")
                        .foregroundStyle(.secondary)
                }
            } else {
                if looking {
                    Section { HStack(spacing: 12) { ProgressView(); Text("Finding the right place…").foregroundStyle(.secondary) } }
                } else if !suggestions.isEmpty {
                    Section("Best place") {
                        ForEach(suggestions) { place in
                            SuggestionRow(place: place, sending: sending == place.id, sent: sentTo == place.id) { send(to: place) }
                                .disabled(place.isDone || sending != nil || sent)
                        }
                    }
                }
                Section(suggestions.isEmpty ? "Save to" : "Or save to") {
                    ForEach(offered) { target in
                        Button {
                            send(to: target)
                        } label: {
                            HStack {
                                Text(target.label).foregroundStyle(.primary)
                                Spacer()
                                if sending == target.id {
                                    ProgressView()
                                }
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .disabled(payload.isEmpty || sending != nil || sent)
                    }
                    if loading {
                        ProgressView()
                    } else if let loadError {
                        Text(loadError).foregroundStyle(.orange)
                        Button("Retry") { Task { await loadTargets() } }
                    } else if offered.isEmpty {
                        Text(targets.isEmpty
                             ? "No destinations set up on the server"
                             : "Nothing here accepts this")
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if let status {
                Section { Text(status).font(.caption) }
            }
        }
    }

    /// An older server, or one that can't tell, suggests nothing: the list below is there anyway.
    private func look() async {
        guard settings.isConfigured, !payload.isEmpty else { return }
        looking = true
        suggestions = (try? await settings.client.captureLook(url: payload.url, text: payload.text, filename: payload.filename)) ?? []
        looking = false
    }

    private func send(to place: CaptureSuggestion) {
        sending = place.id
        status = nil
        Task {
            defer { sending = nil }
            if place.id == CaptureSuggestion.buy {
                let new = await buy.start(url: payload.url, text: payload.text, picture: payload.data)
                (product, status) = (new?.id, buy.refusal)
                return
            }
            do {
                let result = try await settings.client.capture(
                    to: place.id, url: payload.url, text: payload.text, filename: payload.filename, data: payload.data)
                guard result.ok else { return status = result.detail ?? "Couldn't send it" }
                sent = true
                sentTo = place.id
                try? await Task.sleep(for: .milliseconds(900))
                done()
            } catch {
                status = Self.words(error)
            }
        }
    }

    /// A lost answer says nothing about what was sent: it isn't called a failure, so it isn't sent twice unseen.
    private static func words(_ error: Error) -> String {
        if case APIError.transport(_, let code?) = error, code == .timedOut || code == .networkConnectionLost {
            return "No answer came back. It may have arrived all the same, so look before you send it again."
        }
        return error.localizedDescription
    }

    private func loadTargets() async {
        guard settings.isConfigured else { return loading = false }
        loading = true
        loadError = nil
        do {
            targets = try await settings.client.captureTargets().targets
        } catch {
            loadError = error.localizedDescription
        }
        loading = false
    }

    /// Only offer targets that accept what was actually shared.
    private var offered: [CaptureTarget] {
        targets.filter { payload.suits($0.accepts) }
    }

    private var fileSize: String {
        ByteCountFormatter.string(fromByteCount: Int64(payload.data?.count ?? 0), countStyle: .file)
    }

    private func send(to target: CaptureTarget) {
        sending = target.id
        Task {
            defer { sending = nil }
            do {
                let result = try await settings.client.capture(
                    to: target.id,
                    url: payload.url,
                    text: payload.text,
                    filename: payload.filename,
                    data: payload.data
                )
                if result.ok, let link = result.link, target.accepts == "file" {
                    UIPasteboard.general.string = link
                }
                if result.ok {
                    sent = true
                    status = target.accepts == "file"
                        ? result.link == nil ? "Uploaded" : "Uploaded, link copied"
                        : "Saved to \(target.label)"
                    try? await Task.sleep(for: .milliseconds(600))
                    done()
                } else {
                    status = result.detail ?? "Couldn't save it"
                }
            } catch APIError.unreadable {
                sent = true
                status = target.accepts == "file"
                    ? "Uploaded, but the server's answer wasn't understood."
                    : "Saved to \(target.label), but the server's answer wasn't understood."
            } catch {
                status = Self.words(error)
            }
        }
    }
}

/// A place as one big button: what will happen, and with what.
private struct SuggestionRow: View {
    let place: CaptureSuggestion
    let sending: Bool
    let sent: Bool
    let action: () -> Void

    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        // in the largest sizes the symbol stands above the words, and nothing is cut
        let large = textSize.isAccessibilitySize
        let row = large ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 14))
        Button(action: action) {
            row {
                Image(systemName: place.icon ?? "house")
                    .font(.title2)
                    .foregroundStyle(place.isDone ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
                    .frame(width: large ? nil : 34)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(place.label).font(.headline).foregroundStyle(place.isDone ? .secondary : .primary)
                    if !place.about.isEmpty {
                        Text(place.about).font(.subheadline).foregroundStyle(.secondary).lineLimit(large ? nil : 2)
                    }
                }
                if !large { Spacer(minLength: 0) }
                if sending {
                    ProgressView()
                } else if sent || place.isDone {
                    Image(systemName: "checkmark.circle.fill").font(.title3).foregroundStyle(.green)
                        .accessibilityLabel(sent ? "Sent" : "Already there")
                }
            }
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}
