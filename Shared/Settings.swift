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

    /// False when the keychain refused a key: it works until the app is closed.
    private(set) var keysSaved = true

    var baseURL: String {
        didSet { if !SampleMode.isEnabled { Self.defaults.set(baseURL, forKey: Self.urlKey) } }
    }

    var apiKey: String {
        didSet { keysSaved = Keychain.set(apiKey, account: Self.keychainAccount) && keysSaved }
    }

    var isConfigured: Bool { !baseURL.isEmpty && !apiKey.isEmpty }

    /// The sideload service is a separate host with its own key.
    var sideloadURL: String {
        didSet { if !SampleMode.isEnabled { Self.defaults.set(sideloadURL, forKey: Self.sideloadURLKey) } }
    }

    var sideloadKey: String {
        didSet { keysSaved = Keychain.set(sideloadKey, account: Self.sideloadKeychainAccount) && keysSaved }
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
        // builds before 100 let the keys into device backups; saving again takes them out
        let kept = "keysStayHere"
        if !Self.defaults.bool(forKey: kept) {
            let saved = [(apiKey, Self.keychainAccount), (sideloadKey, Self.sideloadKeychainAccount)]
                .filter { !$0.0.isEmpty }.map { Keychain.set($0.0, account: $0.1) }
            if !saved.contains(false) { Self.defaults.set(true, forKey: kept) }
        }
    }

    var connection: Connection {
        Connection(baseURL: baseURL, apiKey: apiKey, sideloadURL: sideloadURL, sideloadKey: sideloadKey)
    }
    var client: APIClient { connection.client }

    /// Keeps only what changed, so an untouched key is not rewritten.
    /// False when a key could not be stored for the next launch.
    @discardableResult
    func apply(_ new: Connection) -> Bool {
        keysSaved = true
        if baseURL != new.baseURL { baseURL = new.baseURL }
        if apiKey != new.apiKey { apiKey = new.apiKey }
        if sideloadURL != new.sideloadURL { sideloadURL = new.sideloadURL }
        if sideloadKey != new.sideloadKey { sideloadKey = new.sideloadKey }
        return keysSaved
    }
}

/// One server, as it was when a screen started with it. Whatever is still under way
/// when the server is changed keeps talking to the one it began with.
struct Connection: Equatable {
    var baseURL = ""
    var apiKey = ""
    var sideloadURL = ""
    var sideloadKey = ""

    // pasted text brings spaces along
    init(baseURL: String, apiKey: String, sideloadURL: String, sideloadKey: String) {
        func trim(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
        func address(_ text: String) -> String {
            var text = trim(text)
            while text.hasSuffix("/") { text.removeLast() }
            return text.isEmpty || text.contains("://") ? text : "https://" + text
        }
        self.baseURL = address(baseURL)
        self.apiKey = trim(apiKey)
        self.sideloadURL = address(sideloadURL)
        self.sideloadKey = trim(sideloadKey)
    }

    var isConfigured: Bool { !baseURL.isEmpty && !apiKey.isEmpty }
    var isSideloadConfigured: Bool { !sideloadURL.isEmpty && !sideloadKey.isEmpty }
    var client: APIClient { APIClient(baseURL: baseURL, apiKey: apiKey) }
    var sideloadClient: APIClient { APIClient(baseURL: sideloadURL, apiKey: sideloadKey) }
}

#if canImport(Security)
enum Keychain {
    private static let service = AppSettings.bundleID
    private static let accessGroup = AppSettings.appGroup

    /// False when the keychain refused it.
    @discardableResult
    static func set(_ value: String, account: String) -> Bool {
        guard !SampleMode.isEnabled else { return true }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrAccessGroup as String: accessGroup,
        ]
        guard !value.isEmpty else {
            let gone = SecItemDelete(query as CFDictionary)
            return gone == errSecSuccess || gone == errSecItemNotFound
        }
        // changed in place, so a failure never leaves the phone without a key
        let content: [String: Any] = [
            kSecValueData as String: Data(value.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let updated = SecItemUpdate(query as CFDictionary, content as CFDictionary)
        guard updated == errSecItemNotFound else { return updated == errSecSuccess }
        return SecItemAdd(query.merging(content) { $1 } as CFDictionary, nil) == errSecSuccess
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
    @discardableResult static func set(_ value: String, account: String) -> Bool { true }
    static func get(account: String) -> String? { nil }
}
#endif
