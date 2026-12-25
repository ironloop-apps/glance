import Foundation

/// Reads the server's SSE stream.
struct EventStream {
    let client: APIClient

    func events() -> AsyncThrowingStream<StreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    guard !client.baseURL.isEmpty, !client.apiKey.isEmpty,
                          let url = URL(string: client.baseURL.trimmedTrailingSlash + "/api/v1/events") else {
                        throw APIError.notConfigured
                    }
                    var request = URLRequest(url: url)
                    request.setValue(client.apiKey, forHTTPHeaderField: "X-API-Key")
                    request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    // counts idle time, and the server pings every 20 seconds; without
                    // it a dead connection would look live forever
                    request.timeoutInterval = 60

                    let (bytes, response) = try await URLSession.shared.bytes(for: request)
                    if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                        throw http.statusCode == 401 ? APIError.unauthorized : APIError.server(http.statusCode)
                    }

                    var parser = StreamParser()
                    for try await line in bytes.lines {
                        continuation.yield(parser.feed(line))
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: isCancellation(error) ? CancellationError() : error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
