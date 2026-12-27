import XCTest
@testable import NuboCore

/// The engine against a mail server on this Mac (server.py).
final class EngineTests: XCTestCase {
	private final class Keychain: CredentialStore, @unchecked Sendable {
		private let lock = NSLock()
		private var secrets: [String: String] = [:]
		func load(accountId: String) -> String? { lock.withLock { secrets[accountId] } }
		func save(accountId: String, secret: String) -> Bool { lock.withLock { secrets[accountId] = secret; return true } }
		func delete(accountId: String) { lock.withLock { secrets[accountId] = nil } }
	}
	private final class Events: CoreListener, @unchecked Sendable {
		private let lock = NSLock()
		private var list: [CoreEvent] = []
		func onEvent(event: CoreEvent) { lock.withLock { list.append(event) } }
		var all: [CoreEvent] { lock.withLock { list } }
		var newMail: [String] { all.compactMap { if case .newMail(_, _, _, let subject) = $0 { subject } else { nil } } }
	}

	private struct State: Decodable {
		struct Message: Decodable { var uid: Int; var flags: [String]; var raw: String }
		struct Sent: Decodable { var from: String; var to: [String]; var raw: String }
		var folders: [String: [Message]]
		var sent: [Sent]
	}

	private var server: Process!
	private var input: FileHandle!, output: FileHandle!
	private var ports: [UInt16] = []
	private var folder: URL!
	private let keychain = Keychain()
	private let events = Events()
	private var core: MailCore!
	private let password = "pass \"word\"\\"
	private let sentFolder = "[Gmail]/Wys&AUI-ane"

