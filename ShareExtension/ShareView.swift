import SwiftUI
import UIKit

struct ShareView: View {
    let load: () async -> CapturePayload
    let done: () -> Void

    @State private var payload = CapturePayload()
    @State private var targets: [CaptureTarget] = []
    @State private var status: String?
    @State private var loading = true
    @State private var loadError: String?
    @State private var sending: String?
    @State private var sent = false
    @State private var settings = AppSettings.shared

    var body: some View {
        NavigationStack {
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
                    Section("Save to") {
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
            .navigationTitle("Glance")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(sent ? "Done" : "Cancel") { done() }
                }
            }
            .task {
                payload = await load()
                await loadTargets()
            }
        }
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
                status = error.localizedDescription
            }
        }
    }
}
