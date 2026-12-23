import SwiftUI

@main
struct HomelabGlanceApp: App {
    init() {
        guard SampleMode.isEnabled else { return }
        APIClient.stand = { try await SampleServer.shared.answer($0) }
        // each test starts like a first launch
        for key in UserDefaults.standard.dictionaryRepresentation().keys where key.hasPrefix("pinnedActions") || key.hasPrefix("runsSeenUntil") { UserDefaults.standard.removeObject(forKey: key) }
    }

    var body: some Scene {
        WindowGroup {
            ConnectedRoot().preferredColorScheme(SampleMode.isEnabled && SampleMode.has("dark") ? .dark : nil)
        }
    }
}
