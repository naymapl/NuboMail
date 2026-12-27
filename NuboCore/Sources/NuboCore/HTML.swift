import Foundation

/// Message HTML: made safe for display, turned into text, and made from text.
enum HTML {
	static func escape(_ text: String) -> String {
		text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
			.replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
	}

	static func fromText(_ text: String) -> String {
		"<div style=\"white-space: pre-wrap; word-wrap: break-word\">\(escape(text))</div>"
	}

	/// Whether showing sanitized `html` would load anything over the network.
	static func hasRemoteContent(_ html: String) -> Bool {
		let lower = html.lowercased()
		return ["src=\"http", "src=\"//", "url(http", "url('http", "url(\"http", "url(&quot;http", "url(//", "url('//", "background=\"http", "background=\"//", "@import"]
			.contains { lower.contains($0) }
	}

	// MARK: Sanitizing

	private static let allowedTags: Set<String> = Set("""
		a abbr acronym area article aside b bdi bdo big blockquote br caption center cite code col colgroup data dd del details dfn div dl dt em \
		figcaption figure font footer h1 h2 h3 h4 h5 h6 header hgroup hr i img ins kbd li map mark nav ol p pre q rp rt rtc ruby s samp section \
		small span strike strong style sub summary sup table tbody td tfoot th thead time tr tt u ul var wbr
		""".split(separator: " ").map(String.init))
	private static let allowedAttributes: Set<String> = Set("""
		style class align valign width height bgcolor color border cellpadding cellspacing dir face size background lang title
		""".split(separator: " ").map(String.init))
	private static let tagAttributes: [String: Set<String>] = [
		"a": ["href", "hreflang"], "img": ["src", "alt"], "ol": ["start", "type"], "ul": ["type"], "li": ["value"],
		"td": ["colspan", "rowspan", "nowrap", "headers"], "th": ["colspan", "rowspan", "nowrap", "headers", "scope"],
		"col": ["span"], "colgroup": ["span"], "table": ["summary"], "blockquote": ["cite", "type"], "q": ["cite"],
		"del": ["cite", "datetime"], "ins": ["cite", "datetime"], "time": ["datetime"], "hr": ["noshade"],
	]
	private static let addressAttributes: Set<String> = ["href", "src", "cite", "background"]
	private static let schemes: Set<String> = ["http", "https", "mailto", "tel", "cid", "data"]
	private static let voidTags: Set<String> = ["area", "br", "col", "hr", "img", "wbr"]
	/// Elements whose content is not markup. `style` is the one whose content is kept.
	private static let rawTextTags: Set<String> = ["script", "style", "title", "textarea", "xmp", "iframe", "noembed", "noframes"]
	/// Elements the browser closes by itself; closing them again would add empty ones.
	private static let impliedEnd: Set<String> = ["p", "li", "dt", "dd", "tr", "td", "th", "thead", "tbody", "tfoot", "colgroup", "caption", "rp", "rt", "rtc"]
	private static let formatting: Set<String> = ["a", "b", "big", "code", "em", "font", "i", "s", "small", "strike", "strong", "tt", "u"]
	private static let tableScope: Set<String> = ["table", "td", "th", "caption"]
	private static let tableTags: Set<String> = ["table", "thead", "tbody", "tfoot", "tr", "td", "th", "caption", "colgroup"]

	/// Keeps layout (tables, inline styles, `<style>` blocks) and drops everything that acts: scripts,
	/// event handlers, forms, frames, and addresses that are not plain links or pictures. Only listed
	/// elements and attributes pass, and all of them are written out anew.
	///
	/// The result is safe to put inside another document: it never closes an element it did not open,
	/// and leaves nothing open that would reach past its end.
	static func sanitize(_ html: String) -> String {
		var scanner = Scanner(Array(html.utf8))
		var out: [UInt8] = []
		out.reserveCapacity(scanner.bytes.count)
		var open: [String] = []

		while let token = scanner.next() {
			switch token {
			case .text(let range):
				for byte in scanner.bytes[range] {
					switch byte {
					case UInt8(ascii: "<"): out += "&lt;".utf8
					case UInt8(ascii: ">"): out += "&gt;".utf8
					case 0: break
					default: out.append(byte)
					}
				}
			case .start(let name, let attributes):
				if rawTextTags.contains(name) {
					let content = scanner.rawText(until: name)
					if name == "style" {
						out += "<style>".utf8
						// Nothing in here can end the element early: the scanner stopped at the first `</style`.
						out += scanner.bytes[content].filter { $0 != 0 }
						out += "</style>".utf8
					}
					continue
				}
				guard allowedTags.contains(name) else { continue }
				out += "<\(name)".utf8
				write(attributes, of: name, to: &out)
				if name == "a" { out += " rel=\"noopener noreferrer\"".utf8 }
				out.append(UInt8(ascii: ">"))
				if !voidTags.contains(name) { open.append(name) }
			case .end(let name):
				guard allowedTags.contains(name) else { continue }
				if name == "br" { out += "<br>".utf8; continue }
				guard !voidTags.contains(name) else { continue }
				// Look for what it closes, without leaving the table cell it is in.
				var found: Int?
				for index in open.indices.reversed() {
					if open[index] == name { found = index; break }
					if tableScope.contains(open[index]), !tableTags.contains(name) || open[index] == "table" { break }
				}
				guard let found else {
					if name == "p" { out += "<p></p>".utf8 }
					continue
				}
				if formatting.contains(name) {
					open.remove(at: found)
				} else {
					// Formatting left open inside carries on after the element, as browsers do it.
					let carried = open[(found + 1)...].filter(formatting.contains)
					open.removeSubrange(found...)
					open += carried
				}
				out += "</\(name)>".utf8
			}
		}
		for name in open.reversed() where !impliedEnd.contains(name) { out += "</\(name)>".utf8 }
		return String(utf8: out)
	}

