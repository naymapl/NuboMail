import Foundation

/// How a connection proves who it is.
enum Auth {
	/// An app password or account password.
	case password(String)
	/// An OAuth2 access token (SASL XOAUTH2).
	case bearer(String)

	/// The SASL XOAUTH2 response, before base64.
	static func xoauth2(user: String, token: String) -> String { "user=\(user)\u{1}auth=Bearer \(token)\u{1}\u{1}" }
	static func plain(user: String, password: String) -> String { "\0\(user)\0\(password)" }
}

/// A piece of a server response.
indirect enum IMAPValue {
	case atom(String)
	case string([UInt8])
	case list([IMAPValue])

	/// The value as text; `NIL` is nil.
	var text: String? {
		switch self {
		case .atom(let word): word.uppercased() == "NIL" ? nil : word
		case .string(let bytes): String(utf8: bytes)
		case .list: nil
		}
	}
	var items: [IMAPValue] { if case .list(let items) = self { items } else { [] } }
}

/// What one `FETCH` response said about a message.
struct FetchedMessage {
	var uid: UInt32 = 0
	var flags: Set<String>?
	var internalDate: Int64?
	var size: Int64 = 0
	var body: [UInt8]?

	var seen: Bool { flags?.contains("\\seen") ?? false }
	var flagged: Bool { flags?.contains("\\flagged") ?? false }
}

struct ListedMailbox {
	var path: String
	var delimiter: String?
	/// Lower-cased, with the backslash.
	var attributes: Set<String>
}

/// A logged-in IMAP connection. One command at a time.
final class IMAPSession: @unchecked Sendable {
	private let connection: Connection
	private var tagNumber = 0
	private var capabilities: Set<String>?
	/// Larger literals are refused rather than read into memory.
	private static let maxLiteral = 300 << 20

	private init(_ connection: Connection) { self.connection = connection }

	// MARK: Signing in

	static func connect(_ config: MailServerConfig, _ auth: Auth) async throws -> IMAPSession {
		guard config.receives else { throw CoreError.InvalidInput(message: t("This account only sends mail.", "To konto tylko wysyła pocztę.")) }
		let session = IMAPSession(try await Connection.open(config.incoming, dialect: .imap))
		// The STARTTLS exchange has already read the greeting.
		if config.incoming.security != .startTls {
			let greeting = String(utf8: try await session.connection.readLine())
			guard greeting.uppercased().hasPrefix("* OK") || greeting.uppercased().hasPrefix("* PREAUTH") else { throw refusal(greeting) }
		}
		do {
			switch auth {
			case .password(let password):
				if (config.username + password).utf8.allSatisfy({ $0 >= 0x20 && $0 < 0x7F }) {
					try await session.run("LOGIN \(quote(config.username)) \(quote(password))")
				} else {
					// LOGIN has no agreed encoding for other characters; PLAIN is UTF-8.
					try await session.authenticate("PLAIN", Auth.plain(user: config.username, password: password))
				}
			case .bearer(let token):
				try await session.authenticate("XOAUTH2", Auth.xoauth2(user: config.username, token: token))
			}
		} catch CoreError.Server(let message) {
			session.connection.close()
			let upper = message.uppercased()
			// Refusals that say nothing about the password: too many connections, a server in trouble.
			if ["[UNAVAILABLE]", "[INUSE]", "[LIMIT]", "[SERVERBUG]", "[CONTACTADMIN]", "TOO MANY", "TRY AGAIN"].contains(where: upper.contains) {
				throw CoreError.Server(message: message)
			}
			if case .bearer = auth {
				throw CoreError.Auth(message: t("The mail server rejected the sign-in. Sign in again.", "Serwer poczty odrzucił logowanie. Zaloguj się ponownie.") + " (\(message))")
			}
			throw CoreError.Auth(message: t("The mail server rejected the password. Providers like Gmail and iCloud need an app password.",
										   "Serwer poczty odrzucił hasło. Gmail, iCloud i podobni dostawcy wymagają hasła aplikacji.") + " (\(message))")
		}
		return session
	}

	private func authenticate(_ mechanism: String, _ response: String) async throws {
		var answers = [Data(response.utf8).base64EncodedString()]
		// A second challenge is the server's error in JSON; an empty answer lets it finish with NO.
		try await run("AUTHENTICATE \(mechanism)", answer: { _ in answers.isEmpty ? "" : answers.removeFirst() })
	}

	func logout() async {
		_ = try? await run("LOGOUT")
		connection.close()
	}

	func close() { connection.close() }

	// MARK: Commands

