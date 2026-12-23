import Foundation
import Observation

@Observable
final class StatusStore {
    private(set) var status: Status?
    /// True once this launch has heard from the server, until it is lost again.
    private(set) var fresh = false
    /// Why the status is missing or old.
    private(set) var problem: String?

    private var failures = 0
    private var savedAt: Date?
    private let settings: AppSettings

    init(settings: AppSettings = .shared) {
        self.settings = settings
        if !SampleMode.isEnabled { status = Self.saved() }
    }

    /// Streams updates for as long as the caller's task lives, falling back to
    /// polling whenever the stream is unavailable.
    @MainActor
    func run() async {
        if SampleMode.isEnabled {
            while !Task.isCancelled {
                await load()
                try? await Task.sleep(for: .seconds(2))
            }
            return
        }
        // back from the background: what is on screen may be hours old
        if let shown = status, Date().timeIntervalSince(shown.generatedAt) > 120 { fresh = false }
        while !Task.isCancelled {
            guard settings.isConfigured else {
                try? await Task.sleep(for: .seconds(2))
                continue
            }
            do {
                for try await snapshot in EventStream(client: settings.client).statuses() {
                    accept(snapshot.status, raw: snapshot.raw)
                }
            } catch {
                if isCancellation(error) { return }
            }
            if Task.isCancelled { return }
            // stream dropped: poll once, then retry the stream shortly
            await load()
            try? await Task.sleep(for: .seconds(5))
        }
    }

    @MainActor
    func load() async {
        guard settings.isConfigured else { return }
        do {
            let data = try await settings.client.statusData()
            accept(try APIClient.decoder.decode(Status.self, from: data), raw: data)
        } catch {
            if isCancellation(error) { return }
            failures += 1
            // one miss is often just a hiccup, so it takes two to call live data old
            guard !fresh || failures >= 2 else { return }
            fresh = false
            problem = error.localizedDescription
        }
    }

    @MainActor
    private func accept(_ new: Status, raw: Data) {
        status = new
        fresh = true
        problem = nil
        failures = 0
        guard !SampleMode.isEnabled else { return }
        if savedAt.map({ Date().timeIntervalSince($0) > 60 }) ?? true {
            savedAt = Date()
            try? raw.write(to: Self.file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }

    /// Another server: what is on screen describes the old one.
    @MainActor
    func reset() {
        status = nil; fresh = false; problem = nil; failures = 0; savedAt = nil
        try? FileManager.default.removeItem(at: Self.file)
    }

    // The last status, so a launch without a connection still shows something.
    private static var file: URL { .cachesDirectory.appending(path: "last-status.json") }

    private static func saved() -> Status? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? APIClient.decoder.decode(Status.self, from: data)
    }
}
