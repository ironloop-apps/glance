import SwiftUI

struct SettingsView: View {
    @Bindable var settings: AppSettings
    @Environment(\.dismiss) private var dismiss

    @State private var testResult: String?
    @State private var testing = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Server address", text: $settings.baseURL, prompt: Text("https://glance.example.com"))
                        .textContentType(.URL)
                        .keyboardType(.URL)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    SecureField("API key", text: $settings.apiKey)
                    Button(testing ? "Testing…" : "Test connection") {
                        Task { await test() }
                    }
                    .disabled(testing || !settings.isConfigured)
                    if let testResult {
                        Text(testResult).font(.subheadline).foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Connection")
                } footer: {
                    Text("Scheme and host only, with no trailing slash.")
                }

                Section {
                    TextField("App installs address", text: $settings.sideloadURL, prompt: Text("https://sideload.example.com"))
                        .textContentType(.URL)
                        .keyboardType(.URL)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    SecureField("App installs key", text: $settings.sideloadKey, prompt: Text("API key"))
                } header: {
                    Text("App installs")
                } footer: {
                    Text("Optional. The service that re-signs and installs apps.")
                }

                Section {
                    LabeledContent("Version", value: AppVersion.display)
                }
            }
            .onChange(of: settings.baseURL) { testResult = nil }
            .onChange(of: settings.apiKey) { testResult = nil }
            .navigationTitle("Settings")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func test() async {
        testing = true
        defer { testing = false }
        do {
            let status = try await settings.client.status()
            testResult = "Connected. \(status.services.running) of \(status.services.total) services running."
        } catch {
            testResult = error.localizedDescription
        }
    }
}
