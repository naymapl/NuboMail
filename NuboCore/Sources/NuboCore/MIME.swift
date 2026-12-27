import Foundation

/// A parsed message: its headers, the parts that make up the body, and the attachments.
///
/// Which part is body and which is an attachment follows RFC 8621 (JMAP), 4.1.4. Attachments are
/// referred to by their place in `attachments`, so their order must not change between releases.
struct MIMEMessage {
	struct Part {
		var headers: Headers
		var type = ContentType()
		/// Still encoded, as a range of the message.
		var range: Range<Int>
	}

	let raw: [UInt8]
	private(set) var headers = Headers()
	private(set) var rootType = ContentType()
	private(set) var textBody: [Part] = []
	private(set) var htmlBody: [Part] = []
	private(set) var attachments: [Part] = []

	/// Nesting deeper than this is taken for an attack and left unparsed.
	private static let maxDepth = 40

	init(_ raw: [UInt8]) {
		self.raw = raw
		var need = Need()
		var position = 0
		headers = Headers(raw, 0..<raw.count, bodyStart: &position)
		rootType = ContentType(headers["content-type"])
		parse(headers, position..<raw.count, parent: "", isFirst: true, inAlternative: false, need: &need, depth: 0)
	}

	private struct Need { var html = true, text = true }

	private mutating func parse(_ headers: Headers, _ range: Range<Int>, parent: String, isFirst: Bool, inAlternative: Bool, need: inout Need, depth: Int) {
		var type = ContentType(headers["content-type"], default: parent == "digest" ? "message/rfc822" : "text/plain")
		if type.main == "multipart", let boundary = type.parameters["boundary"], !boundary.isEmpty, depth < Self.maxDepth,
		   let parts = split(range, boundary: Array(boundary.utf8)) {
			let alternative = type.sub == "alternative"
			let textBefore = textBody.count, htmlBefore = htmlBody.count
			// Children start from what is still needed here; what they settle stays among them.
			var inner = need
			for (index, part) in parts.enumerated() {
				var bodyStart = 0
				let partHeaders = Headers(raw, part, bodyStart: &bodyStart)
				parse(partHeaders, bodyStart..<max(bodyStart, part.upperBound), parent: type.sub, isFirst: index == 0,
					  inAlternative: inAlternative || alternative, need: &inner, depth: depth + 1)
			}
			if alternative, inner.html, inner.text {
				// Only one of the two versions was there: it stands for both.
				if textBody.count == textBefore { textBody += htmlBody[htmlBefore...] }
				else if htmlBody.count == htmlBefore { htmlBody += textBody[textBefore...] }
			}
			return
		}
		if type.main == "multipart" { type = ContentType("text/plain") }

		let part = Part(headers: headers, type: type, range: range)
		let isText = type.main == "text"
		let isPlain = isText && type.sub == "plain", isHTML = isText && type.sub == "html"
		let isMedia = ["image", "audio", "video"].contains(type.main)
		let disposition = ContentType(headers["content-disposition"], default: "").main
		let inline = (isPlain || isHTML || isMedia) && disposition != "attachment"
			&& (isFirst || (parent != "related" && (isMedia || type.parameters["name"] == nil)))

		var toHTML = false, toText = false
		if parent == "alternative" {
			toHTML = isHTML
			toText = isPlain
		} else if inline {
			if inAlternative {
				if isHTML { need.text = false }
				if isPlain { need.html = false }
			}
			toHTML = need.html
			toText = need.text
		}
		if toHTML { htmlBody.append(part) }
		if toText { textBody.append(part) }
		if isText ? (isHTML ? !toHTML : !toText) : true { attachments.append(part) }
	}

