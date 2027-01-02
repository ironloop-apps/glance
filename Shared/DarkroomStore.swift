import Foundation
import Observation

/// Photos taken one after another that look alike. The server says which is the sharpest; the person chooses.
struct PhotoSeries: Decodable, Identifiable, Equatable {
    struct Photo: Decodable, Identifiable, Equatable {
        let id: String
        /// Why it isn't suggested, "Blurred"; missing when nothing tells it from the best.
        var note: String?
        var size: Int64
        /// Left, top, right and bottom of each face, as parts of the picture.
        var faces: [[Double]]?
    }

    let id: String
    /// The clock where it was taken, written as if it were UTC.
    let taken: Date
    let photos: [Photo]
    let best: String
    let sure: Bool

    func spareSize(keeping keep: Set<String>) -> Int64 { photos.filter { !keep.contains($0.id) }.reduce(0) { $0 + $1.size } }
}

struct DarkroomState: Decodable, Equatable {
    var left: Int
    var done: Int
    var spares: Int
    var spareSize: Int64
    var series: [PhotoSeries]
}

@Observable
final class DarkroomStore {
    private(set) var state: DarkroomState?
    private(set) var unsupported = false
    private(set) var loadError: String?
    private(set) var saving = false
    var refusal: String?
    /// The last choice, to take back.
    private(set) var last: PhotoSeries?

    /// Put off in this sitting: they come again next time.
    private var later: Set<String> = []
    private var order = InOrder()
    private let server: Connection

    init(server: Connection = AppSettings.shared.connection) { self.server = server }

    var current: PhotoSeries? { waiting.first }
    /// Fetched ahead, so that the next one is there at once.
    var next: PhotoSeries? { waiting.dropFirst().first }
    private var waiting: [PhotoSeries] { state?.series.filter { !later.contains($0.id) && !$0.photos.isEmpty } ?? [] }
    var hasPutOff: Bool { !later.isEmpty }

    @MainActor
    func load() async {
        guard server.isConfigured, !saving else { return }
        let number = order.ask()
        do {
            let new = try await server.client.darkroom()
            guard !saving, order.isNews(number) else { return }
            (state, unsupported, loadError) = (new, false, nil)
        } catch {
            guard !isCancellation(error), order.isCurrent(number) else { return }
            if case APIError.server(404, _) = error { unsupported = true } else { loadError = error.localizedDescription }
        }
    }

    @MainActor
    func keep(_ ids: Set<String>, of series: PhotoSeries) async -> Bool {
        let kept = series.photos.map(\.id).filter(ids.contains)
        guard !kept.isEmpty else { return false }
        let ok = await change { try await $0.keepPhotos(kept, of: series.id) }
        if ok {
            last = series
            later.remove(series.id)
        }
        return ok
    }

    @MainActor
    func takeBack() async {
        guard let series = last else { return }
        guard await change({ try await $0.chooseAgain(series.id) }) else { return }
        last = nil
        later.remove(series.id)
        // It may be far down the server's list: shown again right away.
        if var s = state {
            s.series.removeAll { $0.id == series.id }
            s.series.insert(series, at: 0)
            state = s
        }
    }

    func putOff(_ series: PhotoSeries) { later.insert(series.id) }
    func startOver() { later = [] }

    @MainActor
    private func change(_ ask: (APIClient) async throws -> DarkroomState) async -> Bool {
        guard !saving else { return false }
        (saving, refusal) = (true, nil)
        defer { saving = false }
        let number = order.ask()
        do {
            let new = try await ask(server.client)
            if order.isNews(number) { state = new }
            return true
        } catch {
            if !isCancellation(error) { refusal = error.localizedDescription }
            return false
        }
    }

    func picture(_ id: String) async throws -> Data { try await server.client.photo(id) }

    /// Home's line.
    var line: String {
        guard let s = state else { return "" }
        if s.left == 0 { return "All looked through" }
        return s.left == 1 ? "1 series of alike photos" : "\(s.left.formatted()) series of alike photos"
    }
}

/// Where a zoomed picture is looked at: in parts of the picture, so it means the same on the next one.
struct PhotoZoom: Equatable {
    var scale = 1.0
    var x = 0.5, y = 0.5

    static let most = 6.0
    var isOn: Bool { scale > 1.01 }

    /// Never past the picture's edge.
    func held() -> PhotoZoom {
        let s = min(max(scale, 1), Self.most), half = 0.5 / s
        return PhotoZoom(scale: s, x: min(max(x, half), 1 - half), y: min(max(y, half), 1 - half))
    }

    /// The largest face, with some room around it; nil without one.
    static func face(_ faces: [[Double]]?) -> PhotoZoom? {
        let all = (faces ?? []).filter { $0.count == 4 && $0[2] > $0[0] && $0[3] > $0[1] }
        guard let f = all.max(by: { ($0[2] - $0[0]) * ($0[3] - $0[1]) < ($1[2] - $1[0]) * ($1[3] - $1[1]) }) else { return nil }
        return PhotoZoom(scale: 0.45 / max(f[2] - f[0], f[3] - f[1]), x: (f[0] + f[2]) / 2, y: (f[1] + f[3]) / 2).held()
    }
}
