import Foundation

/// One line of the server's event stream.
enum StreamEvent {
    /// With the bytes as received, so they can be saved for the next launch.
    case status(Status, raw: Data)
    /// Anything else, pings included: the connection is alive.
    case other
    /// A data line that could not be decoded.
    case unreadable

    init(_ line: String) {
        var parser = StreamParser()
        self = parser.feed(line)
    }
}

/// Parses SSE lines while keeping track of the current `event:` name, so
/// `data:` payloads for other named events do not break the status stream.
struct StreamParser {
    private var eventName: String?

    mutating func feed(_ line: String) -> StreamEvent {
        if line.isEmpty {
            eventName = nil
            return .other
        }
        if line.hasPrefix("event:") {
            let name = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
            eventName = name.isEmpty ? nil : name
            return .other
        }
        guard line.hasPrefix("data:") else { return .other }
        if let eventName, eventName != "status", eventName != "message" {
            return .other
        }
        let payload = line.dropFirst(5)
        let trimmed = payload.first == " " ? payload.dropFirst() : payload
        let data = Data(trimmed.utf8)
        if let status = try? APIClient.decoder.decode(Status.self, from: data) {
            return .status(status, raw: data)
        } else {
            return .unreadable
        }
    }
}