	/// The ranges of a multipart's parts, or nil when its boundary never appears.
	private func split(_ range: Range<Int>, boundary: [UInt8]) -> [Range<Int>]? {
		var parts: [Range<Int>] = []
		var start: Int?
		var line = range.lowerBound
		let dash = UInt8(ascii: "-")
		raw.withUnsafeBufferPointer { bytes in
			while line < range.upperBound {
				let newline = memchr(bytes.baseAddress! + line, 0x0A, range.upperBound - line)
				let next = newline.map { UnsafeRawPointer($0) - UnsafeRawPointer(bytes.baseAddress!) + 1 } ?? range.upperBound
				if next - line >= boundary.count + 2, bytes[line] == dash, bytes[line + 1] == dash,
				   boundary.indices.allSatisfy({ bytes[line + 2 + $0] == boundary[$0] }) {
					// Only blanks (or the closing dashes) may follow, or it is another, longer boundary.
					var rest = line + 2 + boundary.count
					let closing = rest + 1 < next && bytes[rest] == dash && bytes[rest + 1] == dash
					if closing { rest += 2 }
					if closing || bytes[rest..<next].allSatisfy({ $0 <= 0x20 }) {
						if let start {
							// The line break before a boundary belongs to the boundary.
							var end = line
							if end > start, bytes[end - 1] == 0x0A { end -= 1 }
							if end > start, bytes[end - 1] == 0x0D { end -= 1 }
							parts.append(start..<max(start, end))
						}
						if closing { start = nil; line = range.upperBound; break }
						start = next
					}
				}
				line = next
			}
		}
		// Cut short, as the head of a message fetched for a list always is.
		if let start { parts.append(min(start, range.upperBound)..<range.upperBound) }
		return parts.isEmpty ? nil : parts
	}

	// MARK: Reading parts

	func bytes(_ part: Part) -> [UInt8] {
		let body = raw[part.range]
		switch part.headers["content-transfer-encoding"]?.trimmed.lowercased() {
		case "base64": return TransferEncoding.base64(body)
		case "quoted-printable": return TransferEncoding.quotedPrintable(body)
		default: return Array(body)
		}
	}

	func text(_ part: Part) -> String {
		let bytes = bytes(part)
		var charset = part.type.parameters["charset"]
		if charset == nil, part.type.sub == "html" { charset = Self.metaCharset(bytes) }
		return Charset.decode(bytes, label: charset)
	}

	/// The character set an HTML part names in its own head.
	private static func metaCharset(_ bytes: [UInt8]) -> String? {
		let head = String(decoding: bytes.prefix(2048), as: UTF8.self).lowercased()
		guard let found = head.range(of: "charset=") else { return nil }
		let name = head[found.upperBound...].drop { $0 == "\"" || $0 == "'" }.prefix { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
		return name.isEmpty ? nil : String(name)
	}

	/// The body as HTML (not yet sanitized): every inline text part, in order.
	var html: String {
		htmlBody.filter { $0.type.main == "text" }.map { $0.type.sub == "html" ? text($0) : HTML.fromText(text($0)) }.joined(separator: "\n")
	}

	/// The start of the body as plain text, for the list.
	var plainText: String {
		guard let part = textBody.first(where: { $0.type.main == "text" }) else { return "" }
		return part.type.sub == "html" ? HTML.text(from: text(part)) : text(part)
	}

	func fileName(_ part: Part) -> String? {
		let disposition = ContentType(part.headers["content-disposition"], default: "")
		if let name = disposition.parameters["filename"] ?? part.type.parameters["name"], !name.isEmpty { return EncodedWords.decode(name) }
		// A forwarded message has no file name; its subject says more than "attachment".
		guard part.type.main == "message", part.type.sub == "rfc822" else { return nil }
		var start = 0
		let subject = Headers(Array(bytes(part).prefix(65_536)), nil, bodyStart: &start).subject
		return (subject.isEmpty ? "message" : String(subject.prefix(80))) + ".eml"
	}

	func contentID(_ part: Part) -> String? { part.headers["content-id"].map(stripBrackets).flatMap { $0.isEmpty ? nil : $0 } }
}

func stripBrackets(_ id: String) -> String { id.trimmed.trimmingCharacters(in: ["<", ">"]) }

// MARK: Headers

struct Headers {
	private var values: [String: String] = [:]

	init() {}