	/// Sends a command and hands each untagged response to `handle`. Throws when the server refuses.
	private func run(_ command: String, literal: [UInt8]? = nil, handle: ([IMAPValue]) throws -> Void = { _ in }, answer: ((String) -> String)? = nil) async throws {
		tagNumber += 1
		let tag = "A\(tagNumber)"
		var literal = literal
		// A failure while handling a response waits until the server is done, so that the next
		// command does not read what is left of this one.
		var failure: Error?
		try await connection.write("\(tag) \(command)" + (literal.map { " {\($0.count)}" } ?? "") + "\r\n")
		while true {
			let (line, literals) = try await readResponse()
			if line.first == UInt8(ascii: "+") {
				if let bytes = literal {
					literal = nil
					try await connection.write(bytes + [0x0D, 0x0A])
				} else {
					try await connection.write((answer?(String(utf8: line)) ?? "") + "\r\n")
				}
				continue
			}
			if line.starts(with: Array("* ".utf8)) {
				let text = String(utf8: line.prefix(12)).uppercased()
				if text.hasPrefix("* BYE"), !command.hasPrefix("LOGOUT") { throw Self.refusal(String(utf8: line)) }
				if ["* OK", "* NO", "* BAD", "* BYE"].contains(where: text.hasPrefix) { continue }
				if failure == nil {
					do { try handle(IMAPParser.parse(line.dropFirst(2), literals)) } catch { failure = error }
				}
				continue
			}
			let text = String(utf8: line)
			guard text.hasPrefix(tag + " ") else { continue }
			let status = text.dropFirst(tag.count + 1)
			if status.uppercased().hasPrefix("OK") {
				if let failure { throw failure }
				return
			}
			throw CoreError.Server(message: String(status.drop { !$0.isWhitespace }).trimmed)
		}
	}

	private static func refusal(_ line: String) -> CoreError {
		.Network(message: t("The mail server ended the connection: ", "Serwer poczty zakończył połączenie: ") + String(line.dropFirst(2)).trimmed)
	}

	/// One response: its text with a zero byte in place of each literal, and the literals.
	private func readResponse(patient: Bool = false) async throws -> ([UInt8], [[UInt8]]) {
		var text = try await connection.readLine(patient: patient)
		var literals: [[UInt8]] = []
		while let length = Self.literalLength(text) {
			guard length.value <= Self.maxLiteral else {
				connection.close()
				throw CoreError.Server(message: t("This message is too large.", "Ta wiadomość jest za duża."))
			}
			text.removeSubrange(length.start...)
			text.append(0)
			literals.append(try await connection.read(count: length.value))
			text += try await connection.readLine()
		}
		return (text, literals)
	}

	/// The `{123}` a line ends with, when a literal follows it.
	private static func literalLength(_ line: [UInt8]) -> (start: Int, value: Int)? {
		guard line.last == UInt8(ascii: "}"), let open = line.lastIndex(of: UInt8(ascii: "{")) else { return nil }
		let digits = String(utf8: line[(open + 1)..<(line.count - 1)])
		guard let value = Int(digits.hasSuffix("+") ? String(digits.dropLast()) : digits), value >= 0 else { return nil }
		// `~{…}` announces a binary literal.
		return (open > 0 && line[open - 1] == UInt8(ascii: "~") ? open - 1 : open, value)
	}

