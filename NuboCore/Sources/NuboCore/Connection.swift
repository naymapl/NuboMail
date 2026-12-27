import Foundation
import Network

/// A line-based connection to a mail server, encrypted unless the server is on this Mac.
final class Connection: @unchecked Sendable {
	/// What is spoken in the clear before the switch to TLS on a STARTTLS port.
	enum Dialect { case imap, smtp }

	private static let connectTimeout: TimeInterval = 20
	/// The longest silence tolerated while waiting for the server.
	static let responseTimeout: TimeInterval = 60
	/// No single line of these protocols comes near this; more means something is wrong.
	private static let maxLine = 1 << 20
	private static let queue = DispatchQueue(label: "pl.nayma.NuboMail.network", attributes: .concurrent)

	private let host: String
	private let connection: NWConnection
	private var buffer: [UInt8] = []
	private var consumed = 0
	private let state = NSLock()
	private var timedOut = false

	private init(host: String, connection: NWConnection) {
		self.host = host
		self.connection = connection
	}

	deinit { connection.cancel() }

	static func isLoopback(_ host: String) -> Bool { ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host) }

	static func open(_ endpoint: MailEndpoint, dialect: Dialect) async throws -> Connection {
		let host = endpoint.host.trimmed
		if endpoint.security == .none, !isLoopback(host) {
			throw CoreError.InvalidInput(message: t("Use SSL/TLS or STARTTLS: unencrypted connections would expose your password.",
												   "Użyj SSL/TLS albo STARTTLS: połączenie bez szyfrowania ujawniłoby Twoje hasło."))
		}
		guard let port = NWEndpoint.Port(rawValue: endpoint.port), endpoint.port != 0 else {
			throw CoreError.InvalidInput(message: t("Enter a port number.", "Wpisz numer portu."))
		}
		let tcp = NWProtocolTCP.Options()
		tcp.noDelay = true
		// Notices a connection that died silently (sleep, a changed network) while waiting for mail.
		tcp.enableKeepalive = true
		tcp.keepaliveIdle = 120
		tcp.keepaliveInterval = 30
		tcp.keepaliveCount = 4
		let parameters: NWParameters
		switch endpoint.security {
		case .none: parameters = NWParameters(tls: nil, tcp: tcp)
		case .tls, .startTls:
			let tls = NWProtocolTLS.Options()
			sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
			parameters = NWParameters(tls: tls, tcp: tcp)
			if endpoint.security == .startTls {
				let framer = NWProtocolFramer.Options(definition: dialect == .imap ? StartTLS.imap : StartTLS.smtp)
				parameters.defaultProtocolStack.applicationProtocols.append(framer)
			}
		}
		let connection = Connection(host: host, connection: NWConnection(host: NWEndpoint.Host(host), port: port, using: parameters))
		try await connection.start()
		return connection
	}

	private func start() async throws {
		let timer = arm(Self.connectTimeout)
		defer { timer.cancel() }
		try await withTaskCancellationHandler {
			try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
				let once = Once()
				connection.stateUpdateHandler = { [weak self] update in
					switch update {
					case .ready: once.run { continuation.resume() }
					// Waiting means it could not connect now. Trying again later is up to the caller.
					case .failed(let error), .waiting(let error): once.run { continuation.resume(throwing: self?.failure(error, connecting: true) ?? error) }
					case .cancelled: once.run { continuation.resume(throwing: self?.failure(nil, connecting: true) ?? CancellationError()) }
					default: break
					}
				}
				connection.start(queue: Self.queue)
			}
		} onCancel: { connection.cancel() }
	}

	/// Closes the connection when `seconds` pass before the returned item is cancelled.
	private func arm(_ seconds: TimeInterval) -> DispatchWorkItem {
		let item = DispatchWorkItem { [weak self] in
			guard let self else { return }
			state.withLock { self.timedOut = true }
			connection.cancel()
		}
		Self.queue.asyncAfter(deadline: .now() + seconds, execute: item)
		return item
	}

	private func failure(_ error: NWError?, connecting: Bool = false) -> CoreError {
		if state.withLock({ timedOut }) {
			return .Network(message: connecting
				? t("Couldn't reach \(host). Check the server address and your connection.", "Nie można połączyć się z \(host). Sprawdź adres serwera i połączenie.")
				: t("The mail server took too long to respond.", "Serwer poczty zbyt długo nie odpowiadał."))
		}
		if case .tls(let status)? = error {
			let reason = SecCopyErrorMessageString(status, nil) as String? ?? "\(status)"
			return .Network(message: t("Couldn't make a secure connection to \(host): \(reason)", "Nie udało się nawiązać bezpiecznego połączenia z \(host): \(reason)"))
		}
		if connecting {
			return .Network(message: t("Couldn't connect to \(host).", "Nie można połączyć się z \(host).") + (error.map { " (\($0.localizedDescription))" } ?? ""))
		}
		return .Network(message: t("The mail server closed the connection.", "Serwer poczty zamknął połączenie."))
	}

	func close() { connection.cancel() }

	// MARK: Reading and writing

	/// Waits for more bytes. A `patient` read has no time limit (waiting for new mail).
	private func fill(patient: Bool) async throws {
		if consumed > 0 { buffer.removeFirst(consumed); consumed = 0 }
		let timer = patient ? nil : arm(Self.responseTimeout)
		defer { timer?.cancel() }
		let data: Data = try await withTaskCancellationHandler {
			try await withCheckedThrowingContinuation { continuation in
				connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 18) { [self] data, _, isComplete, error in
					if let data, !data.isEmpty { continuation.resume(returning: data) }
					else { continuation.resume(throwing: failure(error)) }
				}
			}
		} onCancel: { connection.cancel() }
		buffer += data
	}

	/// The next line, without its line break.
	func readLine(patient: Bool = false) async throws -> [UInt8] {
		var searched = consumed
		while true {
			if let newline = buffer[searched...].firstIndex(of: 0x0A) {
				let end = newline > consumed && buffer[newline - 1] == 0x0D ? newline - 1 : newline
				let line = Array(buffer[consumed..<end])
				consumed = newline + 1
				return line
			}
			let pending = buffer.count - consumed
			guard pending < Self.maxLine else { throw CoreError.Server(message: t("The mail server sent something unexpected.", "Serwer poczty przysłał nieoczekiwaną odpowiedź.")) }
			try await fill(patient: patient)
			searched = pending
		}
	}

	func read(count: Int) async throws -> [UInt8] {
		var out: [UInt8] = []
		out.reserveCapacity(count)
		while true {
			let take = min(count - out.count, buffer.count - consumed)
			out += buffer[consumed..<(consumed + take)]
			consumed += take
			if out.count == count { return out }
			try await fill(patient: false)
		}
	}

	func write(_ bytes: [UInt8]) async throws {
		// In pieces, so the time limit is about progress and not about the size of an attachment.
		for piece in bytes.chunks(of: 1 << 18) {
			let timer = arm(Self.responseTimeout)
			defer { timer.cancel() }
			try await withTaskCancellationHandler {
				try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
					connection.send(content: Data(piece), completion: .contentProcessed { [self] error in
						if let error { continuation.resume(throwing: failure(error)) } else { continuation.resume() }
					})
				}
			} onCancel: { connection.cancel() }
		}
	}

	func write(_ text: String) async throws { try await write(Array(text.utf8)) }
}

