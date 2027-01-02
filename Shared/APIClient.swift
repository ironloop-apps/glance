import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum APIError: LocalizedError {
    case notConfigured
    case unauthorized
    /// A status code, with the server's own words when it gave any.
    case server(Int, String? = nil)
    case transport(String, URLError.Code? = nil)
    case unreadable

    var errorDescription: String? {
        switch self {
        case .notConfigured: "No server configured"
        case .unauthorized: "API key rejected"
        case .server(_, let words?): words
        case .server(413, nil): "Too large for the server to accept."
        case .server(429, nil): "The server is busy. Try again in a moment."
        case .server(502, nil), .server(503, nil), .server(504, nil): "The server is not answering."
        case .server(let code, nil): "The server answered with an error (\(code))."
        case .transport(let message, _): message
        case .unreadable: "The server's answer wasn't understood. Glance may need an update."
        }
    }

    /// True when the answer got lost but the request may have taken effect: the connection dropped or timed out,
    /// or a gateway answered 502/503/504 with no words of its own.
    var isLostAnswer: Bool {
        switch self {
        case .transport(_, let code): code?.isLostOrTimedOut == true
        case .server(let code, nil): [502, 503, 504].contains(code)
        default: false
        }
    }

    /// True when the request could not have taken effect on the server.
    var isDefiniteRefusal: Bool {
        switch self {
        case .notConfigured, .unauthorized:
            return true
        case .server(let code, let words):
            return words != nil || ![502, 503, 504].contains(code)
        case .transport(_, let code):
            return code?.isOffline == true
        case .unreadable:
            return false
        }
    }
}

struct APIClient {
    /// Answers instead of the network, in tests.
    static var stand: ((URLRequest) async throws -> (Data, Int))?

    var baseURL: String
    var apiKey: String

    func services() async throws -> ServiceList {
        try await get("/api/v1/services")
    }

    func restart(service name: String) async throws {
        let encoded = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? name
        // a container may take its time to stop
        _ = try await send(path: "/api/v1/services/\(encoded)/restart", method: "POST", timeout: 70)
    }

    func actions() async throws -> ActionList {
        try await get("/api/v1/actions")
    }

    func run(action id: String) async throws -> Job {
        let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        let data = try await send(path: "/api/v1/actions/\(encoded)", method: "POST")
        return try Self.decode(Job.self, from: data)
    }

    func job(id: String) async throws -> Job {
        let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        return try await get("/api/v1/jobs/\(encoded)")
    }

    func recentJobs() async throws -> JobList {
        try await get("/api/v1/jobs")
    }

    func captureTargets() async throws -> CaptureTargetList {
        try await get("/api/v1/capture/targets")
    }

    /// The places that understand what is shared. A file's name is enough for that.
    func captureLook(url: String, text: String, filename: String) async throws -> [CaptureSuggestion] {
        let body = ["url": url, "text": String(text.prefix(4_000)), "filename": filename].filter { !$0.value.isEmpty }
        let data = try await send(path: "/api/v1/capture/look", method: "POST", body: try JSONEncoder().encode(body), timeout: 12)
        return try Self.decode(CaptureSuggestionList.self, from: data).suggestions
    }

    func capture(
        to target: String,
        url: String = "",
        text: String = "",
        filename: String = "",
        data: Data? = nil
    ) async throws -> CaptureResult {
        var body: [String: String] = [:]
        if !url.isEmpty { body["url"] = url }
        if !text.isEmpty { body["text"] = text }
        if let data {
            body["filename"] = filename.isEmpty ? "upload.bin" : filename
            body["data"] = data.base64EncodedString()
        }
        let encoded = target.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? target
        let encoder = JSONEncoder()
        // base64 is full of slashes, and each would take two bytes
        encoder.outputFormatting = .withoutEscapingSlashes
        let data = try await send(path: "/api/v1/capture/\(encoded)", method: "POST",
                                  // a new novel is fetched from its site first
                                  body: try encoder.encode(body), timeout: 95)
        return try Self.decode(CaptureResult.self, from: data)
    }

    // MARK: Should I buy this?

    func buyChecks() async throws -> BuyList { try await get("/api/v1/buy") }

