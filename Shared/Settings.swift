import Observation
import Foundation
#if canImport(Security)
import Security
#endif

/// Server address lives in defaults; the key lives in the keychain.
@Observable
final class AppSettings {
    static let shared = AppSettings()

    /// Shared with the share extension; both targets carry this app group.
    /// Read from the bundle, because signing for a device renames it.
    static let appGroup = "group." + bundleID
    /// The app's own ID, also when asked from the extension.
    static let bundleID: String = {
        let id = Bundle.main.bundleIdentifier ?? "app.ironloop.Glance"
        return id.hasSuffix(".Share") ? String(id.dropLast(6)) : id
    }()

    private static let urlKey = "baseURL"
    private static let keychainAccount = "api-key"
    private static let sideloadURLKey = "sideloadURL"
    private static let sideloadKeychainAccount = "sideload-key"

    private static var defaults: UserDefaults {
        // tests must not touch, or depend on, saved settings
        SampleMode.isEnabled ? .standard : UserDefaults(suiteName: appGroup) ?? .standard
    }

    var baseURL: String {
        didSet { if !SampleMode.isEnabled { Self.defaults.set(baseURL, forKey: Self.urlKey) } }
    }

    var apiKey: String {
        didSet { Keychain.set(apiKey, account: Self.keychainAccount) }
    }

    var isConfigured: Bool { !baseURL.isEmpty && !apiKey.isEmpty }

    /// The sideload service is a separate host with its own key.
    var sideloadURL: String {
        didSet { if !SampleMode.isEnabled { Self.defaults.set(sideloadURL, forKey: Self.sideloadURLKey) } }
    }

    var sideloadKey: String {
        didSet { Keychain.set(sideloadKey, account: Self.sideloadKeychainAccount) }
    }

    var isSideloadConfigured: Bool { !sideloadURL.isEmpty && !sideloadKey.isEmpty }

    private init() {
        if SampleMode.isEnabled {
            let connected = !SampleMode.has("setup")
            baseURL = connected ? "https://home.example.com" : ""
            apiKey = connected ? "sample" : ""
            sideloadURL = connected ? "https://apps.example.com" : ""
            sideloadKey = connected ? "sample" : ""
            return
        }
        // migrate anything written before the group existed
        let legacyURL = UserDefaults.standard.string(forKey: Self.urlKey)
        baseURL = Self.defaults.string(forKey: Self.urlKey) ?? legacyURL ?? ""
        apiKey = Keychain.get(account: Self.keychainAccount) ?? ""
        sideloadURL = Self.defaults.string(forKey: Self.sideloadURLKey) ?? ""
        sideloadKey = Keychain.get(account: Self.sideloadKeychainAccount) ?? ""

        if Self.defaults.string(forKey: Self.urlKey) == nil, let legacyURL {
            Self.defaults.set(legacyURL, forKey: Self.urlKey)
        }
    }

    // pasted text brings spaces along
    var client: APIClient { APIClient(baseURL: Self.trim(baseURL), apiKey: Self.trim(apiKey)) }
    var sideloadClient: APIClient { APIClient(baseURL: Self.trim(sideloadURL), apiKey: Self.trim(sideloadKey)) }

    private static func trim(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
}

#if canImport(Security)
enum Keychain {
    private static let service = AppSettings.bundleID
    private static let accessGroup = AppSettings.appGroup

    static func set(_ value: String, account: String) {
        guard !SampleMode.isEnabled else { return }
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        query[kSecAttrAccessGroup as String] = accessGroup
        SecItemDelete(query as CFDictionary)
        guard !value.isEmpty, let data = value.data(using: .utf8) else { return }

        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessGroup as String] = accessGroup
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }

    static func get(account: String) -> String? {
        if let shared = read(account: account, group: accessGroup) { return shared }
        // written before the app group existed: migrate it across
        guard let legacy = read(account: account, group: nil) else { return nil }
        set(legacy, account: account)
        return legacy
    }

    private static func read(account: String, group: String?) -> String? {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        if let group { query[kSecAttrAccessGroup as String] = group }

        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
#else
/// The unit tests also run on Linux, which has no keychain.
enum Keychain {
    static func set(_ value: String, account: String) {}
    static func get(account: String) -> String? { nil }
}
#endif
