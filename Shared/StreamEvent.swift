import Foundation

/// One line of the server's event stream.
enum StreamEvent {
    /// With the bytes as received, so they can be saved for the next launch.
    case status(Status, raw: Data)
    /// Anything else, pings included: the connection is alive.
    case other

    init(_ line: String) {
        guard line.hasPrefix("data: ") else { self = .other; return }
        let data = Data(line.dropFirst(6).utf8)
        self = (try? APIClient.decoder.decode(Status.self, from: data)).map { .status($0, raw: data) } ?? .other
    }
}
