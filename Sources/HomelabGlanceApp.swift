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
        for key in UserDefaults.standard.dictionaryRepresentation().keys where key.hasPrefix("pinnedActions") || key.hasPrefix("runsSeenUntil") || key.hasPrefix("checkupSeenUntil") { UserDefaults.standard.removeObject(forKey: key) }
    }

    var body: some Scene {
        WindowGroup {
            ConnectedRoot().preferredColorScheme(SampleMode.isEnabled && SampleMode.has("dark") ? .dark : nil)
        }
    }
}