/// Runs a closure at most once, from whichever thread gets there first.
private final class Once: @unchecked Sendable {
	private let lock = NSLock()
	private var done = false
	func run(_ work: () -> Void) {
		let first = lock.withLock { defer { done = true }; return !done }
		if first { work() }
	}
}

/// The plain-text opening of a STARTTLS connection. It sits below TLS in the protocol stack: once
/// the server agrees to encrypt, it steps aside and the TLS handshake starts.
private class StartTLS: NWProtocolFramerImplementation {
	static let imap = NWProtocolFramer.Definition(implementation: IMAPStartTLS.self)
	static let smtp = NWProtocolFramer.Definition(implementation: SMTPStartTLS.self)
	class var label: String { "STARTTLS" }
	/// What to send after each of the server's replies; the reply after the last one starts TLS.
	class var script: [String] { [] }
	/// Whether a line completes a reply, and if so whether it agrees.
	class func verdict(_ line: String, step: Int) -> Bool? { nil }

	private var step = 0
	private var done = false

	required init(framer: NWProtocolFramer.Instance) {}

	func start(framer: NWProtocolFramer.Instance) -> NWProtocolFramer.StartResult { .willMarkReady }

	func handleInput(framer: NWProtocolFramer.Instance) -> Int {
		while !done {
			var line: String?, extra = false
			_ = framer.parseInput(minimumIncompleteLength: 1, maximumLength: 8192) { buffer, _ in
				guard let buffer, let newline = buffer.firstIndex(of: 0x0A) else { return 0 }
				line = String(decoding: buffer[..<newline], as: UTF8.self).trimmed
				extra = newline + 1 < buffer.count
				return newline + 1
			}
			guard let line else { return 0 }
			guard let agreed = Self.verdict(line, step: step) else { continue }
			// Anything already sent past the last reply came in the clear: someone may be injecting it.
			guard agreed, !(step == Self.script.count && extra) else {
				framer.markFailed(error: .posix(.ECONNABORTED))
				return 0
			}
			if step < Self.script.count {
				framer.writeOutput(data: Data(Self.script[step].utf8))
				step += 1
			} else {
				done = true
				framer.passThroughInput()
				framer.passThroughOutput()
				framer.markReady()
			}
		}
		return 0
	}

	func handleOutput(framer: NWProtocolFramer.Instance, message: NWProtocolFramer.Message, messageLength: Int, isComplete: Bool) {
		try? framer.writeOutputNoCopy(length: messageLength)
	}
	func wakeup(framer: NWProtocolFramer.Instance) {}
	func stop(framer: NWProtocolFramer.Instance) -> Bool { true }
	func cleanup(framer: NWProtocolFramer.Instance) {}
}

private final class IMAPStartTLS: StartTLS {
	override class var script: [String] { ["S1 STARTTLS\r\n"] }
	override class func verdict(_ line: String, step: Int) -> Bool? {
		let line = line.uppercased()
		if step == 0 { return line.hasPrefix("* OK") ? true : line.hasPrefix("*") ? false : nil }
		return line.hasPrefix("S1 ") ? line.hasPrefix("S1 OK") : nil
	}
}

private final class SMTPStartTLS: StartTLS {
	override class var script: [String] { ["EHLO [127.0.0.1]\r\n", "STARTTLS\r\n"] }
	override class func verdict(_ line: String, step: Int) -> Bool? {
		// A dash after the code means more lines follow.
		line.dropFirst(3).first == "-" ? nil : line.hasPrefix("2")
	}
}
