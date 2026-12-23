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

    /// Pulls image, movie or generic file data out of a provider, naming it so
    /// the upload keeps a sensible extension.
    private func loadFile(from provider: NSItemProvider) async -> (name: String, data: Data)? {
        // links and plain text are "data" too, and must not be fetched and sent as a file
        let isWords = (provider.hasItemConformingToTypeIdentifier(UTType.url.identifier)
            || provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier))
            && !provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
        for type in [UTType.image, UTType.movie, UTType.pdf] + (isWords ? [] : [UTType.data]) {
            guard provider.hasItemConformingToTypeIdentifier(type.identifier) else { continue }

            if let url = try? await provider.loadItem(forTypeIdentifier: type.identifier) as? URL, url.isFileURL,
               let data = try? Data(contentsOf: url) {
                return (url.lastPathComponent, data)
            }
            if let image = try? await provider.loadItem(forTypeIdentifier: type.identifier) as? UIImage,
               let data = image.pngData() {
                return ("shared-\(Int(Date().timeIntervalSince1970)).png", data)
            }
            if let data = try? await provider.loadItem(forTypeIdentifier: type.identifier) as? Data {
                let ext = type.preferredFilenameExtension ?? "bin"
                return ("shared-\(Int(Date().timeIntervalSince1970)).\(ext)", data)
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
                    payload.filename = file.name
                    payload.data = file.data
                } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                    if let url = try? await provider.loadItem(forTypeIdentifier: UTType.url.identifier) as? URL {
                        if url.isFileURL {
                            if let data = try? Data(contentsOf: url) {
                                payload.filename = url.lastPathComponent
                                payload.data = data
                            }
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

struct CapturePayload {
    var url = ""
    var text = ""
    var filename = ""
    var data: Data?

    var hasFile: Bool { data != nil }
    var isEmpty: Bool { url.isEmpty && text.isEmpty && !hasFile }

    /// Matches the `accepts` field the API reports for each target.
    func suits(_ accepts: String) -> Bool {
        switch accepts {
        case "file": return hasFile
        case "text": return !url.isEmpty || !text.isEmpty
        default: return true
        }
    }
}
