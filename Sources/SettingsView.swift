import SwiftUI

/// A name with its field beside it. `LabeledContent` moves the field to the next line
/// once what's in it is wide, as every real key is.
private struct FieldRow<Field: View>: View {
    let label: String
    @ViewBuilder let field: Field
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 4) {
                Text(label).foregroundStyle(.secondary)
                field.multilineTextAlignment(.leading)
            }
        } else {
            HStack(spacing: 16) {
                Text(label).fixedSize()
                field.multilineTextAlignment(.trailing).frame(maxWidth: .infinity)
            }
        }
    }
}

struct SettingsView: View {
    let settings: AppSettings
    /// Something typed here isn't applied yet.
    @Binding var edited: Bool
    @Environment(\.dismiss) private var dismiss

    // Typed here and applied by Done, so half an address never gets the key.
    @State private var baseURL: String
    @State private var apiKey: String
    @State private var sideloadURL: String
    @State private var sideloadKey: String

    @State private var testResult: String?
    @State private var testing = false
    @State private var notKept = false

    init(settings: AppSettings, edited: Binding<Bool>) {
        self.settings = settings
        _edited = edited
        _baseURL = State(initialValue: settings.baseURL)
        _apiKey = State(initialValue: settings.apiKey)
        _sideloadURL = State(initialValue: settings.sideloadURL)
        _sideloadKey = State(initialValue: settings.sideloadKey)
    }

    private var draft: Connection {
        Connection(baseURL: baseURL, apiKey: apiKey, sideloadURL: sideloadURL, sideloadKey: sideloadKey)
    }

    // The name stays beside the field, so a filled-in one still says what it is.
    private func address(_ name: String, _ text: Binding<String>, example: String) -> some View {
        FieldRow(label: "Address") {
            TextField(name, text: text, prompt: Text(example))
                .textContentType(.URL)
                .keyboardType(.URL)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .accessibilityIdentifier(name)
        }
    }

    private func key(_ name: String, _ text: Binding<String>) -> some View {
        FieldRow(label: "Key") {
            SecureField(name, text: text, prompt: Text("API key"))
                .accessibilityIdentifier(name)
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    address("Server address", $baseURL, example: "glance.example.com")
                    key("Server key", $apiKey)
                    Button(testing ? "Testing…" : "Test connection") {
                        Task { await test() }
                    }
                    .disabled(testing || !draft.isConfigured)
                    if let testResult {
                        Text(testResult).font(.subheadline).foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Connection")
                }

                Section {
                    address("App installs address", $sideloadURL, example: "sideload.example.com")
                    key("App installs key", $sideloadKey)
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
            .onChange(of: draft != settings.connection, initial: true) { _, changed in edited = changed }
            .onDisappear { edited = false }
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