	/// Reads the header block at the start of `range` and sets `bodyStart` to what follows it. The
	/// first of a repeated header counts.
	init(_ raw: [UInt8], _ range: Range<Int>?, bodyStart: inout Int) {
		let range = range ?? 0..<raw.count
		var line = range.lowerBound
		var name: String?, value: [UInt8] = []
		func finish(_ values: inout [String: String]) {
			if let name, values[name] == nil { values[name] = Charset.decode(value, label: nil).trimmed }
		}
		while line < range.upperBound {
			var end = line
			while end < range.upperBound, raw[end] != 0x0A { end += 1 }
			let next = min(end + 1, range.upperBound)
			if end > line, raw[end - 1] == 0x0D { end -= 1 }
			if end == line { line = next; break }
			if raw[line] == 0x20 || raw[line] == 0x09 {
				value.append(0x20)
				value += raw[line..<end].drop { $0 == 0x20 || $0 == 0x09 }
			} else if let colon = raw[line..<end].firstIndex(of: UInt8(ascii: ":")), colon > line {
				finish(&values)
				name = String(utf8: raw[line..<colon]).trimmed.lowercased()
				value = Array(raw[(colon + 1)..<end])
			} else if name == nil, values.isEmpty, !raw[line..<end].starts(with: Array("From ".utf8)) {
				// No headers at all: everything is body.
				break
			}
			line = next
		}
		finish(&values)
		bodyStart = line
	}

	subscript(_ name: String) -> String? { values[name] }

	var subject: String { self["subject"].map(EncodedWords.decode)?.trimmed ?? "" }

	func addresses(_ name: String) -> [EmailAddress] { self[name].map(AddressParser.parse) ?? [] }

	/// The ids in a Message-ID, In-Reply-To or References header, without brackets.
	func ids(_ name: String) -> [String] {
		guard let value = self[name] else { return [] }
		var ids: [String] = [], rest = value[...]
		while let open = rest.firstIndex(of: "<"), let close = rest[open...].firstIndex(of: ">") {
			let id = rest[rest.index(after: open)..<close].filter { !$0.isWhitespace }
			if !id.isEmpty { ids.append(id) }
			rest = rest[rest.index(after: close)...]
		}
		return ids.isEmpty ? value.split(whereSeparator: \.isWhitespace).map { stripBrackets(String($0)) }.filter { $0.contains("@") } : ids
	}

	/// The Date header in Unix seconds.
	var date: Int64? { self["date"].flatMap(MailDateParser.parse) }
}

/// A Content-Type or Content-Disposition value: `main/sub; name=value; …`, names lower-cased.
struct ContentType {
	var main = ""
	var sub = ""
	var parameters: [String: String] = [:]

	init() {}

	init(_ header: String?, default fallback: String = "text/plain") {
		let value = header ?? fallback
		let pieces = Self.split(value)
		let kind = (pieces.first ?? "").trimmed.lowercased().split(separator: "/", maxSplits: 1)
		main = kind.first.map { String($0).trimmed } ?? ""
		sub = kind.count > 1 ? String(kind[1].prefix { !$0.isWhitespace }) : ""
		if header != nil, main.isEmpty, !fallback.isEmpty { self = ContentType(fallback) }

		// RFC 2231: `name*0*=UTF-8''a%20b; name*1=c`.
		var segments: [String: [(index: Int, value: String, encoded: Bool)]] = [:]
		for piece in pieces.dropFirst() {
			guard let equals = piece.firstIndex(of: "=") else { continue }
			var name = piece[..<equals].trimmed.lowercased()
			var text = piece[piece.index(after: equals)...].trimmed
			if text.hasPrefix("\"") {
				text = String(text.dropFirst())
				if text.hasSuffix("\"") { text = String(text.dropLast()) }
				if text.contains("\\") { text = Self.unescape(text) }
			}
			guard name.contains("*") else {
				if parameters[name] == nil { parameters[name] = text }
				continue
			}
			let encoded = name.hasSuffix("*")
			if encoded { name = String(name.dropLast()) }
			let parts = name.split(separator: "*", maxSplits: 1)
			segments[parts.first.map(String.init) ?? "", default: []].append((parts.count > 1 ? Int(parts[1]) ?? 0 : 0, text, encoded))
		}
		for (name, list) in segments {
			var charset: String?, bytes: [UInt8] = []
			for (index, segment) in list.sorted(by: { $0.index < $1.index }).enumerated() {
				var text = segment.value[...]
				if segment.encoded {
					if index == 0 {
						let quoted = text.split(separator: "'", maxSplits: 2, omittingEmptySubsequences: false)
						if quoted.count == 3 { charset = String(quoted[0]); text = quoted[2] }
					}
					bytes += Self.percentDecode(Array(text.utf8))
				} else {
					bytes += text.utf8
				}
			}
			parameters[name] = Charset.decode(bytes, label: charset)
		}
	}

