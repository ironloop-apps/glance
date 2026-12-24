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
        guard line.hasPrefix("data: ") else { self = .other; return }
        let data = Data(line.dropFirst(6).utf8)
        if let status = try? APIClient.decoder.decode(Status.self, from: data) {
            self = .status(status, raw: data)
        } else {
            self = .unreadable
        }
    }
}
