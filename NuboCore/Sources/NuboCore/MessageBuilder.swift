import Foundation

/// Builds a message as it goes on the wire: every line short and in plain ASCII.
enum MessageBuilder {
	struct File {
		var name: String
		var mimeType: String
		var bytes: [UInt8]
	}

	static func build(from identity: Identity, _ message: OutgoingMessage, files: [File], isDraft: Bool = false, date: Date = Date()) throws -> [UInt8] {
		let sender = EmailAddress(name: identity.name, email: identity.email)
		var out = ""
		func header(_ name: String, _ value: String) { out += "\(name): \(value)\r\n" }

		// A draft may hold an address that is only half typed; it is left out.
		func recipients(_ list: [EmailAddress]) -> [EmailAddress] { isDraft ? list.filter { (try? checked($0.email)) != nil } : list }
		header("From", try addressList([sender]))
		let to = recipients(message.to), cc = recipients(message.cc), bcc = recipients(message.bcc)
		if !to.isEmpty { header("To", try addressList(to)) }
		if !cc.isEmpty { header("Cc", try addressList(cc)) }
		// Bcc recipients are only named to the server, never in a message that goes out.
		if isDraft, !bcc.isEmpty { header("Bcc", try addressList(bcc)) }
		header("Subject", encodedText(message.subject))
		header("Date", dateFormatter.string(from: date))
		header("Message-ID", "<\(UUID().uuidString.lowercased())@\(identity.email.split(separator: "@").last ?? "localhost")>")
		if let parent = message.inReplyTo, !parent.trimmed.isEmpty { header("In-Reply-To", "<\(cleanID(parent))>") }
		if !message.references.isEmpty { header("References", message.references.map { "<\(cleanID($0))>" }.joined(separator: "\r\n ")) }
		header("MIME-Version", "1.0")

		// Nothing the editor let through (pasted scripts, handlers) reaches the recipients.
		let html = HTML.sanitize(message.html)
		let alternative = boundary(), mixed = boundary()
		if !files.isEmpty {
			header("Content-Type", "multipart/mixed;\r\n boundary=\"\(mixed)\"")
			out += "\r\n--\(mixed)\r\n"
		}
		header("Content-Type", "multipart/alternative;\r\n boundary=\"\(alternative)\"")
		for (type, text) in [("plain", HTML.text(from: html)), ("html", html)] {
			out += "\r\n--\(alternative)\r\n"
			header("Content-Type", "text/\(type); charset=utf-8")
			header("Content-Transfer-Encoding", "quoted-printable")
			out += "\r\n" + quotedPrintable(text)
		}
		out += "\r\n--\(alternative)--\r\n"
		var bytes = Array(out.utf8)
		for file in files {
			var head = "\r\n--\(mixed)\r\n"
			let type = file.mimeType.wholeMatch(of: #/[A-Za-z0-9.+_-]+/[A-Za-z0-9.+_-]+/#) == nil ? "application/octet-stream" : file.mimeType
			head += "Content-Type: \(type)\(parameter("name", file.name))\r\nContent-Transfer-Encoding: base64\r\n"
			head += "Content-Disposition: attachment\(parameter("filename", file.name))\r\n\r\n"
			bytes += head.utf8
			bytes += Data(file.bytes).base64EncodedData(options: [.lineLength76Characters, .endLineWithCarriageReturn, .endLineWithLineFeed])
		}
		if !files.isEmpty { bytes += "\r\n--\(mixed)--\r\n".utf8 }
		return bytes
	}

	private static let dateFormatter: DateFormatter = {
		let formatter = DateFormatter()
		formatter.locale = Locale(identifier: "en_US_POSIX")
		formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
		return formatter
	}()

	private static func boundary() -> String { "nubo-" + UUID().uuidString.lowercased() }
	private static func cleanID(_ id: String) -> String { stripBrackets(id).filter { $0.isASCII && !$0.isWhitespace && $0 != "<" && $0 != ">" } }

	/// An address safe to put in a header and in an SMTP command.
	static func checked(_ email: String) throws -> String {
		let email = email.trimmed
		let parts = email.split(separator: "@", omittingEmptySubsequences: false)
		guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty,
			  email.unicodeScalars.allSatisfy({ $0.value > 0x20 && $0.value < 0x7F && !"<>()[],;:\\\"".unicodeScalars.contains($0) }) else {
			throw CoreError.InvalidInput(message: t("\"\(email)\" is not a valid email address", "„\(email)” nie jest poprawnym adresem e-mail"))
		}
		return email
	}

	private static func addressList(_ list: [EmailAddress]) throws -> String {
		try list.map { address in
			let email = try checked(address.email), name = (address.name ?? "").trimmed
			guard !name.isEmpty else { return email }
			if name.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value < 0x7F }), !name.contains("=?") {
				let quoted = name.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
				return "\"\(quoted)\" <\(email)>"
			}
			return "\(encodedText(name)) <\(email)>"
		}.joined(separator: ",\r\n ")
	}

	/// Header text: as it is when it is short ASCII, otherwise as encoded words (RFC 2047).
	static func encodedText(_ text: String) -> String {
		let text = text.replacingOccurrences(of: "\r\n", with: " ").map { $0.isNewline || $0 == "\0" ? " " : $0 }
		if text.count < 60, text.allSatisfy({ $0.isASCII }), !String(text).contains("=?") { return String(text) }
		var words: [String] = [], current = ""
		// 39 bytes make 52 base64 characters, which keeps the line under 78 with the name of the header.
		for character in text {
			if current.utf8.count + String(character).utf8.count > 39 { words.append(current); current = "" }
			current.append(character)
		}
		words.append(current)
		return words.map { "=?utf-8?B?\(Data($0.utf8).base64EncodedString())?=" }.joined(separator: "\r\n ")
	}

	/// A file name parameter: quoted when ASCII, otherwise both ways mail programs understand.
	private static func parameter(_ name: String, _ value: String) -> String {
		let value = String(value.map { $0.isNewline || $0 == "\"" || $0 == "\\" || $0 == "\0" ? "_" : $0 }.prefix(200))
		if value.allSatisfy(\.isASCII) { return ";\r\n \(name)=\"\(value)\"" }
		var allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
		allowed.insert(charactersIn: "-._~")
		let encoded = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "file"
		guard name == "filename" else { return ";\r\n \(name)=\"\(encodedText(value))\"" }
		return ";\r\n \(name)*=utf-8''\(encoded)"
	}

	static func quotedPrintable(_ text: String) -> String {
		let hex = Array("0123456789ABCDEF".utf8)
		var out: [UInt8] = [], column = 0
		let bytes = Array(text.replacingOccurrences(of: "\r\n", with: "\n").utf8)
		out.reserveCapacity(bytes.count + bytes.count / 8)
		for (index, byte) in bytes.enumerated() {
			if byte == 0x0A { out += [0x0D, 0x0A]; column = 0; continue }
			let endsLine = index + 1 == bytes.count || bytes[index + 1] == 0x0A
			let plain = byte > 0x20 && byte < 0x7F && byte != UInt8(ascii: "=") || (byte == 0x20 || byte == 0x09) && !endsLine
			let width = plain ? 1 : 3
			if column + width > 75 { out += [UInt8(ascii: "="), 0x0D, 0x0A]; column = 0 }
			if plain { out.append(byte) } else { out += [UInt8(ascii: "="), hex[Int(byte >> 4)], hex[Int(byte & 15)]] }
			column += width
		}
		return String(utf8: out)
	}
}
