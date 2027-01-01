import SwiftUI

@main
struct HomelabGlanceApp: App {
    init() {
        guard SampleMode.isEnabled else { return }
        // On CI the test tool logs from inside the app to a slowly drained terminal, and the main
        // thread stands still for as long as the write is blocked. Log to a file instead.
        let log = NSTemporaryDirectory() + "glance-uitest.log"
        freopen(log, "a", stderr)
        freopen(log, "a", stdout)
        APIClient.stand = { try await SampleServer.shared.answer($0) }
        // each test starts like a first launch
        for key in UserDefaults.standard.dictionaryRepresentation().keys where key.hasPrefix("pinnedActions") || key.hasPrefix("runsSeenUntil") || key.hasPrefix("checkupSeen") { UserDefaults.standard.removeObject(forKey: key) }
    }

    var body: some Scene {
        WindowGroup {
            ConnectedRoot().preferredColorScheme(SampleMode.isEnabled && SampleMode.has("dark") ? .dark : nil)
                .modifier(SampleShare())
        }
    }
}

/// The share sheet over the app, for the tests: what was shared is one of the made-up things.
private struct SampleShare: ViewModifier {
    @State private var shared = SampleMode.isEnabled ? CapturePayload.sample : nil

    func body(content: Content) -> some View {
        content.sheet(isPresented: Binding { shared != nil } set: { if !$0 { shared = nil } }) {
            if let shared {
                ShareView(load: { shared }, done: { self.shared = nil })
                    .preferredColorScheme(SampleMode.has("dark") ? .dark : nil)
            }
        }
    }
}

private extension CapturePayload {
    static var sample: CapturePayload? {
        var made = CapturePayload()
        if SampleMode.has("share-novel") {
            made.url = "https://www.royalroad.com/fiction/1/the-lamp-at-the-end-of-the-very-long-harbour-road"
        } else if SampleMode.has("share-film") {
            made.url = "https://www.imdb.com/title/tt0000012/"
        } else if SampleMode.has("share-book") {
            made.add(.file("The Long Harbour.epub", Data(count: 700_000)))
        } else if SampleMode.has("share-shop") {
            made.url = "https://www.amazon.in/a-drive/dp/B000000000"
            made.text = "Harbour 4 TB portable hard disk"
        } else if SampleMode.has("share-page") {
            made.url = "https://example.com/an-article"
        } else {
            return nil
        }
        return made
    }
}
