import Foundation
import Security
import SmartPrompterCore

/// Coach settings. The API key lives in the Keychain, the rest in UserDefaults.
enum Settings {
    static let providerKey = "provider"
    static let modelKey = "model"
    static let visualKey = "visualFeedback"

    static var provider: Provider {
        Provider(rawValue: UserDefaults.standard.string(forKey: providerKey) ?? "") ?? .anthropic
    }

    static var model: String {
        let saved = UserDefaults.standard.string(forKey: modelKey) ?? ""
        return saved.isEmpty ? provider.defaultModel : saved
    }

    /// Whether the coach is sent a camera frame. On unless turned off.
    static var visualFeedback: Bool {
        UserDefaults.standard.object(forKey: visualKey) as? Bool ?? true
    }

    /// The coach for the current settings, or nil when no API key has been entered.
    static var coach: Coach? {
        let key = apiKey(for: provider)
        guard !key.isEmpty else { return nil }
        return Coach(llm: LLMClient(baseURL: provider.baseURL, apiKey: key, model: model))
    }

    static func apiKey(for provider: Provider) -> String {
        var query = keychainQuery(provider)
        query[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    static func setAPIKey(_ key: String, for provider: Provider) {
        SecItemDelete(keychainQuery(provider) as CFDictionary)
        guard !key.isEmpty else { return }
        var item = keychainQuery(provider)
        item[kSecValueData as String] = Data(key.utf8)
        SecItemAdd(item as CFDictionary, nil)
    }

    private static func keychainQuery(_ provider: Provider) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.peppernm.smartprompter.apikey",
            kSecAttrAccount as String: provider.rawValue,
        ]
    }
}
