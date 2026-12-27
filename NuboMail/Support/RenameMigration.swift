import Foundation

/// This app was called Mailflare PL (bundle id `xyz.hieunguyen.Mailflare`) before it became NuboMail.
/// On the first launch under the new name it copies the old preferences and the mail data folder,
/// so accounts, signatures and settings carry over. The old copies are left in place as a backup.
/// Keychain sign-ins are taken over one by one in `KeychainCredentialStore.load`.
enum RenameMigration {
	static let oldBundleID = "xyz.hieunguyen.Mailflare"
	static let oldFolderName = "Mailflare"
	static let folderName = "NuboMail"
	private static let doneKey = "migratedFromMailflarePL"

	static func run() {
		let defaults = UserDefaults.standard
		guard !defaults.bool(forKey: doneKey) else { return }
		defer { defaults.set(true, forKey: doneKey) }

		let domain = oldBundleID as CFString
		if let keys = CFPreferencesCopyKeyList(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? [String] {
			for key in keys where !key.hasPrefix("NSWindow Frame") && defaults.object(forKey: key) == nil {
				if let value = CFPreferencesCopyAppValue(key as CFString, domain) { defaults.set(value, forKey: key) }
			}
		}

		let fm = FileManager.default
		guard let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return }
		let oldData = support.appendingPathComponent(oldFolderName, isDirectory: true)
		let newData = support.appendingPathComponent(folderName, isDirectory: true)
		if fm.fileExists(atPath: oldData.path), !fm.fileExists(atPath: newData.path) {
			try? fm.copyItem(at: oldData, to: newData)
		}
	}
}
