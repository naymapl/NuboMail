import Foundation
import NuboCore

enum SidebarItem: Hashable {
	case allInboxes, vips, flagged, remindMe, allDrafts, allSent
	case allJunk, allTrash, allArchive
	/// A tab the user made, by its id (see `CustomTab`).
	case customTab(String)
	case mailbox(String)
}

extension MessageSummary: Identifiable {
	var date: Date { Date(timeIntervalSince1970: TimeInterval(receivedAt)) }
	var senderDisplay: String { fromName.isEmpty ? fromEmail : fromName }
	var sender: EmailAddress { EmailAddress(name: fromName.isEmpty ? nil : fromName, email: fromEmail) }
}

extension Mailbox: Identifiable {
	/// An inbox's label without its address: the display name from "Name <me@example.com>",
	/// or the part before the @ when there is none.
	/// The address in "Name <me@example.com>", or the whole name when there are no brackets.
	var inboxEmail: String {
		if let open = name.firstIndex(of: "<"), let close = name.lastIndex(of: ">"), open < close {
			return String(name[name.index(after: open)..<close]).trimmingCharacters(in: .whitespaces)
		}
		return name.trimmingCharacters(in: .whitespaces)
	}

	var inboxLabel: String {
		if let open = name.firstIndex(of: "<") {
			let display = name[..<open].trimmingCharacters(in: .whitespaces)
			if !display.isEmpty { return display }
		}
		let bare = name.trimmingCharacters(in: CharacterSet(charactersIn: "<> "))
		return bare.split(separator: "@", maxSplits: 1).first.map(String.init) ?? bare
	}

	/// The top-level mailbox of an address holds all of its mail; only its children hold messages directly.
	var isAccount: Bool { parentId == nil && role == nil }
}

extension Identity: Identifiable {}

extension Account: Identifiable {
	/// The server's name for the account; its address when the name is just the address.
	var shownName: String {
		displayName.contains("@") ? (displayName.split(separator: "@").first.map(String.init) ?? displayName) : displayName
	}
}

extension EmailAddress: Identifiable {
	public var id: String { email }
	var display: String { (name?.isEmpty == false ? name : nil) ?? email }
	var initials: String {
		let parts = display.split(whereSeparator: { " .@".contains($0) }).prefix(2)
		return parts.compactMap(\.first).map { String($0).uppercased() }.joined()
	}
	/// `Name <a@b>` for the To field, with a name that holds a separator in quotes.
	var formatted: String {
		guard let name, !name.isEmpty else { return email }
		guard name.contains(where: { ",;<>\"\n".contains($0) }) else { return "\(name) <\(email)>" }
		let escaped = name.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
		return "\"\(escaped)\" <\(email)>"
	}
}

extension Attachment: Identifiable {
	public var id: String { blobId }
	var displayName: String { name ?? "attachment" }
}

struct ComposeDraft: Identifiable {
	let id = UUID()
	/// The composer's heading: what kind of message this is, which the subject never changes.
	var title = L("New Message", "Nowa wiadomość")
	var identityID: String?
	var to = ""
	var cc = ""
	var bcc = ""
	var subject = ""
	/// The editable part of the message, as HTML.
	var body = ""
	/// The quoted original of a reply or forward: shown folded, and appended below the body on send.
	var quotedHTML = ""
	var inReplyTo: String?
	var references: [String] = []
	var attachments: [OutgoingAttachment] = []
	var replacesDraftID: String?
	/// The account the message is written in; nil is the account in view.
	var accountID: String?
}

extension OutgoingAttachment: Identifiable {
	public var id: String { (filePath ?? blobId ?? "") + name }
}

enum Addresses {
	/// The addresses in `a@b, Name <c@d>`; for the entries that are none, see `invalid`.
	static func parse(_ field: String) -> [EmailAddress] { split(field).compactMap(one) }

	/// The entries of a field that are not addresses.
	static func invalid(_ field: String) -> [String] { split(field).filter { !$0.isEmpty && one($0) == nil } }

	/// The entries of a field, trimmed. A separator inside a quoted name does not split it.
	static func split(_ field: String) -> [String] {
		// A quote that is never closed is just a character.
		let honorsQuotes = field.filter { $0 == "\"" }.count.isMultiple(of: 2)
		var parts = [""], quoted = false, escaped = false
		for c in field {
			if c == "\"", !escaped, honorsQuotes { quoted.toggle() }
			escaped = c == "\\" && !escaped
			if !quoted, ",;\n".contains(c) { parts.append("") } else { parts[parts.count - 1].append(c) }
		}
		return parts.map { $0.trimmingCharacters(in: .whitespaces) }
	}

	/// One entry, `a@b` or `Name <a@b>`, or nil when it is no address.
	static func one(_ entry: String) -> EmailAddress? {
		let s = entry.trimmingCharacters(in: .whitespacesAndNewlines)
		guard let lt = s.lastIndex(of: "<"), s.last == ">" else { return isAddress(s) ? EmailAddress(name: nil, email: s) : nil }
		let email = s[s.index(after: lt)...].dropLast().trimmingCharacters(in: .whitespaces)
		guard isAddress(email) else { return nil }
		var name = s[..<lt].trimmingCharacters(in: .whitespaces)
		if name.count >= 2, name.first == "\"", name.last == "\"" {
			name = String(name.dropFirst().dropLast()).replacingOccurrences(of: #"\\(.)"#, with: "$1", options: .regularExpression)
		}
		return EmailAddress(name: name.isEmpty ? nil : name, email: email)
	}

	private static func isAddress(_ s: String) -> Bool {
		s.range(of: #"^[^\s@<>,;"]+@[^\s@<>,;"]+$"#, options: .regularExpression) != nil
	}

	/// Whether `s` reads as a finished address, ending in a whole domain.
	static func isComplete(_ s: String) -> Bool { isAddress(s) && s.range(of: #"\.[^.@]{2,}$"#, options: .regularExpression) != nil }

	static func format(_ list: [EmailAddress]) -> String { list.map(\.formatted).joined(separator: ", ") }
}

func describe(_ error: Error) -> String {
	if let e = error as? CoreError {
		switch e {
		case .Auth(let m), .Network(let m), .Server(let m),
			 .Storage(let m), .NotFound(let m), .InvalidInput(let m): return m
		}
	}
	return error.localizedDescription
}


/// Dates and times in the user's own locale and clock style (12 or 24 hour), always with the time.
enum MailDate {
	/// List rows: just the time for today's mail, otherwise the date and the time.
	static func list(_ date: Date) -> String {
		if Calendar.current.isDateInToday(date) { return date.formatted(date: .omitted, time: .shortened) }
		if Calendar.current.isDate(date, equalTo: .now, toGranularity: .year) {
			return date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
		}
		return date.formatted(.dateTime.year().month(.abbreviated).day().hour().minute())
	}

	/// The reader: the full date with the time.
	static func full(_ date: Date) -> String { date.formatted(date: .abbreviated, time: .shortened) }
}

struct Toast: Identifiable, Equatable {
	let id = UUID()
	var title: String
	var detail: String
	var icon: AppIcon
	var isProgress: Bool
}
