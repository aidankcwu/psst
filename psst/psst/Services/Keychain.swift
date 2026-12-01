//
//  Keychain.swift
//  psst
//

import Foundation
import Observation
import Security

// API keys live in the macOS Keychain, never in a file or in the code.
// Thread-safe, so the planner can read its key off the main actor.
nonisolated enum Keychain {
    private static let service = "io.github.aidankcwu.psst"

    static func read(_ account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data, !data.isEmpty else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    static func save(_ value: String, for account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
        guard !value.isEmpty else { return }
        var item = query
        item[kSecValueData as String] = Data(value.utf8)
        SecItemAdd(item as CFDictionary, nil)
    }
}

// One Keychain item, kept in memory and observable, so what uses it sees a change at once without
// reading the Keychain each time: Settings, and the focus pipeline deciding whether Jev can be asked.
@Observable
final class StoredSecret {
    let account: String
    private(set) var value: String?

    init(account: String, value: String?) {
        self.account = account
        self.value = value?.trimmedNonEmpty
    }

    // What the Keychain holds now.
    convenience init(account: String) {
        self.init(account: account, value: Keychain.read(account))
    }

    // Trimmed; blank removes it.
    func save(_ text: String) {
        let new = text.trimmedNonEmpty
        guard new != value else { return }
        Keychain.save(new ?? "", for: account)
        value = new
    }
}
