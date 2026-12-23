import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Share sheet entry point: pulls a URL or text out of the extension context
/// and hands it to the capture API.
final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()

        let host = UIHostingController(
            rootView: ShareView(
                load: { [weak self] in await self?.extractedPayload() ?? .init() },
                done: { [weak self] in self?.finish() }
            )
        )
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.view.backgroundColor = .clear
        view.addSubview(host.view)
        host.didMove(toParent: self)
    }

    /// The server takes 32 MB, and a file grows by a third on the way there. Share
    /// sheets are also stopped far sooner than apps when they use much memory.
    private static let limit = 22 << 20

    private static func read(_ url: URL) -> SharedFile? {
        let name = url.lastPathComponent
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard size <= limit else { return .tooLarge(name) }
        return (try? Data(contentsOf: url, options: .mappedIfSafe)).map { .file(name, $0) }
    }

    private static func check(_ name: String, _ data: Data) -> SharedFile {
        data.count <= limit ? .file(name, data) : .tooLarge(name)
    }

    /// Pulls image, movie or generic file data out of a provider, naming it so
    /// the upload keeps a sensible extension.
    private func loadFile(from provider: NSItemProvider) async -> SharedFile? {
        // links and plain text are "data" too, and must not be fetched and sent as a file
        let isWords = (provider.hasItemConformingToTypeIdentifier(UTType.url.identifier)
            || provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier))
            && !provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
        for type in [UTType.image, UTType.movie, UTType.pdf] + (isWords ? [] : [UTType.data]) {
            guard provider.hasItemConformingToTypeIdentifier(type.identifier) else { continue }

            if let url = try? await provider.loadItem(forTypeIdentifier: type.identifier) as? URL, url.isFileURL,
               let file = Self.read(url) {
                return file
            }
            if let image = try? await provider.loadItem(forTypeIdentifier: type.identifier) as? UIImage,
               let data = image.pngData() {
                return Self.check("shared-\(Int(Date().timeIntervalSince1970)).png", data)
            }
            if let data = try? await provider.loadItem(forTypeIdentifier: type.identifier) as? Data {
                let ext = type.preferredFilenameExtension ?? "bin"
                return Self.check("shared-\(Int(Date().timeIntervalSince1970)).\(ext)", data)
            }
        }
        return nil
    }

    private func finish() {
        extensionContext?.completeRequest(returningItems: nil)
    }

    private func extractedPayload() async -> CapturePayload {
        var payload = CapturePayload()
        guard let items = extensionContext?.inputItems as? [NSExtensionItem] else { return payload }

        for item in items {
            if let title = item.attributedContentText?.string, !title.isEmpty, payload.text.isEmpty {
                payload.text = title
            }
            for provider in item.attachments ?? [] {
                // files first: an image attachment also advertises a file URL
                if let file = await loadFile(from: provider) {
                    payload.add(file)
                } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                    if let url = try? await provider.loadItem(forTypeIdentifier: UTType.url.identifier) as? URL {
                        if url.isFileURL {
                            if let file = Self.read(url) { payload.add(file) }
                        } else {
                            payload.url = url.absoluteString
                        }
                    }
                } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                    if let text = try? await provider.loadItem(forTypeIdentifier: UTType.plainText.identifier) as? String {
                        payload.text = text
                    }
                }
            }
        }
        return payload
    }
}
