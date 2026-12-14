import Foundation
import Security
import SmartPrompterCore

/// Where the SmartPrompter server is and how to reach it.
/// Defaults are baked into the build from .env; Settings can override them. The token lives in the Keychain.
enum Settings {
    static let serverKey = "serverURL"
    static let visualKey = "visualFeedback"
    static let captionsKey = "captions"
    static let voiceKey = "voiceControl"

    static var serverURL: String {
        let saved = UserDefaults.standard.string(forKey: serverKey) ?? ""
        return saved.isEmpty ? builtIn("SP_SERVER_URL") : saved
    }

    static var token: String {
        var query = keychainQuery
        query[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else {
            return builtIn("SP_TOKEN")
        }
        return String(decoding: data, as: UTF8.self)
    }

    static func setToken(_ token: String) {
        SecItemDelete(keychainQuery as CFDictionary)
        guard !token.isEmpty, token != builtIn("SP_TOKEN") else { return }
        var item = keychainQuery
        item[kSecValueData as String] = Data(token.utf8)
        SecItemAdd(item as CFDictionary, nil)
    }

    /// Whether the coach is sent a camera frame. On unless turned off.
    static var visualFeedback: Bool {
        UserDefaults.standard.object(forKey: visualKey) as? Bool ?? true
    }

    /// Whether the finished video has captions burned in. On unless turned off.
    static var captions: Bool {
        UserDefaults.standard.object(forKey: captionsKey) as? Bool ?? true
    }

    /// Whether "start recording", "stop recording" and "redo that" are listened for. On unless turned off.
    static var voiceControl: Bool {
        UserDefaults.standard.object(forKey: voiceKey) as? Bool ?? true
    }

    /// The coach for the current settings, or nil when no server or token is set.
    static var coach: Coach? {
        guard let url = URL(string: serverURL), url.host != nil, !token.isEmpty else { return nil }
        return Coach(server: url, token: token)
    }

    private static func builtIn(_ key: String) -> String {
        Bundle.main.object(forInfoDictionaryKey: key) as? String ?? ""
    }

    private static let keychainQuery: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "com.peppernm.smartprompter.token",
    ]
}