	/// Splits at semicolons outside quotes.
	private static func split(_ value: String) -> [String] {
		var pieces: [String] = [], current = "", quoted = false, escaped = false
		for character in value {
			if escaped { escaped = false; current.append(character); continue }
			if character == "\\", quoted { escaped = true }
			if character == "\"" { quoted.toggle() }
			if character == ";", !quoted { pieces.append(current); current = ""; continue }
			current.append(character)
		}
		return pieces + [current]
	}

	private static func unescape(_ text: String) -> String {
		var out = "", escaped = false
		for character in text {
			if character == "\\", !escaped { escaped = true; continue }
			// A Windows path sent unescaped keeps its backslashes.
			if escaped, character != "\"", character != "\\" { out.append("\\") }
			out.append(character)
			escaped = false
		}
		return out
	}

	static func percentDecode(_ bytes: [UInt8]) -> [UInt8] {
		var out: [UInt8] = [], i = 0
		while i < bytes.count {
			if bytes[i] == UInt8(ascii: "%"), i + 2 < bytes.count, let high = TransferEncoding.hex(bytes[i + 1]), let low = TransferEncoding.hex(bytes[i + 2]) {
				out.append(high << 4 | low)
				i += 3
			} else {
				out.append(bytes[i])
				i += 1
			}
		}
		return out
	}
}

/// RFC 2047: `=?UTF-8?B?…?=` in headers.
enum EncodedWords {
	/// The text cut where it changes between ASCII and other characters.
	private static func runs(_ text: Substring) -> [Substring] {
		var runs: [Substring] = [], rest = text
		while let first = rest.first {
			let run = rest.prefix { $0.isASCII == first.isASCII }
			runs.append(run)
			rest = rest[run.endIndex...]
		}
		return runs
	}

