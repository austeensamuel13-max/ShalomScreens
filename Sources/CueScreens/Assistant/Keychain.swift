import Foundation
import Security

/// API keys live in the login keychain, never in the library or show.json.
enum Keychain {
    private static let service = "com.churchfront.cuescreens"

    static func get(_ account: String) -> String? {
        if let s = read(account, service: service) { return s }
        // Saved before the rename: copy it under the new name, once (the old entry stays,
        // and a key cleared later doesn't come back from it).
        let flag = "keychainMigrated." + account
        guard !UserDefaults.standard.bool(forKey: flag) else { return nil }
        UserDefaults.standard.set(true, forKey: flag)
        guard let s = Migration.oldBundleIDs.lazy.compactMap({ read(account, service: $0) }).first else { return nil }
        set(account, s)
        return s
    }

    private static func read(_ account: String, service: String) -> String? {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data, let s = String(data: data, encoding: .utf8), !s.isEmpty else { return nil }
        return s
    }

    static func set(_ account: String, _ value: String) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(base as CFDictionary)
        let v = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !v.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(v.utf8)
        SecItemAdd(add as CFDictionary, nil)
    }

    static let anthropic = "anthropic-api-key"
    static let webRemote = "web-remote-password"
    static let openAI = "openai-api-key"
    /// Merlin's pairing token (MerlinBridge), generated on this Mac.
    static let merlin = "merlin-pairing-token"
}

/// Assistant preferences that are not secrets.
enum AssistantPrefs {
    static var claudeModel: String {
        get { UserDefaults.standard.string(forKey: "claudeModel") ?? "claude-opus-5-5" }
        set { UserDefaults.standard.set(newValue, forKey: "claudeModel") }
    }
    static var effort: String {
        get { UserDefaults.standard.string(forKey: "claudeEffort") ?? "medium" }
        set { UserDefaults.standard.set(newValue, forKey: "claudeEffort") }
    }
    static var imageModel: String {
        // OpenAI retired gpt-image-1 on; a library still set to it gets the current model.
        get {
            let saved = UserDefaults.standard.string(forKey: "imageModel")?.trimmingCharacters(in: .whitespaces) ?? ""
            return saved.isEmpty || saved == "gpt-image-1" ? "gpt-image-2.6-sunburst" : saved
        }
        set { UserDefaults.standard.set(newValue, forKey: "imageModel") }
    }
}