	static func quote(_ text: String) -> String {
		let text = text.filter { !$0.isNewline }
		return "\"\(text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\""))\""
	}

	/// Whether the server supports an extension. Asked once per connection.
	func supports(_ name: String) async -> Bool {
		if capabilities == nil {
			var found: Set<String> = []
			try? await run("CAPABILITY") { values in
				if values.first?.text?.uppercased() == "CAPABILITY" { found.formUnion(values.compactMap { $0.text?.uppercased() }) }
			}
			capabilities = found
		}
		return capabilities?.contains(name) ?? false
	}

	/// Opens a folder; returns how many messages it holds.
	@discardableResult
	func select(_ path: String) async throws -> UInt32 {
		var exists: UInt32 = 0
		try await run("SELECT \(Self.quote(path))") { values in
			if values.count >= 2, values[1].text?.uppercased() == "EXISTS", let count = values[0].text.flatMap(UInt32.init) { exists = count }
		}
		return exists
	}

	func status(_ path: String) async throws -> (total: UInt32, unseen: UInt32) {
		var result: (UInt32, UInt32) = (0, 0)
		try await run("STATUS \(Self.quote(path)) (MESSAGES UNSEEN)") { values in
			guard values.first?.text?.uppercased() == "STATUS", let items = values.last?.items else { return }
			for index in stride(from: 0, to: items.count - 1, by: 2) {
				let number = items[index + 1].text.flatMap(UInt32.init) ?? 0
				switch items[index].text?.uppercased() {
				case "MESSAGES": result.0 = number
				case "UNSEEN": result.1 = number
				default: break
				}
			}
		}
		return result
	}

	func list(_ pattern: String) async throws -> [ListedMailbox] {
		var found: [ListedMailbox] = []
		try await run("LIST \"\" \(Self.quote(pattern))") { values in
			guard values.count >= 4, values[0].text?.uppercased() == "LIST" else { return }
			// An atom that reads NIL is still a folder's name here.
			let path = if case .atom(let name) = values[3] { name } else { values[3].text ?? "" }
			let attributes = Set(values[1].items.compactMap { $0.text?.lowercased() })
			found.append(ListedMailbox(path: path, delimiter: values[2].text.flatMap { $0.isEmpty ? nil : $0 }, attributes: attributes))
		}
		return found
	}

	/// Fetches `items` of the messages in `set`, handing over each as it arrives.
	func fetch(_ set: String, _ items: String, byUID: Bool = true, _ handle: (FetchedMessage) throws -> Void) async throws {
		try await run("\(byUID ? "UID " : "")FETCH \(set) \(items)") { values in
			guard values.count >= 3, values[1].text?.uppercased() == "FETCH" else { return }
			let pairs = values[2].items
			var message = FetchedMessage()
			for index in stride(from: 0, to: pairs.count - 1, by: 2) {
				let value = pairs[index + 1]
				switch pairs[index].text?.uppercased() ?? "" {
				case "UID": message.uid = value.text.flatMap(UInt32.init) ?? 0
				case "FLAGS": message.flags = Set(value.items.compactMap { $0.text?.lowercased() })
				case "INTERNALDATE": message.internalDate = value.text.flatMap(MailDateParser.parse)
				case "RFC822.SIZE": message.size = value.text.flatMap(Int64.init) ?? 0
				case let name where name.hasPrefix("BODY["): if case .string(let bytes) = value { message.body = bytes }
				default: break
				}
			}
			if message.uid != 0 { try handle(message) }
		}
	}

	/// The UIDs matching a search, newest first. Text goes along separately, as it may hold anything.
	func search(_ criteria: String, text: String? = nil) async throws -> [UInt32] {
		var found: [UInt32] = []
		let collect: ([IMAPValue]) -> Void = { values in
			if values.first?.text?.uppercased() == "SEARCH" { found += values.dropFirst().compactMap { $0.text.flatMap(UInt32.init) } }
		}
		if let text, !text.utf8.allSatisfy({ $0 >= 0x20 && $0 < 0x7F }) {
			try await run("UID SEARCH CHARSET UTF-8 \(criteria)", literal: Array(text.utf8), handle: collect)
		} else {
			try await run("UID SEARCH \(criteria)" + (text.map { " " + Self.quote($0) } ?? ""), handle: collect)
		}
		return found.sorted(by: >)
	}

	func setFlag(_ flag: String, on: Bool, uids: [UInt32]) async throws {
		for chunk in uids.chunks(of: 500) { try await run("UID STORE \(Self.set(chunk)) \(on ? "+" : "-")FLAGS.SILENT (\(flag))") }
	}

	/// Moves messages of the open folder.
	func move(_ uids: [UInt32], to path: String) async throws {
		let atomic = await supports("MOVE")
		for chunk in uids.chunks(of: 500) {
			if atomic {
				try await run("UID MOVE \(Self.set(chunk)) \(Self.quote(path))")
			} else {
				try await run("UID COPY \(Self.set(chunk)) \(Self.quote(path))")
				try await delete(Array(chunk))
			}
		}
	}

	/// Deletes messages of the open folder for good.
	func delete(_ uids: [UInt32]) async throws {
		try await setFlag("\\Deleted", on: true, uids: uids)
		// UID EXPUNGE removes only these; plain EXPUNGE takes everything marked deleted.
		if await supports("UIDPLUS") {
			for chunk in uids.chunks(of: 500) { try await run("UID EXPUNGE \(Self.set(chunk))") }
		} else {
			try await run("EXPUNGE")
		}
	}

	func append(_ message: [UInt8], to path: String, flags: String) async throws {
		try await run("APPEND \(Self.quote(path)) (\(flags))", literal: message)
	}

	func create(_ path: String) async throws { try await run("CREATE \(Self.quote(path))") }
	func rename(_ path: String, to new: String) async throws { try await run("RENAME \(Self.quote(path)) \(Self.quote(new))") }
	func deleteFolder(_ path: String) async throws { try await run("DELETE \(Self.quote(path))") }
	func subscribe(_ path: String, _ on: Bool) async throws { try await run("\(on ? "" : "UN")SUBSCRIBE \(Self.quote(path))") }

	/// Waits in IDLE until something changes in the open folder (true) or `renewal` passes (false).
	func idle(renewal: TimeInterval) async throws -> Bool {
		tagNumber += 1
		let tag = "A\(tagNumber)"
		try await connection.write("\(tag) IDLE\r\n")
		while true {
			let line = String(utf8: try await readResponse().0)
			if line.hasPrefix("+") { break }
			if line.hasPrefix(tag + " ") { throw CoreError.Server(message: line) }
		}
		let finish = Once()
		let connection = connection
		// Ending the wait is just another line to send; the reading below never has to be interrupted.
		let renew = Task {
			try await Task.sleep(for: .seconds(renewal))
			if finish.claim() { try await connection.write("DONE\r\n") }
		}
		defer { renew.cancel() }
		var changed = false
		while true {
			let line = String(utf8: try await readResponse(patient: !finish.isClaimed).0).uppercased()
			if line.hasPrefix(tag + " ") { return changed }
			if line.hasPrefix("* BYE") { throw Self.refusal(line) }
			// Servers send "* OK Still here" every few minutes.
			guard line.hasPrefix("* "), !line.hasPrefix("* OK") else { continue }
			changed = true
			if finish.claim() { try await connection.write("DONE\r\n") }
		}
	}

	private final class Once: @unchecked Sendable {
		private let lock = NSLock()
		private var claimed = false
		var isClaimed: Bool { lock.withLock { claimed } }
		func claim() -> Bool { lock.withLock { defer { claimed = true }; return !claimed } }
	}

	static func set(_ uids: some Sequence<UInt32>) -> String { uids.map(String.init).joined(separator: ",") }
}