	override func setUpWithError() throws {
		folder = FileManager.default.temporaryDirectory.appending(path: "nubo-\(UUID().uuidString)")
		let script = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "server.py")
		let stdin = Pipe(), stdout = Pipe()
		server = Process()
		server.executableURL = URL(filePath: "/usr/bin/env")
		server.arguments = ["python3", script.path]
		server.standardInput = stdin
		server.standardOutput = stdout
		try server.run()
		input = stdin.fileHandleForWriting
		output = stdout.fileHandleForReading
		ports = line().split(separator: " ").map { UInt16($0)! }
		core = try MailCore(dataDir: folder.path, credentials: keychain)
		core.setListener(listener: events)
	}

	override func tearDown() {
		for account in (try? core.accounts()) ?? [] { try? core.signOut(accountId: account.id) }
		core = nil
		server.terminate()
		try? FileManager.default.removeItem(at: folder)
	}

	private func line() -> String {
		var bytes = Data()
		while let byte = try? output.read(upToCount: 1), !byte.isEmpty, byte[0] != 0x0A { bytes += byte }
		return String(utf8: bytes)
	}

	@discardableResult
	private func tell(_ words: String...) throws -> State {
		input.write(Data((words.joined(separator: "\t") + "\n").utf8))
		return try JSONDecoder().decode(State.self, from: Data(line().utf8))
	}

	@discardableResult
	private func deliver(_ subject: String, to name: String = "INBOX", body: String = "Hello", headers: String = "", date: Date = Date()) throws -> State {
		let raw = "From: Ann <ann@example.com>\r\nTo: jan@example.com\r\nSubject: \(subject)\r\nMessage-ID: <\(UUID())@x>\r\nDate: \(date.formatted(.verbatim("\(day: .twoDigits) \(month: .abbreviated) \(year: .defaultDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits):\(second: .twoDigits) +0000", locale: Locale(identifier: "en_US_POSIX"), timeZone: .gmt, calendar: .init(identifier: .gregorian))))\r\n\(headers)\r\n\(body)\r\n"
		let file = folder.appending(path: "in.eml")
		try Data(raw.utf8).write(to: file)
		return try tell("deliver", name, file.path)
	}

	private var config: MailServerConfig {
		MailServerConfig(incoming: MailEndpoint(host: "127.0.0.1", port: ports[0], security: .none), outgoing: MailEndpoint(host: "127.0.0.1", port: ports[1], security: .none), username: "")
	}

	private func signIn() async throws -> String { try await core.signInImap(email: "jan@example.com", password: password, config: config).id }

	private func subjects(_ account: String, _ folder: Folder) throws -> [String] { try core.messages(accountId: account, folder: folder, offset: 0, limit: 500).map(\.subject) }

	/// Waits for something the engine does in the background.
	private func eventually(_ what: String, file: StaticString = #filePath, line: UInt = #line, _ check: () throws -> Bool) async throws {
		for _ in 0..<200 { if try check() { return }; try await Task.sleep(for: .milliseconds(50)) }
		XCTFail("Never happened: \(what)", file: file, line: line)
	}

	func testSigningIn() async throws {
		do { _ = try await core.signInImap(email: "jan@example.com", password: "wrong", config: config); XCTFail() } catch CoreError.Auth {}
		do { _ = try await core.signInImap(email: "jan@example.com", password: "hasło", config: config); XCTFail() } catch CoreError.Auth {}
		// A server that is too busy says nothing about the password.
		do { _ = try await core.signInImap(email: "jan@example.com", password: "busy", config: config); XCTFail() } catch CoreError.Server {}
		var closed = config
		closed.incoming.port = 1
		do { _ = try await core.signInImap(email: "jan@example.com", password: password, config: closed); XCTFail() } catch CoreError.Network {}
		var open = config
		open.incoming.host = "mail.example.com"
		do { _ = try await core.signInImap(email: "jan@example.com", password: password, config: open); XCTFail() } catch CoreError.InvalidInput {}
		XCTAssertEqual(try core.accounts(), [])
		let id = try await signIn()
		let again = try await signIn()
		XCTAssertEqual(id, again)
		XCTAssertEqual(try core.accounts().map(\.email), ["jan@example.com"])
	}

	func testTokens() async throws {
		var config = config
		config.username = "jan@example.com"
		await (try IMAPSession.connect(config, .bearer("good"))).logout()
		try await SMTPClient.verify(config, .bearer("good"))
		do { _ = try await IMAPSession.connect(config, .bearer("old")); XCTFail() } catch CoreError.Auth {}
		do { try await SMTPClient.verify(config, .bearer("old")); XCTFail() } catch CoreError.Auth {}
	}

	func testSync() async throws {
		try deliver("first")
		try deliver("Długie nagłówki", headers: (0..<60).map { "X-Filler-\($0): \(String(repeating: "a", count: 170))\r\n" }.joined())
		try deliver("in a folder", to: "Dziwny \"folder\"")
		let id = try await signIn()
		try await core.sync(accountId: id)
		let boxes = try core.mailboxes(accountId: id)
		XCTAssertEqual(Set(boxes.compactMap(\.role)), ["inbox", "sent", "trash", "drafts", "archive"])
		XCTAssertTrue(boxes.contains { $0.name == "[Gmail] / Wysłane" && $0.id == "m/" + sentFolder })
		XCTAssertFalse(boxes.contains { $0.id == "m/[Gmail]" })
		XCTAssertEqual(Set(try subjects(id, .role(role: "inbox"))), ["first", "Długie nagłówki"])
		XCTAssertEqual(try subjects(id, .mailbox(id: "m/Dziwny \"folder\"")), ["in a folder"])
		XCTAssertEqual(try core.unreadCount(accountId: id, folder: .role(role: "inbox")), 2)
		XCTAssertEqual(events.newMail, [], "The first sync is not news")

		try tell("seen", "INBOX", "1")
		try deliver("news")
		try await core.syncQuick(accountId: id)
		XCTAssertEqual(events.newMail, ["news"])
		XCTAssertEqual(try core.unreadMessages(accountId: id, folder: .role(role: "inbox"), limit: 10).count, 2)
		try tell("remove", "INBOX", "2")
		try await core.sync(accountId: id)
		XCTAssertEqual(Set(try subjects(id, .role(role: "inbox"))), ["first", "news"])
		XCTAssertEqual(events.newMail, ["news"])
		// Upkeep reads bodies ahead, which makes their text searchable.
		try await eventually("bodies are cached") { try core.cachedMessage(accountId: id, messageId: "m/INBOX:3") != nil }
	}

	func testLargeFolder() async throws {
		for number in 1...130 { try deliver("mail \(number)", to: "Archiwum") }
		let id = try await signIn()
		core.setOfflineDepth(depth: 50)
		try await core.sync(accountId: id)
		let archive = Folder.role(role: "archive")
		XCTAssertEqual(try core.messageCount(accountId: id, folder: archive), 50)
		let older = try await core.fetchOlder(accountId: id, folder: archive)
		XCTAssertEqual(older, 50)
		let unread = try await core.fetchUnread(accountId: id, folder: archive)
		XCTAssertEqual(unread, 130)
		let none = try await core.fetchOlder(accountId: id, folder: archive)
		XCTAssertEqual(none, 0)
		XCTAssertEqual(try core.messageCount(accountId: id, folder: archive), 130)
	}

	/// Old mail moved into a folder is among its newest by number, yet years older by date.
	func testOldMailMovedIntoALargeFolder() async throws {
		for number in 1...130 { try deliver("mail \(number)") }
		let id = try await signIn()
		let inbox = Folder.role(role: "inbox")
		try await core.sync(accountId: id)
		try await eventually("all mail is stored") { try core.messageCount(accountId: id, folder: inbox) == 130 }
		try deliver("from years ago", date: Date(timeIntervalSince1970: 1_448_800_000))
		try tell("remove", "INBOX", "120")
		try await core.syncQuick(accountId: id)
		let stored = try subjects(id, inbox)
		XCTAssertEqual(stored.count, 130)
		XCTAssertEqual(stored.last, "from years ago")
		XCTAssertTrue(stored.contains("mail 1"))
		XCTAssertFalse(stored.contains("mail 120"))
	}

	func testStoreFillsInTheBackground() async throws {
		for number in 1...330 { try deliver("mail \(number)") }
		let id = try await signIn()
		try await core.sync(accountId: id)
		try await eventually("all mail is stored") { try core.messageCount(accountId: id, folder: .role(role: "inbox")) == 330 }
	}

	func testReadingAndSearching() async throws {
		try deliver("Załącznik", body: "--b\r\nContent-Type: text/html\r\n\r\n<p>Unikalne słowo</p>\r\n--b\r\nContent-Type: application/pdf; name=a.pdf\r\nContent-Transfer-Encoding: base64\r\n\r\nQUJD\r\n--b--",
					headers: "Content-Type: multipart/mixed; boundary=b\r\n")
		try deliver("other")
		let id = try await signIn()
		try await core.sync(accountId: id)
		let detail = try await core.loadMessage(accountId: id, messageId: "m/INBOX:1")
		XCTAssertEqual(detail.html.trimmed, "<p>Unikalne słowo</p>")
		XCTAssertTrue(detail.summary.hasAttachment)
		let path = try await core.downloadAttachment(accountId: id, attachment: detail.attachments[0])
		XCTAssertEqual(try String(contentsOfFile: path, encoding: .utf8), "ABC")
		XCTAssertEqual(URL(filePath: path).lastPathComponent, "a.pdf")
		let original = try await core.downloadAttachment(accountId: id, attachment: Attachment(blobId: "m/INBOX:1#raw", name: "x.eml", mimeType: "message/rfc822", size: 0))
		XCTAssertTrue(try String(contentsOfFile: original, encoding: .utf8).hasPrefix("From: Ann"))
		XCTAssertEqual(try core.search(accountId: id, query: "unikal ann", limit: 10).map(\.id), ["m/INBOX:1"])
		let found = try await core.searchServer(accountId: id, query: "słowo", limit: 10)
		XCTAssertEqual(found.map(\.id), ["m/INBOX:1"])
		XCTAssertEqual(try core.suggestContacts(accountId: id, prefix: "an", limit: 5).map(\.email), ["ann@example.com"])
		do { _ = try await core.loadMessage(accountId: id, messageId: "m/INBOX:99"); XCTFail() } catch CoreError.NotFound {}
	}

	func testActions() async throws {
		for name in ["a", "b", "c"] { try deliver(name) }
		let id = try await signIn(), inbox = Folder.role(role: "inbox"), trash = Folder.role(role: "trash")
		try await core.sync(accountId: id)
		try core.setSeen(accountId: id, messageIds: ["m/INBOX:1", "m/INBOX:2"], seen: true)
		try core.setFlagged(accountId: id, messageIds: ["m/INBOX:1"], flagged: true)
		XCTAssertEqual(try core.unreadCount(accountId: id, folder: inbox), 1)
		XCTAssertEqual(try subjects(id, .starred), ["a"])
		XCTAssertEqual(try core.deleteMessages(accountId: id, messageIds: ["m/INBOX:2"]), 0)
		XCTAssertEqual(try subjects(id, trash), ["b"])
		XCTAssertEqual(try core.moveMessages(accountId: id, messageIds: ["m/INBOX:3"], target: .mailbox(id: "m/Archiwum")), 1)
		try await eventually("the server follows") {
			let state = try tell("dump")
			return state.folders["INBOX"]?.map(\.flags) == [["\\Flagged", "\\Seen"]] && state.folders["[Gmail]/Kosz"]?.count == 1 && state.folders["Archiwum"]?.count == 1
		}
		try await core.sync(accountId: id)
		XCTAssertEqual(try subjects(id, trash), ["b"], "The moved row is replaced by the server's")
		XCTAssertEqual(try core.deleteMessages(accountId: id, messageIds: ["m/[Gmail]/Kosz:1"]), 1)
		try await eventually("it is gone for good") { try tell("dump").folders["[Gmail]/Kosz"]?.isEmpty == true }
	}

	func testSending() async throws {
		let id = try await signIn()
		try await core.sync(accountId: id)
		let file = folder.appending(path: "umowa.txt")
		try Data("treść".utf8).write(to: file)
		var message = OutgoingMessage(identityId: "imap", to: [EmailAddress(name: "Ewa", email: "ewa@example.com")], cc: [], bcc: [EmailAddress(name: nil, email: "ukryty@example.com")],
									  subject: "Szkic", html: "<p>.kropka</p>", inReplyTo: nil, references: [],
									  attachments: [OutgoingAttachment(filePath: file.path, blobId: nil, name: "umowa.txt", mimeType: "text/plain", size: 6)], replacesDraftId: nil)
		try core.saveDraft(accountId: id, message: message)
		try FileManager.default.removeItem(at: file)
		try await eventually("the draft is stored") { try core.messages(accountId: id, folder: .role(role: "drafts"), offset: 0, limit: 5).first != nil }
		let draft = try await core.draftTemplate(accountId: id, messageId: "m/Drafts:1")
		XCTAssertEqual(draft.to, message.to)
		XCTAssertEqual(draft.attachments.map(\.name), ["umowa.txt"])

		// The attachment now comes from the stored draft, which the sent message replaces.
		message.subject = "Wysłane"
		message.attachments = draft.attachments
		message.replacesDraftId = draft.replacesDraftId
		try core.send(accountId: id, message: message)
		try await eventually("it is sent and filed") {
			let state = try tell("dump")
			return state.sent.count == 1 && state.folders[sentFolder]?.count == 1 && state.folders["Drafts"]?.isEmpty == true
		}
		let sent = try XCTUnwrap(try tell("dump").sent.first)
		XCTAssertEqual(sent.from, "<jan@example.com>")
		XCTAssertEqual(Set(sent.to), ["<ewa@example.com>", "<ukryty@example.com>"])
		XCTAssertFalse(sent.raw.contains("ukryty"))
		let parsed = MIMEMessage(Array(sent.raw.utf8))
		XCTAssertEqual(parsed.plainText.trimmed, ".kropka")
		XCTAssertEqual(parsed.bytes(parsed.attachments[0]), Array("treść".utf8))
		try await eventually("the outbox is empty") { try core.outbox(accountId: id).isEmpty && events.all.contains(.messageSent(accountId: id, subject: "Wysłane")) }
	}

	func testFailedSends() async throws {
		let id = try await signIn()
		try await core.sync(accountId: id)
		func message(_ to: String) -> OutgoingMessage {
			OutgoingMessage(identityId: "imap", to: [EmailAddress(name: nil, email: to)], cc: [], bcc: [], subject: "x", html: "x", inReplyTo: nil, references: [], attachments: [], replacesDraftId: nil)
		}
		XCTAssertThrowsError(try core.send(accountId: id, message: message("nonsense")))
		try core.send(accountId: id, message: message("refused@example.com"))
		try await eventually("the refusal shows") { try core.outbox(accountId: id).first?.error?.contains("550") == true }

		// The connection breaks before the server confirms: it must not be sent again by itself.
		try tell("drop")
		try core.send(accountId: id, message: message("ewa@example.com"))
		try await eventually("the doubt shows") { try core.outbox(accountId: id).contains { $0.error?.contains("may have been sent") == true } }
		try await core.sync(accountId: id)
		try await core.sync(accountId: id)
		XCTAssertEqual(try tell("dump").sent.count, 0)
	}

	func testFolders() async throws {
		let id = try await signIn()
		try await core.sync(accountId: id)
		try await core.createFolder(accountId: id, parentId: nil, name: "Zażółć")
		let created = try XCTUnwrap(try core.mailboxes(accountId: id).first { $0.name == "Zażółć" })
		try await core.createFolder(accountId: id, parentId: created.id, name: "Środek")
		let inner = try XCTUnwrap(try core.mailboxes(accountId: id).first { $0.name == "Zażółć / Środek" })
		try await core.renameFolder(accountId: id, mailboxId: inner.id, name: "Nowy & lepszy")
		let renamed = try XCTUnwrap(try core.mailboxes(accountId: id).first { $0.name == "Zażółć / Nowy & lepszy" })
		try await core.deleteFolder(accountId: id, mailboxId: renamed.id)
		XCTAssertFalse(try core.mailboxes(accountId: id).contains { $0.name.contains("lepszy") })
		do { try await core.createFolder(accountId: id, parentId: nil, name: "a/b"); XCTFail() } catch CoreError.InvalidInput {}
		do { try await core.createFolder(accountId: id, parentId: nil, name: "Zażółć"); XCTFail() } catch CoreError.Server {}
	}

	func testPush() async throws {
		try deliver("old")
		let id = try await signIn()
		try await core.sync(accountId: id)
		XCTAssertTrue(core.startPush(accountId: id))
		try await Task.sleep(for: .seconds(1))
		for subject in ["one", "two"] {
			try deliver(subject)
			try await eventually("\(subject) is announced") { events.newMail.last == subject }
		}
		XCTAssertEqual(Set(try subjects(id, .role(role: "inbox"))), ["old", "one", "two"])
	}

	func testSignOut() async throws {
		try deliver("x")
		let id = try await signIn()
		try await core.sync(accountId: id)
		try core.signOut(accountId: id)
		XCTAssertEqual(try core.accounts(), [])
		XCTAssertNil(keychain.load(accountId: id))
		XCTAssertEqual(try core.messageCount(accountId: id, folder: .role(role: "inbox")), 0)
	}
}
