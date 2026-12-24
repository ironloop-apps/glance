import Foundation
import Observation

@Observable
final class StatusStore {
    private(set) var status: Status?
    /// True once this launch has heard from the server, until it is lost again.
    private(set) var fresh = false
    /// Why the status is missing or old.
    private(set) var problem: String?
    /// The server answered but refused the key: trying again can't help.
    private(set) var keyRefused = false
    /// The server answered in a format this version doesn't understand.
    private(set) var answerUnreadable = false

    private var failures = 0
    private var savedAt: Date?
    private var lastHeard = Date()
    private let server: Connection

    init(server: Connection = AppSettings.shared.connection) {
        self.server = server
        if !SampleMode.isEnabled { status = saved() }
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
            guard server.isConfigured else {
                try? await Task.sleep(for: .seconds(2))
                continue
            }
            // the first answer without waiting for the stream to open
            if !fresh { await load() }
            await stream()
            if Task.isCancelled { return }
            // stream dropped: poll once, then retry the stream shortly
            await load()
            try? await Task.sleep(for: .seconds(5))
        }
    }

    /// The server says something every 20 seconds, if only a ping. A connection that died without a word
    /// would otherwise look live for minutes, so silence ends it.
    @MainActor
    private func stream() async {
        lastHeard = Date()
        let client = server.client
        await withTaskGroup(of: Void.self) { group in
            group.addTask { @MainActor [weak self] in
                guard let self else { return }
                do {
                    for try await event in EventStream(client: client).events() {
                        switch event {
                        case .status(let status, let raw):
                            self.lastHeard = Date()
                            self.accept(status, raw: raw)
                        case .other:
                            self.lastHeard = Date()
                        case .unreadable:
                            self.fresh = false
                            self.keyRefused = false
                            self.answerUnreadable = true
                            self.problem = APIError.unreadable.errorDescription
                            return
                        }
                    }
                } catch {}
            }
            group.addTask { @MainActor [weak self] in
                while !Task.isCancelled, let self, Date().timeIntervalSince(self.lastHeard) < 35 {
                    try? await Task.sleep(for: .seconds(3))
                }
            }
            await group.next()
            group.cancelAll()
        }
    }

    @MainActor
    func load() async {
        guard server.isConfigured else { return }
        do {
            let data = try await server.client.statusData()
            // the server was changed meanwhile: its answer must not be saved
            guard !Task.isCancelled else { return }
            accept(try APIClient.decode(Status.self, from: data), raw: data)
        } catch {
            if isCancellation(error) { return }
            failures += 1
            let isUnreadable = if case APIError.unreadable = error { true } else { false }
            // one miss is often just a hiccup, so it takes two to call live data old
            guard !fresh || failures >= 2 || isUnreadable else { return }
            fresh = false
            problem = error.localizedDescription
            keyRefused = false
            answerUnreadable = isUnreadable
            if case APIError.unauthorized = error { keyRefused = true }
        }
    }

    @MainActor
    private func accept(_ new: Status, raw: Data) {
        problem = nil
        keyRefused = false
        answerUnreadable = false
        failures = 0
        // a slow answer to a question can arrive after newer news from the stream
        if fresh, let status, new.generatedAt < status.generatedAt { return }
        status = new
        fresh = true
        guard !SampleMode.isEnabled else { return }
        if savedAt.map({ Date().timeIntervalSince($0) > 60 }) ?? true {
            savedAt = Date()
            try? raw.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }

    /// Another server: the status saved for the next launch describes the old one.
    static func forget() {
        let caches = URL.cachesDirectory
        for name in (try? FileManager.default.contentsOfDirectory(atPath: caches.path)) ?? [] where name.hasPrefix("last-status") {
            try? FileManager.default.removeItem(at: caches.appending(path: name))
        }
    }

    // The last status, so a launch without a connection still shows something.
    // One per server, so an answer that lands during a switch is never shown for the next one.
    private var file: URL {
        let name = server.baseURL.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "server"
        return .cachesDirectory.appending(path: "last-status-\(name).json")
    }

    private func saved() -> Status? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? APIClient.decoder.decode(Status.self, from: data)
    }
}