    func startBuy(url: String, text: String, picture: Data?) async throws -> BuyCheck {
        var body = ["url": url, "text": String(text.prefix(4_000))].filter { !$0.value.isEmpty }
        if let picture {
            body["filename"] = "picture.jpg"
            body["data"] = picture.base64EncodedString()
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        let data = try await send(path: "/api/v1/buy", method: "POST", body: try encoder.encode(body), timeout: 60)
        return try Self.decode(BuyCheck.self, from: data)
    }

    func buyAgain(_ id: String) async throws -> BuyCheck {
        try Self.decode(BuyCheck.self, from: try await send(path: "/api/v1/buy/\(Self.part(id))/again", method: "POST"))
    }

    func deleteBuy(_ id: String) async throws {
        try await send(path: "/api/v1/buy/\(Self.part(id))", method: "DELETE")
    }

    func saveThings(_ text: String) async throws {
        try await send(path: "/api/v1/buy/things", method: "PUT", body: try JSONEncoder().encode(["things": text]))
    }

    private static func part(_ id: String) -> String { id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? id }

    func sideloadApps() async throws -> [SideloadApp] {
        try await get("/api/apps")
    }

    /// The app's Home Screen icon, as a picture file.
    func sideloadIcon(app id: String) async throws -> Data {
        let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        return try await send(path: "/api/apps/\(encoded)/icon", method: "GET")
    }

    func sideloadBuilds(app id: String, page: Int = 1) async throws -> [SideloadBuild] {
        let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        return try await get("/api/apps/\(encoded)/builds?page=\(page)")
    }

    /// With no selector the server follows the app's track and unpins it.
    func refreshSideload(app id: String, select: String? = nil) async throws -> SideloadJob {
        let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        var path = "/api/apps/\(encoded)/refresh"
        if let select { path += "?select=" + (select.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed.subtracting(CharacterSet(charactersIn: "+&="))) ?? select) }
        let data = try await send(path: path, method: "POST")
        return try Self.decode(SideloadJob.self, from: data)
    }

    func sideloadJob(id: String) async throws -> SideloadJob {
        let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        return try await get("/api/jobs/\(encoded)")
    }

    func watchNext() async throws -> WatchNext {
        try await get("/api/v1/watch-next")
    }

    /// Starts a regeneration on the server; it runs for minutes, so poll `watchNext()`.
    func refreshWatchNext() async throws {
        _ = try await send(path: "/api/v1/watch-next/refresh", method: "POST")
    }

    func dismissWatchNext(embyId: String? = nil, tmdbId: Int? = nil, mediaType: String? = nil) async throws {
        struct Body: Encodable {
            let embyId: String?
            let tmdbId: Int?
            let mediaType: String?
        }
        let body = try JSONEncoder().encode(Body(embyId: embyId, tmdbId: tmdbId, mediaType: mediaType))
        _ = try await send(path: "/api/v1/watch-next/dismiss", method: "POST", body: body)
    }

    /// Creates a real request; only call it from an explicit user action.
    func requestTitle(tmdbId: Int, mediaType: String) async throws -> WatchRequestResult {
        struct Body: Encodable {
            let tmdbId: Int
            let mediaType: String
        }
        let body = try JSONEncoder().encode(Body(tmdbId: tmdbId, mediaType: mediaType))
        let data = try await send(path: "/api/v1/watch-next/request", method: "POST", body: body)
        return try Self.decode(WatchRequestResult.self, from: data)
    }

    func darkroom() async throws -> DarkroomState { try await get("/api/v1/darkroom") }

    func keepPhotos(_ ids: [String], of series: String) async throws -> DarkroomState {
        try Self.decode(DarkroomState.self, from: try await send(path: "/api/v1/darkroom/series/\(Self.part(series))", method: "PUT",
                                                                 body: try JSONEncoder().encode(["keep": ids])))
    }

    func chooseAgain(_ series: String) async throws -> DarkroomState {
        try Self.decode(DarkroomState.self, from: try await send(path: "/api/v1/darkroom/series/\(Self.part(series))", method: "DELETE"))
    }

    func photo(_ id: String) async throws -> Data { try await send(path: "/api/v1/darkroom/photo/\(Self.part(id))", method: "GET") }

