import Foundation
import Security

/// 只存 Tailscale API Key 一项，服务名固定，别改。
enum KeychainStore {
    private static let service = "com.mi.tailscope"
    private static let account = "tailscale-api-key"

    static var apiKey: String? {
        get {
            var q = baseQuery; q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
            var out: CFTypeRef?
            guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess,
                  let d = out as? Data else { return nil }
            return String(data: d, encoding: .utf8)
        }
        set {
            SecItemDelete(baseQuery as CFDictionary)
            guard let v = newValue, !v.isEmpty, let d = v.data(using: .utf8) else { return }
            var q = baseQuery; q[kSecValueData as String] = d
            SecItemAdd(q as CFDictionary, nil)
        }
    }
    private static var baseQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }
}
