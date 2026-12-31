import Foundation

/// A `mailto:` link clicked in a browser or another app (RFC 6068). Only the addresses, the subject and
/// the text are read: a web page must not be able to attach files or set other headers.
struct MailtoLink: Equatable {
	var to = "", cc = "", bcc = "", subject = "", body = ""

	init?(_ url: URL) {
		guard url.scheme?.lowercased() == "mailto", let parts = URLComponents(string: url.absoluteString) else { return nil }
		var to = [parts.path], cc: [String] = [], bcc: [String] = []
		for item in parts.queryItems ?? [] {
			let value = item.value ?? ""
			switch item.name.lowercased() {
			case "to": to.append(value)
			case "cc": cc.append(value)
			case "bcc": bcc.append(value)
			case "subject": subject = Self.line(value)
			case "body": body = value
			default: break
			}
		}
		func list(_ values: [String]) -> String { values.map(Self.line).filter { !$0.isEmpty }.joined(separator: ", ") }
		self.to = list(to); self.cc = list(cc); self.bcc = list(bcc)
	}

	/// The text as the composer's HTML.
	var bodyHTML: String {
		guard !body.isEmpty else { return "" }
		let safe = body.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
			.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
		return safe.components(separatedBy: "\n").map { "<div>\($0.isEmpty ? "<br>" : $0)</div>" }.joined()
	}

	/// One header line: line breaks in the link never reach the message's headers.
	private static func line(_ text: String) -> String {
		text.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
	}
}