    /// Raw bytes of an authenticated API path, such as a library poster.
    func imageData(path: String) async throws -> Data {
        try await send(path: path, method: "GET")
    }

    func status() async throws -> Status {
        try await get("/api/v1/status")
    }

    /// The undecoded status, so the last one can be kept for the next launch.
    func statusData() async throws -> Data {
        // small and cached on the server: slow means gone, and the title should say so soon
        try await send(path: "/api/v1/status", method: "GET", timeout: 8)
    }

    func ai() async throws -> AIStatus {
        try await get("/api/v1/ai")
    }

    /// All accounts, in the order they are to be asked.
    func orderAI(_ order: [String]) async throws -> AIStatus {
        let body = try JSONEncoder().encode(["order": order])
        let data = try await send(path: "/api/v1/ai/order", method: "POST", body: body, timeout: 45)
        return try Self.decode(AIStatus.self, from: data)
    }

    func switchAccount(_ account: String, of provider: String, on: Bool) async throws -> AIStatus {
        struct Change: Encodable { let provider, account: String; let on: Bool }
        let body = try JSONEncoder().encode(Change(provider: provider, account: account, on: on))
        let data = try await send(path: "/api/v1/ai/account", method: "POST", body: body, timeout: 45)
        return try Self.decode(AIStatus.self, from: data)
    }

    func background() async throws -> BackgroundWork {
        try await get("/api/v1/ai/background")
    }

    /// One change; the answer is how things are after it.
    func changeBackground(_ change: BackgroundChange) async throws -> BackgroundWork {
        let data = try await send(path: "/api/v1/ai/background", method: "POST", body: try JSONEncoder().encode(change))
        return try Self.decode(BackgroundWork.self, from: data)
    }

    func checkup() async throws -> Checkup {
        try await get("/api/v1/checkup")
    }

    func checkupFinding(id: String) async throws -> AppFindingDetail {
        let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        return try await get("/api/v1/checkup/\(encoded)")
    }

    /// One change; the answer is how things are after it.
    func changeCheckup(_ change: CheckupChange) async throws -> Checkup {
        let data = try await send(path: "/api/v1/checkup", method: "POST", body: try JSONEncoder().encode(change))
        return try Self.decode(Checkup.self, from: data)
    }

    func bookPool() async throws -> BookPool {
        try await get("/api/v1/bookpool")
    }

    func changeBookPool(on: Bool) async throws -> BookPool {
        let data = try await send(path: "/api/v1/bookpool", method: "POST", body: try JSONEncoder().encode(["on": on]))
        return try Self.decode(BookPool.self, from: data)
    }

    func problem(kind: ProblemSubject.Kind, name: String) async throws -> ProblemDetail {
        let allowed = CharacterSet.urlQueryAllowed.subtracting(CharacterSet(charactersIn: "+&="))
        let qKind = kind.rawValue.addingPercentEncoding(withAllowedCharacters: allowed) ?? kind.rawValue
        let qName = name.addingPercentEncoding(withAllowedCharacters: allowed) ?? name
        let data = try await sendHome(path: "/api/v1/house/problem?kind=\(qKind)&name=\(qName)", method: "GET")
        return try Self.decode(ProblemDetail.self, from: data)
    }

    func homeHistory(days: Int = 7) async throws -> HomeHistory {
        let data = try await sendHome(path: "/api/v1/house/history?days=\(days)", method: "GET")
        return try Self.decode(HomeHistory.self, from: data)
    }

    func askHome(_ request: AskRequest) async throws -> AskResponse {
        let body = try JSONEncoder().encode(request)
        let data = try await sendHome(path: "/api/v1/house/ask", method: "POST", body: body, timeout: 100)
        return try Self.decode(AskResponse.self, from: data)
    }

