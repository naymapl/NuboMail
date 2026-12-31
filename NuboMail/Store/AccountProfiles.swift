import Foundation
import NuboCore
import Observation

/// What the Accounts settings page shows and edits per account: display name, color and signature. Mail
/// servers have no place for them, so they are kept on this Mac.
@MainActor
@Observable
final class AccountProfiles {
	static let defaultSignature = L("Sent from NuboMail", "Wysłano z NuboMail")

	private struct Entry: Codable {
		var name: String?
		var signature: String?
	}

	private var entries: [String: Entry]
	/// HTML signatures, kept on this Mac only: whether one is used instead of the text, and its code.
	struct HTMLSignature: Codable, Equatable {
		var enabled = false
		var code = ""
	}
	private var htmlSignatures: [String: HTMLSignature]
	private static let htmlKey = "accountHTMLSignatures"

	private static let defaultsKey = "accountProfiles"

	/// Each account's color by name, kept from the first time it is seen so it never moves to another account.
	private var colors: [String: String] = UserDefaults.standard.dictionary(forKey: colorsKey) as? [String: String] ?? [:]
	private static let colorsKey = "accountColors"

	init() {
		if let data = UserDefaults.standard.data(forKey: Self.defaultsKey),
		   let saved = try? JSONDecoder().decode([String: Entry].self, from: data) { entries = saved } else { entries = [:] }
		if let data = UserDefaults.standard.data(forKey: Self.htmlKey),
		   let saved = try? JSONDecoder().decode([String: HTMLSignature].self, from: data) { htmlSignatures = saved } else { htmlSignatures = [:] }
	}

	// MARK: Color

	func color(_ accountID: String) -> AccountColor { colors[accountID].flatMap(AccountColor.init) ?? AccountColor.automatic[0] }

	func setColor(_ color: AccountColor, accountID: String) {
		guard colors[accountID] != color.rawValue else { return }
		colors[accountID] = color.rawValue
		persistColors()
	}

	/// Gives every account without a color the next one no other account has.
	func assignColors(to accountIDs: [String]) {
		let missing = accountIDs.filter { colors[$0].flatMap(AccountColor.init) == nil }
		guard !missing.isEmpty else { return }
		for id in missing {
			let used = Set(colors.values)
			colors[id] = (AccountColor.automatic.first { !used.contains($0.rawValue) } ?? AccountColor.automatic[colors.count % AccountColor.automatic.count]).rawValue
		}
		persistColors()
	}

	private func persistColors() { UserDefaults.standard.set(colors, forKey: Self.colorsKey) }

	// MARK: Reading

	/// The name set on this Mac, if any.
	func localName(_ accountID: String) -> String? { entries[accountID]?.name }

	/// The signature in effect: the one set here, else the default.
	func signature(_ accountID: String) -> String { entries[accountID]?.signature ?? Self.defaultSignature }

	/// Whether a signature was set (otherwise the default applies).
	func hasSignature(_ accountID: String) -> Bool { usesHTML(accountID) || signature(accountID) != Self.defaultSignature }

	/// The HTML signature saved for an account (it may be switched off).
	func htmlSignature(_ accountID: String) -> HTMLSignature { htmlSignatures[accountID] ?? HTMLSignature() }

	/// Whether new messages get the HTML signature instead of the text one.
	func usesHTML(_ accountID: String) -> Bool {
		let saved = htmlSignature(accountID)
		return saved.enabled && !saved.code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
	}

	func saveHTML(_ accountID: String, _ value: HTMLSignature) {
		var value = value
		value.code = value.code.trimmingCharacters(in: .whitespacesAndNewlines)
		htmlSignatures[accountID] = value == HTMLSignature() ? nil : value
		if let data = try? JSONEncoder().encode(htmlSignatures) { UserDefaults.standard.set(data, forKey: Self.htmlKey) }
	}

	/// The signature as a composer block: a gap, then the HTML as written, or the text's lines.
	func signatureHTML(_ accountID: String) -> String {
		if usesHTML(accountID) {
			return "<div><br></div><div class=\"nubomail-signature\">\(htmlSignature(accountID).code)</div>"
		}
		let lines = signature(accountID).components(separatedBy: .newlines).map { Self.escape($0) }.joined(separator: "<br>")
		return "<div><br></div><div class=\"nubomail-signature\">-- <br>\(lines)</div>"
	}

	private static func escape(_ text: String) -> String {
		text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
	}

	// MARK: Saving

	func save(_ account: Account, name: String, signature: String) {
		let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
		let signature = signature.trimmingCharacters(in: .whitespacesAndNewlines)
		let entry = Entry(name: name.isEmpty ? nil : name, signature: signature.isEmpty || signature == Self.defaultSignature ? nil : signature)
		entries[account.id] = entry.name == nil && entry.signature == nil ? nil : entry
		persist()
	}

	func forget(_ accountID: String) {
		entries[accountID] = nil
		persist()
		saveHTML(accountID, HTMLSignature())
		colors[accountID] = nil
		persistColors()
	}

	private func persist() {
		if let data = try? JSONEncoder().encode(entries) { UserDefaults.standard.set(data, forKey: Self.defaultsKey) }
	}
}
