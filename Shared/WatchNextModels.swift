import Foundation

/// The "Watch next" shelves served by homelab-api.
struct WatchNext: Decodable {
    let generatedAt: Date?
    let model: String
    let refreshing: Bool
    let warning: String?
    let error: String?
    let library: [WatchLibraryItem]
    let discover: [WatchDiscoverItem]
}

/// A title already in the library.
struct WatchLibraryItem: Decodable, Identifiable, Hashable {
    let embyId: String
    let title: String
    let year: Int
    let type: String
    /// An API path (needs the key) for library titles.
    let poster: String
    let reason: String
    let overview: String?
    let url: String?

    var id: String { embyId }
    var isSeries: Bool { ["series", "tv", "show"].contains(type.lowercased()) }
}

/// A title the server does not have yet; it can be requested.
struct WatchDiscoverItem: Decodable, Identifiable, Hashable {
    let tmdbId: Int
    let mediaType: String
    let title: String
    let year: Int
    /// An absolute image URL.
    let poster: String
    let overview: String
    let reason: String

    var id: String { "\(mediaType)-\(tmdbId)" }
    var isSeries: Bool { mediaType == "tv" }
}

struct WatchRequestResult: Decodable {
    let status: String
    let title: String?
}