    private func get<T: Decodable>(_ path: String) async throws -> T {
        let data = try await send(path: path, method: "GET")
        return try Self.decode(T.self, from: data)
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try decoder.decode(T.self, from: data)
        } catch is DecodingError {
            throw APIError.unreadable
        }
    }

    @discardableResult
    private func send(path: String, method: String, body: Data? = nil, timeout: TimeInterval = 30) async throws -> Data {
        let (data, code) = try await perform(path: path, method: method, body: body, timeout: timeout)
        guard (200..<300).contains(code) else { throw Self.error(for: code, body: data) }
        return data
    }

    /// Older servers answer 404 to `/api/v1/house/...` without a JSON `"error"`.
    private func sendHome(path: String, method: String, body: Data? = nil, timeout: TimeInterval = 30) async throws -> Data {
        let (data, code) = try await perform(path: path, method: method, body: body, timeout: timeout)
        if code == 404, !Self.hasJSONError(data) {
            throw APIError.server(404, nil)
        }
        guard (200..<300).contains(code) else { throw Self.error(for: code, body: data) }
        return data
    }

    static func hasJSONError(_ data: Data) -> Bool {
        struct Reason: Decodable { let error: String? }
        guard let reason = try? decoder.decode(Reason.self, from: data),
              let error = reason.error?.trimmingCharacters(in: .whitespacesAndNewlines) else {
            return false
        }
        return !error.isEmpty
    }

    /// The server explains itself in a line of text, or in JSON; a proxy in front of
    /// it answers with a web page, which says nothing to a person.
    static func error(for code: Int, body: Data) -> APIError {
        guard code != 401 else { return .unauthorized }
        struct Reason: Decodable {
            let error: String?
            let detail: String?
        }
        var words = String(decoding: body.prefix(2_000), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if let reason = try? decoder.decode(Reason.self, from: body) {
            words = reason.error ?? reason.detail ?? ""
        } else if words.hasPrefix("<") || words.hasPrefix("{") || words.count > 300 || words.hasPrefix("\(code) ") {
            words = ""
        }
        return .server(code, words.isEmpty ? nil : (words.prefix(1).uppercased() + words.dropFirst()).asSentence)
    }

    private func perform(path: String, method: String, body: Data? = nil, timeout: TimeInterval = 30) async throws -> (Data, Int) {
        guard !baseURL.isEmpty, !apiKey.isEmpty,
              let url = URL(string: baseURL.trimmedTrailingSlash + path) else {
            throw APIError.notConfigured
        }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(apiKey, forHTTPHeaderField: "X-API-Key")
        request.timeoutInterval = timeout
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        do {
            if let stand = Self.stand { return try await stand(request) }
            let (data, response) = try await URLSession.shared.data(for: request)
            return (data, (response as? HTTPURLResponse)?.statusCode ?? 200)
        } catch {
            // Preserve cancellation: wrapping it in APIError would erase the type
            // and make a restarted task look like a server failure.
            if isCancellation(error) { throw CancellationError() }
            // Tests throw APIError directly from `stand`; keep its status or URLError.Code.
            if let error = error as? APIError { throw error }
            throw APIError.transport(error.localizedDescription, (error as? URLError)?.code)
        }
    }

    static let decoder = makeDecoder()

    /// `shift` moves every date, which lets sample data stay recent.
    static func makeDecoder(shift: TimeInterval = 0) -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            if let date = Date.iso8601WithFraction.date(from: text) ?? Date.iso8601Plain.date(from: text) {
                return date.addingTimeInterval(shift)
            }
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                    debugDescription: "bad date: \(text)"))
        }
        return decoder
    }
}

extension String {
    /// Server messages come with and without a full stop.
    var asSentence: String {
        guard let last = trimmingCharacters(in: .whitespacesAndNewlines).last else { return self }
        let text = trimmingCharacters(in: .whitespacesAndNewlines)
        return ".!?".contains(last) ? text : text + "."
    }

    var trimmedTrailingSlash: String {
        hasSuffix("/") ? String(dropLast()) : self
    }
}

extension Date {
    // Go emits RFC3339 with a variable number of fractional digits.
    static let iso8601WithFraction: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    static let iso8601Plain = ISO8601DateFormatter()
}

extension URLError.Code {
    /// Errors where the request never left the device.
    var isOffline: Bool {
        switch self {
        case .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed:
            return true
        #if !os(Linux)
        case .dataNotAllowed, .internationalRoamingOff:
            return true
        #endif
        default:
            return false
        }
    }

    var isLostOrTimedOut: Bool {
        self == .networkConnectionLost || self == .timedOut
    }
}
