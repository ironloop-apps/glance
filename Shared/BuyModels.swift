import Foundation
#if canImport(ImageIO)
import ImageIO
import UniformTypeIdentifiers
#endif

/// One "Should I buy this?": what was asked, and the answer once it is there.
struct BuyCheck: Decodable, Identifiable, Equatable {
    enum State: String, Decodable { case working, done, failed }

    let id: String
    let at: Date
    let state: State
    let title: String
    let link: String?
    let photo: Bool?
    let error: String?
    let answer: BuyAnswer?

    var page: URL? { link.flatMap(URL.web) }
}

struct BuyAnswer: Decodable, Equatable {
    enum Verdict: String { case buy, wait, skip, unsure }
    enum Level: String { case low, normal, high, unknown }

    struct Price: Decodable, Equatable {
        let now: String?
        let usual: String?
        let lowest: String?
        let level: String?
        let note: String?
    }

    struct Other: Decodable, Equatable {
        let name: String
        let price: String?
        let why: String?
    }

    struct Source: Decodable, Equatable {
        let title: String
        let url: String

        var page: URL? { URL.web(url) }
        var site: String {
            let host = page?.host() ?? ""
            return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        }
    }

    let product: String
    let headline: String
    let price: Price
    let good: [String]?
    let complaints: [String]?
    let fit: String?
    let others: [Other]?
    let unknown: String?
    let sources: [Source]?
    private let verdict: String

    var advice: Verdict { Verdict(rawValue: verdict) ?? .unsure }
    var level: Level { price.level.flatMap(Level.init) ?? .unknown }
}

struct BuyList: Decodable {
    let checks: [BuyCheck]
    let things: String
}

extension URL {
    /// Only web pages: what strangers wrote must not open another app.
    static func web(_ text: String) -> URL? {
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme), url.host() != nil else { return nil }
        return url
    }
}

enum Picture {
    /// Any picture as a JPEG that is still easy to read, without unpacking it whole: the share sheet has little memory.
    static func small(_ data: Data, side: Int = 2_000) -> Data? {
        #if canImport(ImageIO)
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: side,
              ] as CFDictionary) else { return nil }
        let out = NSMutableData()
        // nothing of the original goes along: no place, no camera
        guard let to = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(to, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        return CGImageDestinationFinalize(to) ? out as Data : nil
        #else
        return nil // only the logic tests run where there are no pictures
        #endif
    }
}
