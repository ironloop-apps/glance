import SwiftUI

struct SettingsView: View {
    let settings: AppSettings
    @Environment(\.dismiss) private var dismiss

    // Typed here and applied by Done, so half an address never gets the key.
    @State private var baseURL: String
    @State private var apiKey: String
    @State private var sideloadURL: String
    @State private var sideloadKey: String

    @State private var testResult: String?
    @State private var testing = false
    @State private var notKept = false

    init(settings: AppSettings) {
        self.settings = settings
        _baseURL = State(initialValue: settings.baseURL)
        _apiKey = State(initialValue: settings.apiKey)
        _sideloadURL = State(initialValue: settings.sideloadURL)
        _sideloadKey = State(initialValue: settings.sideloadKey)
    }

    private var draft: Connection {
        Connection(baseURL: baseURL, apiKey: apiKey, sideloadURL: sideloadURL, sideloadKey: sideloadKey)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Server address", text: $baseURL, prompt: Text("https://glance.example.com"))
                        .textContentType(.URL)
                        .keyboardType(.URL)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    SecureField("API key", text: $apiKey)
                    Button(testing ? "Testing…" : "Test connection") {
                        Task { await test() }
                    }
                    .disabled(testing || !draft.isConfigured)
                    if let testResult {
                        Text(testResult).font(.subheadline).foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Connection")
                } footer: {
                    Text("For example glance.example.com.")
                }

                Section {
                    TextField("App installs address", text: $sideloadURL, prompt: Text("https://sideload.example.com"))
                        .textContentType(.URL)
                        .keyboardType(.URL)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    SecureField("App installs key", text: $sideloadKey, prompt: Text("API key"))
                } header: {
                    Text("App installs")
                } footer: {
                    Text("Optional. The service that re-signs and installs apps.")
                }

                Section {
                    LabeledContent("Version", value: AppVersion.display)
                }
            }
            .onChange(of: baseURL) { testResult = nil }
            .onChange(of: apiKey) { testResult = nil }
            // a swipe would drop what was typed without a word
            .interactiveDismissDisabled(draft != settings.connection)
            .alert("The key wasn't kept", isPresented: $notKept) {
                Button("OK", role: .cancel) { dismiss() }
            } message: {
                Text("It works until Glance is closed. Your device refused to store it, so you'll have to type it again.")
            }
            .navigationTitle("Settings")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        if settings.apply(draft) { dismiss() } else { notKept = true }
                    }
                }
            }
        }
    }

    private func test() async {
        testing = true
        defer { testing = false }
        let tested = draft
        let result: String
        do {
            let status = try await tested.client.status()
            result = "Connected. \(status.services.running) of \(status.services.total) services running."
        } catch {
            result = error.localizedDescription
        }
        // changed meanwhile: the answer is about another address
        if draft == tested { testResult = result }
    }
}
