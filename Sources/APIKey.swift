import Foundation
import Security

/// An optional Claude API key, for people who don't have Claude Code. It lives in the Mac's keychain
/// and is only ever sent to Anthropic.
enum APIKey {
    private static let item: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                              kSecAttrService as String: "local.perch.notch.claude-api", kSecAttrAccount as String: "key"]
    static let base = "https://api.anthropic.com"
    static var value: String? = {
        var q = item; q[kSecReturnData as String] = true
        var r: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &r) == errSecSuccess, let d = r as? Data else { return nil }
        return String(decoding: d, as: UTF8.self)
    }()

    static func request(_ path: String, key: String, base: String = base) -> URLRequest {
        var q = URLRequest(url: URL(string: base + path)!)
        q.setValue(key, forHTTPHeaderField: "x-api-key")
        q.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        q.setValue("application/json", forHTTPHeaderField: "content-type")
        return q
    }

    /// Checks the key with a free request, then saves it. Returns what went wrong, or nil.
    static func save(_ key: String) async -> String? {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard key.allSatisfy({ $0.isASCII && !$0.isWhitespace }), !key.isEmpty else { return "That doesn’t look like an API key." }
        guard let (_, r) = try? await URLSession.shared.data(for: request("/v1/models/\(Haiku.model)", key: key)) else { return "Couldn’t reach Claude. Check your connection." }
        let code = (r as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { return problem(code) }
        SecItemDelete(item as CFDictionary)
        var add = item; add[kSecValueData as String] = Data(key.utf8)
        guard SecItemAdd(add as CFDictionary, nil) == errSecSuccess else { return "Couldn’t save the key in your keychain." }
        value = key
        return nil
    }
    static func remove() { SecItemDelete(item as CFDictionary); value = nil }

    static func problem(_ code: Int) -> String {
        switch code {
        case 401: "Claude didn’t accept that API key."
        case 402: "Your Claude API account needs credit. Add some in the Claude Console."
        case 403, 404: "That API key can’t use Claude Haiku."
        case 429: "Your Claude API limit is reached. Try again later."
        default: "Claude had a problem (\(code)). Try again."
        }
    }
}
