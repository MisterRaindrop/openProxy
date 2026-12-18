import Foundation
import OpenProxyCore
import Security

struct KeychainCredentialStore: CredentialStoring {
    private let service: String

    init(service: String = (Bundle.main.bundleIdentifier ?? "OpenProxy") + ".proxy-password") {
        self.service = service
    }

    private func query(_ key: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecUseDataProtectionKeychain as String: true,
            kSecAttrSynchronizable as String: false
        ]
    }

    func savePassword(_ password: String, forKey key: String) throws {
        var item = query(key)
        let value = [kSecValueData as String: Data(password.utf8)]
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        item.merge(value) { _, new in new }
        let status = SecItemAdd(item as CFDictionary, nil)
        if status == errSecDuplicateItem {
            try check(SecItemUpdate(query(key) as CFDictionary, value as CFDictionary))
        } else {
            try check(status)
        }
    }

    func loadPassword(forKey key: String) throws -> String? {
        var item = query(key)
        item[kSecMatchLimit as String] = kSecMatchLimitOne
        item[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(item as CFDictionary, &result)
        guard status != errSecItemNotFound else { return nil }
        try check(status)
        guard let data = result as? Data, let password = String(data: data, encoding: .utf8) else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(errSecDecode))
        }
        return password
    }

    func deletePassword(forKey key: String) throws {
        let status = SecItemDelete(query(key) as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
    }

    private func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }
}