	static func decode(_ text: String) -> String {
		guard text.contains("=?") else { return text }
		var out = "", rest = text[...]
		// Bytes of neighbouring words in one character set are joined before decoding: senders split
		// them in the middle of a character.
		var pending: [UInt8] = [], charset = ""
		func flush() {
			if !pending.isEmpty { out += Charset.decode(pending, label: charset) }
			pending = []
		}
		while let open = rest.range(of: "=?") {
			let before = rest[..<open.lowerBound]
			let fields = rest[open.upperBound...]
			guard let first = fields.firstIndex(of: "?"),
				  let second = fields[fields.index(after: first)...].firstIndex(of: "?"),
				  let close = fields[fields.index(after: second)...].range(of: "?=") else { break }
			let method = fields[fields.index(after: first)..<second].lowercased()
			guard method == "b" || method == "q" else {
				flush()
				out += rest[..<open.upperBound]
				rest = fields
				continue
			}
			// Blanks between two encoded words are not part of the text.
			if !(before.allSatisfy(\.isWhitespace) && !pending.isEmpty) {
				flush()
				out += before
			}
			// `=?utf-8*en?…` names the language after an asterisk.
			let name = String(fields[..<first].prefix { $0 != "*" }).lowercased()
			if name != charset { flush(); charset = name }
			let content = fields[fields.index(after: second)..<close.lowerBound]
			rest = fields[close.upperBound...]
			if method == "b" {
				pending += TransferEncoding.base64(Array(content.utf8)[...])
			} else {
				// Letters some programs forget to encode have been read already; they go in as they are.
				for run in runs(content) {
					if run.first?.isASCII == true { pending += TransferEncoding.quotedPrintable(Array(run.utf8)[...], header: true) } else { flush(); out += run }
				}
			}
		}
		flush()
		return out + rest
	}
}

enum AddressParser {
	/// `Name <a@b>, "Doe, Jan" <c@d>, e@f (Comment), Group: g@h;`
	static func parse(_ header: String) -> [EmailAddress] {
		var list: [EmailAddress] = []
		var phrase = "", address: String?, comment = ""
		var characters = Array(header)[...]

		func finish() {
			let name = EncodedWords.decode(phrase.trimmed).trimmed
			let remark = EncodedWords.decode(comment.trimmed).trimmed
			if let address {
				let email = address.filter { !$0.isWhitespace }
				if !email.isEmpty || !name.isEmpty { list.append(EmailAddress(name: name.isEmpty || name == email ? (remark.isEmpty ? nil : remark) : name, email: email)) }
			} else if name.contains("@"), !name.contains(" ") {
				list.append(EmailAddress(name: remark.isEmpty ? nil : remark, email: name))
			} else if !name.isEmpty {
				list.append(EmailAddress(name: name, email: ""))
			}
			phrase = ""; address = nil; comment = ""
		}

		while let character = characters.popFirst() {
			switch character {
			case "\"":
				while let next = characters.popFirst(), next != "\"" {
					if next == "\\", let escaped = characters.popFirst() { phrase.append(escaped) } else { phrase.append(next) }
				}
			case "(":
				var depth = 1
				while depth > 0, let next = characters.popFirst() {
					if next == "\\" { if let escaped = characters.popFirst() { comment.append(escaped) }; continue }
					if next == "(" { depth += 1 } else if next == ")" { depth -= 1 }
					if depth > 0 { comment.append(next) }
				}
			case "<":
				var inside = ""
				while let next = characters.popFirst(), next != ">" { inside.append(next) }
				address = inside
			case ",", ";": finish()
			case ":" where address == nil && !phrase.contains("@"):
				// The name of a group; its members follow.
				phrase = ""
			default: phrase.append(character)
			}
		}
		finish()
		return list
	}
}

enum MailDateParser {
	private static let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
	private static let zones = ["est": -500, "edt": -400, "cst": -600, "cdt": -500, "mst": -700, "mdt": -600, "pst": -800, "pdt": -700]

	/// `Thu, 02 Jan 2026 03:04:05 +0100` or IMAP's `02-Jan-2026 03:04:05 +0100`, in Unix seconds.
	static func parse(_ text: String) -> Int64? {
		let plain = text.prefix { $0 != "(" }
		var tokens = plain.split { $0 == " " || $0 == "\t" || $0 == "," }.map { String($0).lowercased() }
		// IMAP joins the date with dashes; take it apart without touching a "-0500" zone.
		tokens = tokens.flatMap { token in token.first?.isNumber == true && token.contains("-") ? token.split(separator: "-").map(String.init) : [token] }
		if let first = tokens.first, first.first?.isLetter == true { tokens.removeFirst() }
		guard tokens.count >= 4, let day = Int(tokens[0]), (1...31).contains(day),
			  let month = months.firstIndex(of: String(tokens[1].prefix(3))), var year = Int(tokens[2]) else { return nil }
		if year < 50 { year += 2000 } else if year < 1000 { year += 1900 }
		let clock = tokens[3].split(separator: ":").map { Int($0) ?? 0 }
		guard clock.count >= 2, clock[0] < 25, clock[1] < 61, (1900...9999).contains(year) else { return nil }
		var zone = 0
		if tokens.count > 4 {
			let name = tokens[4]
			if name.hasPrefix("+") || name.hasPrefix("-") { zone = Int(name.filter { $0 != ":" }) ?? 0 } else { zone = zones[name] ?? 0 }
		}
		let offset = (zone / 100) * 3600 + (zone % 100) * 60
		return Int64(days(year, month + 1, day)) * 86_400 + Int64(clock[0] * 3600 + clock[1] * 60 + (clock.count > 2 ? clock[2] : 0) - offset)
	}

	/// Days since 1970-01-01 of a Gregorian date.
	private static func days(_ year: Int, _ month: Int, _ day: Int) -> Int {
		let y = month <= 2 ? year - 1 : year
		let era = y / 400, yearOfEra = y - era * 400
		let dayOfYear = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
		return era * 146_097 + yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear - 719_468
	}
}