	private static func write(_ attributes: [(name: String, value: ArraySlice<UInt8>)], of tag: String, to out: inout [UInt8]) {
		var seen: Set<String> = []
		for (name, value) in attributes {
			guard allowedAttributes.contains(name) || tagAttributes[tag]?.contains(name) == true, seen.insert(name).inserted else { continue }
			if addressAttributes.contains(name), !isSafeAddress(String(utf8: value), isLink: name == "href") { continue }
			out += " \(name)=\"".utf8
			for byte in value {
				switch byte {
				case UInt8(ascii: "\""): out += "&quot;".utf8
				case UInt8(ascii: "<"): out += "&lt;".utf8
				case UInt8(ascii: ">"): out += "&gt;".utf8
				case 0: break
				default: out.append(byte)
				}
			}
			out.append(UInt8(ascii: "\""))
		}
	}

	/// Whether an address uses one of the allowed schemes, or none. `data:` may be shown, not opened.
	private static func isSafeAddress(_ value: String, isLink: Bool) -> Bool {
		// Browsers ignore blanks and control characters in a scheme, so they are ignored here too.
		let address = decodeEntities(value).unicodeScalars.filter { $0.value > 0x20 && $0.value != 0x7F }
		var scheme = ""
		for scalar in address {
			if scalar == ":" { return schemes.contains(scheme.lowercased()) && !(isLink && scheme.lowercased() == "data") }
			if scalar == "/" || scalar == "?" || scalar == "#" { return true }
			// An entity unknown here might be a colon to the browser.
			if scalar == "&" || scalar == ";" { return false }
			scheme.unicodeScalars.append(scalar)
		}
		return true
	}

	// MARK: Text

