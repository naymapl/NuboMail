import Foundation
import MailflareCore
import Security

/// Account secrets (app passwords or device keys) live in the Keychain, keyed by the core's
/// account id. The core asks for them per request and never writes them to its database.
final class KeychainCredentialStore: CredentialStore {
	private let service = "pl.nayma.NuboMail.account"
	/// Where Mailflare PL, this app's former name, kept the same secrets.
	private let legacyService = "\(RenameMigration.oldBundleID).account"

	private func query(_ accountId: String, service: String? = nil) -> [String: Any] {
		[kSecClass as String: kSecClassGenericPassword,
		 kSecAttrService as String: service ?? self.service,
		 kSecAttrAccount as String: accountId]
	}

	func load(accountId: String) -> String? {
		if let secret = read(query(accountId)) { return secret }
		// Signed in under the old name: copy the secret over once. macOS may ask to allow access.
		guard let secret = read(query(accountId, service: legacyService)) else { return nil }
		_ = save(accountId: accountId, secret: secret)
		return secret
	}

	private func read(_ query: [String: Any]) -> String? {
		var request = query
		request[kSecReturnData as String] = true
		request[kSecMatchLimit as String] = kSecMatchLimitOne
		var item: CFTypeRef?
		guard SecItemCopyMatching(request as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
		return String(data: data, encoding: .utf8)
	}

	func save(accountId: String, secret: String) -> Bool {
		let data = Data(secret.utf8)
		let status = SecItemUpdate(query(accountId) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
		if status == errSecSuccess { return true }
		guard status == errSecItemNotFound else { return false }
		var insert = query(accountId)
		insert[kSecValueData as String] = data
		insert[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
		return SecItemAdd(insert as CFDictionary, nil) == errSecSuccess
	}

	func delete(accountId: String) {
		SecItemDelete(query(accountId) as CFDictionary)
	}
}