/// Reads a response into values. A zero byte stands for the next literal.
enum IMAPParser {
	static func parse(_ line: ArraySlice<UInt8>, _ literals: [[UInt8]]) -> [IMAPValue] {
		var position = line.startIndex
		var remaining = literals[...]
		return values(line, &position, &remaining, depth: 0)
	}

	private static func values(_ line: ArraySlice<UInt8>, _ at: inout Int, _ literals: inout ArraySlice<[UInt8]>, depth: Int) -> [IMAPValue] {
		var out: [IMAPValue] = []
		while at < line.endIndex {
			switch line[at] {
			case UInt8(ascii: " "): at += 1
			case UInt8(ascii: ")"): at += 1; if depth > 0 { return out }
			case UInt8(ascii: "("):
				at += 1
				guard depth < 50 else { return out }
				out.append(.list(values(line, &at, &literals, depth: depth + 1)))
			case 0:
				at += 1
				out.append(.string(literals.popFirst() ?? []))
			case UInt8(ascii: "\""):
				var text: [UInt8] = []
				at += 1
				while at < line.endIndex, line[at] != UInt8(ascii: "\"") {
					if line[at] == UInt8(ascii: "\\"), at + 1 < line.endIndex { at += 1 }
					text.append(line[at])
					at += 1
				}
				at += 1
				out.append(.string(text))
			default:
				// An atom; brackets keep their content together, as in `BODY[HEADER]<0>`.
				let start = at
				var brackets = 0
				while at < line.endIndex, line[at] != 0 {
					let byte = line[at]
					if byte == UInt8(ascii: "[") { brackets += 1 }
					if byte == UInt8(ascii: "]") { brackets -= 1 }
					if brackets <= 0, byte == UInt8(ascii: " ") || byte == UInt8(ascii: "(") || byte == UInt8(ascii: ")") { break }
					at += 1
				}
				out.append(.atom(String(utf8: line[start..<at])))
			}
		}
		return out
	}
}

/// Folder names travel in "modified UTF-7" (RFC 3501, 5.1.3): `Wys&AUI-ane` is `Wysłane`.
enum FolderName {
	static func decode(_ path: String) -> String {
		var out = "", rest = path[...]
		while let start = rest.firstIndex(of: "&"), let end = rest[start...].firstIndex(of: "-") {
			out += rest[..<start]
			let code = rest[rest.index(after: start)..<end]
			if code.isEmpty {
				out += "&"
			} else {
				let bytes = TransferEncoding.base64(Array(code.replacingOccurrences(of: ",", with: "/").utf8)[...])
				guard bytes.count >= 2, let text = String(data: Data(bytes.prefix(bytes.count & ~1)), encoding: .utf16BigEndian) else { return path }
				out += text
			}
			rest = rest[rest.index(after: end)...]
		}
		return out + rest
	}

	static func encode(_ name: String) -> String {
		var out = "", wide: [UInt8] = []
		func flush() {
			guard !wide.isEmpty else { return }
			out += "&" + Data(wide).base64EncodedString().replacingOccurrences(of: "/", with: ",").replacingOccurrences(of: "=", with: "") + "-"
			wide = []
		}
		for character in name.unicodeScalars {
			if character.value >= 0x20, character.value < 0x7F {
				flush()
				out += character == "&" ? "&-" : String(character)
			} else {
				for unit in String(character).utf16 { wide += [UInt8(unit >> 8), UInt8(unit & 0xFF)] }
			}
		}
		flush()
		return out
	}
}