	/// A readable text version of an HTML body.
	static func text(from html: String) -> String {
		var scanner = Scanner(Array(html.utf8))
		var out: [UInt8] = []
		out.reserveCapacity(scanner.bytes.count / 2)
		let newline = UInt8(ascii: "\n")
		func breakLine() { if let last = out.last, last != newline { out.append(newline) } }
		while let token = scanner.next() {
			switch token {
			case .text(let range): out += scanner.bytes[range]
			case .start(let name, _):
				switch name {
				case _ where rawTextTags.contains(name): _ = scanner.rawText(until: name)
				case "br": out.append(newline)
				case "li": breakLine(); out += "• ".utf8
				case "p", "div", "tr", "h1", "h2", "h3", "h4", "h5", "h6", "table", "ul", "ol", "blockquote": breakLine()
				default: break
				}
			case .end(let name):
				switch name {
				case "p", "div", "tr", "li", "h1", "h2", "h3", "h4", "h5", "h6", "table", "ul", "ol", "blockquote": breakLine()
				case "td", "th": out.append(UInt8(ascii: "\t"))
				default: break
				}
			}
		}
		// Runs of blank lines become one.
		var result = "", blank = false
		for line in decodeEntities(String(utf8: out)).split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
			let line = line.trimmed
			if line.isEmpty {
				if blank { continue }
				blank = true
			} else {
				blank = false
			}
			result += line + "\n"
		}
		return result.trimmed
	}

	/// The named characters mail uses. Pairs of a name and the character it stands for.
	private static let entities: [Substring: Character] = {
		let table = """
			amp & lt < gt > quot " apos ' colon : semi ; sol / num # quest ? excl ! comma , period . lpar ( rpar ) equals = commat @ lowbar _ hyphen ‐ ndash – mdash — \
			lsquo ‘ rsquo ’ sbquo ‚ ldquo “ rdquo ” bdquo „ laquo « raquo » lsaquo ‹ rsaquo › hellip … bull • middot · trade ™ copy © reg ® euro € pound £ yen ¥ cent ¢ \
			sect § para ¶ deg ° plusmn ± times × divide ÷ frac12 ½ frac14 ¼ frac34 ¾ sup1 ¹ sup2 ² sup3 ³ micro µ ordf ª ordm º not ¬ macr ¯ acute ´ cedil ¸ uml ¨ curren ¤ \
			brvbar ¦ iexcl ¡ iquest ¿ dagger † Dagger ‡ permil ‰ larr ← uarr ↑ rarr → darr ↓ harr ↔ minus − ne ≠ le ≤ ge ≥ infin ∞ asymp ≈ check ✓ hearts ♥ star ☆ \
			Agrave À Aacute Á Acirc Â Atilde Ã Auml Ä Aring Å AElig Æ Ccedil Ç Egrave È Eacute É Ecirc Ê Euml Ë Igrave Ì Iacute Í Icirc Î Iuml Ï ETH Ð Ntilde Ñ \
			Ograve Ò Oacute Ó Ocirc Ô Otilde Õ Ouml Ö Oslash Ø Ugrave Ù Uacute Ú Ucirc Û Uuml Ü Yacute Ý THORN Þ szlig ß agrave à aacute á acirc â atilde ã auml ä \
			aring å aelig æ ccedil ç egrave è eacute é ecirc ê euml ë igrave ì iacute í icirc î iuml ï eth ð ntilde ñ ograve ò oacute ó ocirc ô otilde õ ouml ö \
			oslash ø ugrave ù uacute ú ucirc û uuml ü yacute ý thorn þ yuml ÿ OElig Œ oelig œ Scaron Š scaron š Zcaron Ž zcaron ž Ccaron Č ccaron č \
			Aogon Ą aogon ą Cacute Ć cacute ć Eogon Ę eogon ę Lstrok Ł lstrok ł Nacute Ń nacute ń Sacute Ś sacute ś Zacute Ź zacute ź Zdot Ż zdot ż
			"""
		let words = table.split(separator: " ")
		var map: [Substring: Character] = ["nbsp": " ", "ensp": " ", "emsp": " ", "thinsp": " ", "Tab": "\t", "NewLine": "\n",
										   "shy": "\u{AD}", "zwnj": "\u{200C}", "zwj": "\u{200D}", "zwsp": "\u{200B}"]
		for index in stride(from: 0, to: words.count - 1, by: 2) { map[words[index]] = words[index + 1].first }
		return map
	}()

	static func decodeEntities(_ text: String) -> String {
		guard text.utf8.contains(UInt8(ascii: "&")) else { return text }
		var out = "", rest = text[...]
		while let start = rest.firstIndex(of: "&") {
			out += rest[..<start]
			rest = rest[rest.index(after: start)...]
			let name = rest.prefix(32).prefix { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "#") }
			let ended = name.endIndex < rest.endIndex && rest[name.endIndex] == ";"
			var decoded: Character?
			if name.hasPrefix("#") {
				let digits = name.dropFirst()
				let hex = digits.first == "x" || digits.first == "X"
				// Numbers need no semicolon.
				if let code = hex ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits), let scalar = UnicodeScalar(code), code != 0 {
					decoded = code == 160 ? " " : Character(scalar)
				}
			} else if ended {
				decoded = entities[name]
			}
			guard let decoded else { out.append("&"); continue }
			out.append(decoded)
			rest = rest[(ended ? rest.index(after: name.endIndex) : name.endIndex)...]
		}
		return out + rest
	}

	// MARK: Scanning

	private enum Token {
		case text(Range<Int>)
		case start(String, [(name: String, value: ArraySlice<UInt8>)])
		case end(String)
	}

	/// Splits HTML into tags and text the way browsers do it (the HTML standard's tokenizer, without
	/// the parts that do not matter here). Comments, doctypes and processing instructions are skipped.
	private struct Scanner {
		let bytes: [UInt8]
		private var position = 0

		init(_ bytes: [UInt8]) { self.bytes = bytes }

		private static func isLetter(_ byte: UInt8) -> Bool { (byte | 0x20) >= 0x61 && (byte | 0x20) <= 0x7A }
		private static func isSpace(_ byte: UInt8) -> Bool { byte == 0x20 || byte == 0x0A || byte == 0x09 || byte == 0x0C || byte == 0x0D }

		mutating func next() -> Token? {
			while position < bytes.count {
				guard bytes[position] == UInt8(ascii: "<") else {
					let start = position
					position = bytes[start...].firstIndex(of: UInt8(ascii: "<")) ?? bytes.count
					return .text(start..<position)
				}
				guard position + 1 < bytes.count else { position += 1; return .text((position - 1)..<position) }
				let following = bytes[position + 1]
				if Self.isLetter(following) {
					position += 1
					if let tag = tag() { return .start(tag.0, tag.1) }
				} else if following == UInt8(ascii: "/") {
					if position + 2 < bytes.count, Self.isLetter(bytes[position + 2]) {
						position += 2
						if let tag = tag() { return .end(tag.0) }
					} else {
						skip(past: UInt8(ascii: ">"))
					}
				} else if following == UInt8(ascii: "!") {
					if bytes[position...].starts(with: Array("<!--".utf8)) { skipComment() } else { skip(past: UInt8(ascii: ">")) }
				} else if following == UInt8(ascii: "?") {
					skip(past: UInt8(ascii: ">"))
				} else {
					position += 1
					return .text((position - 1)..<position)
				}
			}
			return nil
		}

		private mutating func skip(past byte: UInt8) {
			position = bytes[position...].firstIndex(of: byte).map { $0 + 1 } ?? bytes.count
		}

		private mutating func skipComment() {
			// `<!-->` and `<!--->` are complete comments.
			var at = position + 4
			let close = UInt8(ascii: ">"), dash = UInt8(ascii: "-")
			if at < bytes.count, bytes[at] == close { position = at + 1; return }
			if at + 1 < bytes.count, bytes[at] == dash, bytes[at + 1] == close { position = at + 2; return }
			while at < bytes.count {
				if bytes[at] == close, bytes[at - 1] == dash, bytes[at - 2] == dash, at - 2 >= position + 4 { position = at + 1; return }
				if bytes[at] == close, bytes[at - 1] == UInt8(ascii: "!"), bytes[at - 2] == dash, bytes[at - 3] == dash, at - 3 >= position + 4 { position = at + 1; return }
				at += 1
			}
			position = bytes.count
		}

		/// The tag at `position` (just past `<` or `</`), or nil when the text ends inside it.
		private mutating func tag() -> (String, [(name: String, value: ArraySlice<UInt8>)])? {
			let slash = UInt8(ascii: "/"), close = UInt8(ascii: ">"), equals = UInt8(ascii: "=")
			var at = position
			defer { position = at }
			func word(stoppingAtEquals: Bool) -> String {
				let start = at
				while at < bytes.count, !Self.isSpace(bytes[at]), bytes[at] != slash, bytes[at] != close,
					  !(stoppingAtEquals && bytes[at] == equals && at > start) { at += 1 }
				return String(utf8: bytes[start..<at].map { $0 >= 0x41 && $0 <= 0x5A ? $0 | 0x20 : $0 })
			}
			let name = word(stoppingAtEquals: false)
			var attributes: [(name: String, value: ArraySlice<UInt8>)] = []
			while true {
				while at < bytes.count, Self.isSpace(bytes[at]) || bytes[at] == slash { at += 1 }
				guard at < bytes.count else { return nil }
				if bytes[at] == close { at += 1; return (name, attributes) }
				let attribute = word(stoppingAtEquals: true)
				while at < bytes.count, Self.isSpace(bytes[at]) { at += 1 }
				var value: ArraySlice<UInt8> = []
				if at < bytes.count, bytes[at] == equals {
					at += 1
					while at < bytes.count, Self.isSpace(bytes[at]) { at += 1 }
					guard at < bytes.count else { return nil }
					let quote = bytes[at]
					if quote == UInt8(ascii: "\"") || quote == UInt8(ascii: "'") {
						guard let end = bytes[(at + 1)...].firstIndex(of: quote) else { at = bytes.count; return nil }
						value = bytes[(at + 1)..<end]
						at = end + 1
					} else {
						let start = at
						while at < bytes.count, !Self.isSpace(bytes[at]), bytes[at] != close { at += 1 }
						value = bytes[start..<at]
					}
				}
				attributes.append((attribute, value))
			}
		}

		/// The content of a raw text element, up to its end tag, which is consumed.
		mutating func rawText(until name: String) -> Range<Int> {
			let start = position, name = Array(name.utf8)
			var at = start
			while let found = bytes[at...].firstIndex(of: UInt8(ascii: "<")) {
				let after = found + 2 + name.count
				if after <= bytes.count, bytes[found + 1] == UInt8(ascii: "/"),
				   name.indices.allSatisfy({ bytes[found + 2 + $0] | 0x20 == name[$0] }),
				   after == bytes.count || Self.isSpace(bytes[after]) || bytes[after] == UInt8(ascii: "/") || bytes[after] == UInt8(ascii: ">") {
					position = after
					skip(past: UInt8(ascii: ">"))
					return start..<found
				}
				at = found + 1
			}
			position = bytes.count
			return start..<bytes.count
		}
	}
}
