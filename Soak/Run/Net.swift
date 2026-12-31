import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import Glance

typealias NetResult = Swift.Result<(Data, Int), Error>

/// One in-flight HTTP request held by the fake network harness until the soak decides when and how it answers.
final class Flight: @unchecked Sendable, Identifiable {
    let id: Int
    let request: URLRequest
    let method: String
    let path: String
    let host: String
    let query: [String: String]
    let body: [String: Any]
    let rawBody: Data?
    let tag: String?

    private let lock = NSLock()
    private var cont: CheckedContinuation<(Data, Int), Error>?
    private var settled: NetResult?

    init(id: Int, request: URLRequest, tag: String? = nil) {
        self.id = id
        self.request = request
        self.method = request.httpMethod ?? "GET"
        let comps = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
        self.path = comps?.path ?? request.url?.path ?? ""
        self.host = comps?.host ?? ""
        var q: [String: String] = [:]
        for item in comps?.queryItems ?? [] { q[item.name] = item.value ?? "" }
        self.query = q
        self.rawBody = request.httpBody
        self.body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        self.tag = tag
    }

    var isSettled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return settled != nil
    }

    func install(_ continuation: CheckedContinuation<(Data, Int), Error>) {
        lock.lock()
        if let result = settled {
            lock.unlock()
            continuation.resume(with: result)
            return
        }
        cont = continuation
        lock.unlock()
    }

    func resume(with result: NetResult) {
        lock.lock()
        guard settled == nil else {
            lock.unlock()
            return
        }
        settled = result
        let c = cont
        cont = nil
        lock.unlock()
        c?.resume(with: result)
    }

    func cancel() {
        resume(with: .failure(CancellationError()))
    }
}

/// Fake network layer installed into `APIClient.stand` for one situation.
@MainActor
final class Net {
    @TaskLocal static var requestTag: String?

    private(set) var flights: [Flight] = []
    private var nextID = 0
    var allowedHosts: Set<String> = []
    /// Called synchronously on `@MainActor` when a request is asked.
    var onRequest: ((Flight) -> Void)?
    /// When set, requests answer immediately through this closure instead of queuing.
    var autoRespond: ((Flight) -> NetResult)?

    func install(baseURL: String = "https://home.example.com", apiKey: String = "sample") {
        SampleMode.isEnabled = true
        SampleMode.words = []
        Self.clearDefaults()
        let conn = Connection(
            baseURL: baseURL,
            apiKey: apiKey,
            sideloadURL: "https://apps.example.com",
            sideloadKey: "sample"
        )
        if let host = URL(string: conn.baseURL)?.host {
            allowedHosts = [host]
        }
        AppSettings.shared.apply(conn)
        APIClient.stand = { [weak self] request in
            guard let self else { throw CancellationError() }
            return try await self.handle(request)
        }
    }

    static func clearDefaults() {
        let d = UserDefaults.standard
        for key in d.dictionaryRepresentation().keys
            where key.hasPrefix("pinnedActions") || key.hasPrefix("runsSeenUntil") || key.hasPrefix("checkupSeen") {
            d.removeObject(forKey: key)
        }
    }

    func uninstall() {
        onRequest = nil
        autoRespond = nil
        cancelAll()
        APIClient.stand = nil
    }

    @MainActor
    private func handle(_ request: URLRequest) async throws -> (Data, Int) {
        nextID += 1
        let flight = Flight(id: nextID, request: request, tag: Self.requestTag)
        if !allowedHosts.isEmpty && !allowedHosts.contains(flight.host) {
            throw CancellationError()
        }
        onRequest?(flight)
        if let autoRespond {
            return try autoRespond(flight).get()
        }
        flights.append(flight)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                flight.install(cont)
            }
        } onCancel: {
            flight.cancel()
        }
    }

    func prune() {
        flights.removeAll(where: \.isSettled)
    }

    func takeFirst(where pred: (Flight) -> Bool = { _ in true }) -> Flight? {
        prune()
        guard let i = flights.firstIndex(where: pred) else { return nil }
        return flights.remove(at: i)
    }

    func takeLast(where pred: (Flight) -> Bool = { _ in true }) -> Flight? {
        prune()
        guard let i = flights.lastIndex(where: pred) else { return nil }
        return flights.remove(at: i)
    }

    func takeAll() -> [Flight] {
        prune()
        let out = flights
        flights.removeAll()
        return out
    }

    func cancelAll() {
        let pending = flights
        flights.removeAll()
        for f in pending { f.cancel() }
    }

    /// Waits for spawned async store tasks to reach `condition`, for at most so many turns: by the clock, a busy
    /// machine would let fewer answers through and tell another story from the same seed.
    func waitUntil(turns: Int = 250, _ condition: () -> Bool) async {
        if condition() { prune(); return }
        for _ in 0..<turns where !condition() {
            await Task.yield()
            try? await Task.sleep(for: .microseconds(100))
        }
        prune()
    }

    /// Lets spawned @MainActor tasks and `.zero` sleeps reach the next suspension point.
    func pump(rounds: Int = 4) async {
        for _ in 0..<rounds {
            await Task.yield()
            try? await Task.sleep(for: .microseconds(150))
        }
        prune()
    }

    static func json(_ value: Any, code: Int = 200) -> NetResult {
        let data = (try? JSONSerialization.data(withJSONObject: value)) ?? Data()
        return .success((data, code))
    }

    static func text(_ code: Int, _ words: String) -> NetResult {
        .success((Data((words + "\n").utf8), code))
    }

    nonisolated static func stamp(_ date: Date) -> String {
        Date.iso8601WithFraction.string(from: date)
    }
}
