import Foundation

/// Sending over SMTP.
struct SMTPClient {
	/// Thrown when the connection broke after the whole message was handed over but before the server
	/// confirmed it: it may or may not have been sent.
	struct Uncertain: Error {}

	private let connection: Connection

	/// Connects and signs in.
	private init(_ config: MailServerConfig, _ auth: Auth) async throws {
		guard config.sends else { throw CoreError.InvalidInput(message: t("This account only receives mail.", "To konto tylko odbiera pocztę.")) }
		connection = try await Connection.open(config.outgoing, dialect: .smtp)
		// The STARTTLS exchange has already read the greeting.
		if config.outgoing.security != .startTls { try await expect(2) }
		let features = try await command("EHLO [127.0.0.1]", expecting: 2).map { $0.uppercased() }
		let methods = features.first { $0.hasPrefix("AUTH") } ?? "AUTH PLAIN"
		func encoded(_ text: String) -> String { Data(text.utf8).base64EncodedString() }
		do {
			switch auth {
			case .bearer(let token):
				let (code, lines) = try await exchange("AUTH XOAUTH2 " + encoded(Auth.xoauth2(user: config.username, token: token)))
				if code == 334 { try await command("", expecting: 2) } else { try Self.check(code, lines, 2) }
			case .password(let password) where methods.contains("PLAIN") || !methods.contains("LOGIN"):
				try await command("AUTH PLAIN " + encoded(Auth.plain(user: config.username, password: password)), expecting: 2)
			case .password(let password):
				try await command("AUTH LOGIN", expecting: 3)
				try await command(encoded(config.username), expecting: 3)
				try await command(encoded(password), expecting: 2)
			}
		} catch let refusal as Refusal {
			connection.close()
			guard refusal.isPermanent else { throw refusal.asError }
			throw CoreError.Auth(message: t("The outgoing server rejected the sign-in.", "Serwer wychodzący odrzucił logowanie.") + " (\(refusal.text))")
		}
	}

	/// Checks that the server accepts the login, without sending anything.
	static func verify(_ config: MailServerConfig, _ auth: Auth) async throws {
		do {
			let client = try await SMTPClient(config, auth)
			await client.quit()
		} catch let refusal as Refusal { throw refusal.asError }
	}

	static func send(_ message: [UInt8], from sender: String, to recipients: [String], _ config: MailServerConfig, _ auth: Auth) async throws {
		do {
			let client = try await SMTPClient(config, auth)
			defer { client.connection.close() }
			try await client.command("MAIL FROM:<\(sender)>", expecting: 2)
			for recipient in recipients { try await client.command("RCPT TO:<\(recipient)>", expecting: 2) }
			try await client.command("DATA", expecting: 3)
			try await client.connection.write(stuffed(message))
			do {
				try await client.expect(2)
			} catch CoreError.Network { throw Uncertain() }
			await client.quit()
		} catch let refusal as Refusal { throw refusal.asError }
	}

	/// The message with leading dots doubled and the closing dot added.
	static func stuffed(_ message: [UInt8]) -> [UInt8] {
		var out: [UInt8] = []
		out.reserveCapacity(message.count + 64)
		var lineStart = true
		for byte in message {
			if lineStart, byte == UInt8(ascii: ".") { out.append(byte) }
			out.append(byte)
			lineStart = byte == 0x0A
		}
		if !lineStart { out += [0x0D, 0x0A] }
		return out + Array(".\r\n".utf8)
	}

	// MARK: Talking to the server

	private struct Refusal: Error {
		var code: Int
		var text: String
		var isPermanent: Bool { code >= 500 }
		var asError: CoreError {
			.Server(message: (isPermanent ? t("The outgoing server refused the message: ", "Serwer wychodzący odrzucił wiadomość: ")
				: t("The outgoing server asked to try again later: ", "Serwer wychodzący prosi o ponowienie próby później: ")) + text)
		}
	}

	private func quit() async {
		_ = try? await exchange("QUIT")
		connection.close()
	}

	private static func check(_ code: Int, _ lines: [String], _ kind: Int) throws {
		guard code / 100 == kind else { throw Refusal(code: code, text: "\(code) " + lines.joined(separator: " ")) }
	}

	@discardableResult
	private func expect(_ kind: Int) async throws -> [String] {
		let (code, lines) = try await reply()
		try Self.check(code, lines, kind)
		return lines
	}

	@discardableResult
	private func command(_ line: String, expecting kind: Int) async throws -> [String] {
		let (code, lines) = try await exchange(line)
		try Self.check(code, lines, kind)
		return lines
	}

	private func exchange(_ line: String) async throws -> (Int, [String]) {
		try await connection.write(line + "\r\n")
		return try await reply()
	}

	private func reply() async throws -> (Int, [String]) {
		var lines: [String] = []
		while true {
			let line = String(utf8: try await connection.readLine())
			lines.append(String(line.dropFirst(4)))
			if line.dropFirst(3).first != "-" { return (Int(line.prefix(3)) ?? 500, lines) }
		}
	}
}
