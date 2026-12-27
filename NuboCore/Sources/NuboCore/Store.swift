import Foundation

/// A message row as received from the server.
struct StoredMessage: Equatable {
	var summary: MessageSummary
	var size: Int64
}

struct StoredBody {
	var html = ""
	var hasRemoteContent = false
	var to: [EmailAddress] = []
	var cc: [EmailAddress] = []
	var replyTo: [EmailAddress] = []
	var attachments: [Attachment] = []
	/// The message's Message-ID, without angle brackets.
	var messageID: String?
	var references: [String] = []
}

struct PendingAction {
	var seq: Int64
	var clientID: String
	var kind: String
	var payload: String
	var attempts: UInt32
	var lastError: String?
	var summary: String
}

/// The SQLite store. The engine owns the database; the interface only sees paged rows.
///
/// Two connections in WAL mode: writes made by a sync never block the reads of a list.
final class Store: @unchecked Sendable {
	private let writer: Database
	private let reader: Database
	private let writeLock = NSLock()
	private let readLock = NSLock()

	/// Bodies are indexed for search up to this many characters each.
	private static let indexedCharacters = 100_000
	private static let columns =
		"id, thread_id, mailbox_id, from_name, from_email, subject, preview, received_at, seen, flagged, has_attachment, to_display"

	init(path: String) throws {
		let database = try Database(path: path)
		let version = Int(try database.first("PRAGMA user_version") { $0.int(0) } ?? 0)
		if version < schemaSteps.count {
			for (index, step) in schemaSteps.enumerated().dropFirst(version) {
				try database.transaction { try database.script("\(step)\nPRAGMA user_version = \(index + 1);") }
			}
			// Bodies cached before they were searchable are read again, which indexes them.
			if version < 8 { try database.script("DELETE FROM bodies;") }
		}
		writer = database
		reader = try Database(path: path)
	}

	private func read<T>(_ work: (Database) throws -> T) throws -> T { try readLock.withLock { try work(reader) } }
	@discardableResult
	private func write<T>(_ work: (Database) throws -> T) throws -> T { try writeLock.withLock { try work(writer) } }
	@discardableResult
	private func writeAll<T>(_ work: (Database) throws -> T) throws -> T {
		try writeLock.withLock { try writer.transaction { try work(writer) } }
	}

	private static func summary(_ row: Row) -> MessageSummary {
		MessageSummary(
			id: row.text(0), threadId: row.text(1), mailboxId: row.text(2), fromName: row.text(3), fromEmail: row.text(4),
			toDisplay: row.text(11), subject: row.text(5), preview: row.text(6), receivedAt: row.int(7),
			seen: row.bool(8), flagged: row.bool(9), hasAttachment: row.bool(10))
	}

	// MARK: Accounts

	func insertAccount(id: String, email: String, serverURL: String, config: MailServerConfig, authKind: String) throws {
		let json = try JSON.encode(config)
		try write {
			try $0.run("""
				INSERT INTO accounts (id, email, display_name, server_url, session_url, api_url, download_url, jmap_account_id, created_at,
					upload_url, protocol, mail_config, auth_kind)
				VALUES (?1, ?2, ?2, ?3, '', '', '', '', ?4, '', 'imap', ?5, ?6)
				ON CONFLICT (id) DO UPDATE SET display_name = excluded.display_name, server_url = excluded.server_url,
					protocol = 'imap', mail_config = excluded.mail_config, auth_kind = excluded.auth_kind
				""", [id, email, serverURL, unixNow(), json, authKind])
		}
	}

	/// The saved accounts. Accounts of servers this app no longer speaks to (JMAP) stay out of it.
	func accounts() throws -> [Account] {
		try read {
			try $0.query("SELECT id, email, display_name, server_url FROM accounts WHERE protocol = 'imap' ORDER BY created_at") {
				Account(id: $0.text(0), email: $0.text(1), displayName: $0.text(2), serverUrl: $0.text(3))
			}
		}
	}

	func hasAccount(_ id: String) -> Bool { (try? read { try $0.exists("SELECT 1 FROM accounts WHERE id = ?1", [id]) }) ?? false }

	/// The address, server settings and kind of sign-in (`app_password` or `oauth`) of an account.
	func connection(_ account: String) throws -> (email: String, config: MailServerConfig, authKind: String) {
		let row = try read {
			try $0.first("SELECT email, mail_config, auth_kind FROM accounts WHERE id = ?1", [account]) { ($0.text(0), $0.optionalText(1), $0.text(2)) }
		}
		guard let row else { throw CoreError.NotFound(message: t("Account not found", "Nie znaleziono konta")) }
		guard let config = JSON.decode(MailServerConfig.self, row.1) else {
			throw CoreError.NotFound(message: t("This account has no mail server settings", "To konto nie ma ustawień serwera poczty"))
		}
		return (row.0, config, row.2)
	}

	func findAccount(email: String, serverURL: String) throws -> String? {
		try read { try $0.first("SELECT id FROM accounts WHERE lower(email) = lower(?1) AND server_url = ?2", [email, serverURL]) { $0.text(0) } }
	}

	func deleteAccount(_ account: String) throws {
		try writeAll {
			try $0.run("DELETE FROM bodies WHERE account_id = ?1", [account])
			// Mailboxes, messages, identities and actions go with it.
			try $0.run("DELETE FROM accounts WHERE id = ?1", [account])
		}
	}

	func replaceIdentities(_ account: String, _ identities: [Identity]) throws {
		try writeAll { db in
			try db.run("DELETE FROM identities WHERE account_id = ?1", [account])
			for identity in identities {
				try db.run("INSERT OR REPLACE INTO identities (account_id, id, name, email) VALUES (?1, ?2, ?3, ?4)", [account, identity.id, identity.name, identity.email])
			}
		}
	}

	func identities(_ account: String) throws -> [Identity] {
		try read {
			try $0.query("SELECT id, name, email FROM identities WHERE account_id = ?1 ORDER BY email", [account]) {
				Identity(id: $0.text(0), name: $0.text(1), email: $0.text(2))
			}
		}
	}

	// MARK: Mailboxes

	func mailboxes(_ account: String) throws -> [Mailbox] {
		try read {
			try $0.query("""
				SELECT id, account_id, name, parent_id, role, sort_order, total_emails, unread_emails
				FROM mailboxes WHERE account_id = ?1 ORDER BY sort_order, name
				""", [account]) {
				Mailbox(id: $0.text(0), accountId: $0.text(1), name: $0.text(2), parentId: $0.optionalText(3), role: $0.optionalText(4),
						sortOrder: $0.count(5), totalEmails: $0.count(6), unreadEmails: $0.count(7))
			}
		}
	}

	func replaceMailboxes(_ account: String, _ mailboxes: [Mailbox]) throws {
		try writeAll { db in
			let keep = Set(mailboxes.map(\.id))
			for id in try db.query("SELECT id FROM mailboxes WHERE account_id = ?1", [account], { $0.text(0) }) where !keep.contains(id) {
				try db.run("DELETE FROM mailboxes WHERE account_id = ?1 AND id = ?2", [account, id])
			}
			for box in mailboxes {
				try db.run("""
					INSERT INTO mailboxes (account_id, id, name, parent_id, role, sort_order, total_emails, unread_emails)
					VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)
					ON CONFLICT (account_id, id) DO UPDATE SET name = excluded.name, parent_id = excluded.parent_id,
						role = excluded.role, sort_order = excluded.sort_order, total_emails = excluded.total_emails,
						unread_emails = excluded.unread_emails
					""", [account, box.id, box.name, box.parentId, box.role, box.sortOrder, box.totalEmails, box.unreadEmails])
			}
			try db.run("DELETE FROM messages WHERE account_id = ?1 AND mailbox_id NOT IN (SELECT id FROM mailboxes WHERE account_id = ?1)", [account])
			try Self.keepPendingUnread(db, account, only: nil)
		}
	}

	/// Updates the counts of one mailbox without touching the rest.
	func setCounts(_ account: String, mailbox: String, total: UInt32, unread: UInt32) throws {
		try writeAll {
			try $0.run("UPDATE mailboxes SET total_emails = ?3, unread_emails = ?4 WHERE account_id = ?1 AND id = ?2", [account, mailbox, total, unread])
			try Self.keepPendingUnread($0, account, only: mailbox)
		}
	}

	/// The server's unread counts do not include a read or unread mark still waiting in the queue, so
	/// writing them as they are would undo it on screen until the next sync. This puts those marks back.
	private static func keepPendingUnread(_ db: Database, _ account: String, only: String?) throws {
		let payloads = try db.query("SELECT payload FROM actions WHERE account_id = ?1 AND kind = 'keywords'", [account]) { $0.text(0) }
		for action in payloads.compactMap({ JSON.decode(KeywordAction.self, $0) }) where action.keyword == "$seen" {
			for id in action.ids {
				let row = try db.first("SELECT mailbox_id, seen FROM messages WHERE account_id = ?1 AND id = ?2", [account, id]) { ($0.text(0), $0.bool(1)) }
				// Only a message that still shows the pending mark: a later action may have changed it.
				guard let (mailbox, seen) = row, seen == action.value, only == nil || only == mailbox else { continue }
				try adjust(db, account, mailbox, unread: action.value ? -1 : 1, total: 0)
			}
		}
	}

	private static func adjust(_ db: Database, _ account: String, _ mailbox: String, unread: Int, total: Int) throws {
		try db.run("""
			UPDATE mailboxes SET unread_emails = max(0, unread_emails + ?3), total_emails = max(0, total_emails + ?4)
			WHERE account_id = ?1 AND id = ?2
			""", [account, mailbox, unread, total])
	}

	func mailboxIDs(_ account: String, in folder: Folder) throws -> [String] {
		switch folder {
		case .mailbox(let id): [id]
		case .starred: []
		case .role(let role): try read { try $0.query("SELECT id FROM mailboxes WHERE account_id = ?1 AND role = ?2", [account, role]) { $0.text(0) } }
		}
	}

	func role(_ account: String, ofMailbox mailbox: String) throws -> String? {
		try read { try $0.first("SELECT role FROM mailboxes WHERE account_id = ?1 AND id = ?2", [account, mailbox]) { $0.optionalText(0) } } ?? nil
	}

	/// The mailbox with `role` under the same address as `mailbox`.
	func sibling(_ account: String, of mailbox: String, role: String) throws -> String? {
		try read {
			try $0.first("""
				SELECT s.id FROM mailboxes m JOIN mailboxes s ON s.account_id = m.account_id
					AND s.parent_id IS coalesce(m.parent_id, m.id) AND s.role = ?3
				WHERE m.account_id = ?1 AND m.id = ?2
				""", [account, mailbox, role]) { $0.text(0) }
		}
	}

	// MARK: Lists and counts

	/// The condition (after `account_id = ?1`) selecting a folder, and its one parameter.
	private static func clause(_ folder: Folder) -> (sql: String, value: String?) {
		switch folder {
		case .role(let role): ("mailbox_id IN (SELECT id FROM mailboxes WHERE account_id = ?1 AND role = ?2)", role)
		case .mailbox(let id): ("mailbox_id = ?2", id)
		case .starred: ("flagged = 1", nil)
		}
	}

	func messages(_ account: String, folder: Folder, unreadOnly: Bool = false, offset: UInt32 = 0, limit: UInt32) throws -> [MessageSummary] {
		let (sql, value) = Self.clause(folder)
		return try read {
			try $0.query("""
				SELECT \(Self.columns) FROM messages WHERE account_id = ?1 AND \(sql)\(unreadOnly ? " AND seen = 0" : "")
				ORDER BY received_at DESC, id LIMIT ?3 OFFSET ?4
				""", [account, value ?? "", limit, offset], Self.summary)
		}
	}

	func count(_ account: String, folder: Folder, unreadOnly: Bool = false) throws -> UInt32 {
		let (sql, value) = Self.clause(folder)
		return try read {
			try $0.first("SELECT count(*) FROM messages WHERE account_id = ?1 AND \(sql)\(unreadOnly ? " AND seen = 0" : "")",
						 value.map { [account, $0] } ?? [account]) { $0.count(0) }
		} ?? 0
	}

	func localCount(_ account: String, mailbox: String) throws -> UInt32 { try count(account, folder: .mailbox(id: mailbox)) }

	/// The unread count the server reported: exact even for mail outside the synced window.
	func serverUnread(_ account: String, folder: Folder) throws -> UInt32 {
		switch folder {
		case .starred: try count(account, folder: folder, unreadOnly: true)
		case .role(let role):
			try read { try $0.first("SELECT coalesce(sum(unread_emails), 0) FROM mailboxes WHERE account_id = ?1 AND role = ?2", [account, role]) { $0.count(0) } } ?? 0
		case .mailbox(let id):
			try read { try $0.first("SELECT unread_emails FROM mailboxes WHERE account_id = ?1 AND id = ?2", [account, id]) { $0.count(0) } } ?? 0
		}
	}

	/// Search over sender, subject, preview and the cached bodies. Every word must match somewhere in
	/// a message; the words are matched on their own, so they need not share a field.
	func search(_ account: String, query: String, limit: UInt32) throws -> [MessageSummary] {
		let terms = Self.searchTerms(query)
		guard !terms.isEmpty else { return [] }
		var sql = "SELECT \(Self.columns) FROM messages WHERE account_id = ?1"
		for index in terms.indices {
			sql += """
				 AND pk IN (SELECT rowid FROM messages_fts WHERE messages_fts MATCH ?\(index + 2)
				 UNION SELECT rowid FROM bodies_fts WHERE bodies_fts MATCH ?\(index + 2))
				"""
		}
		sql += " ORDER BY received_at DESC LIMIT ?\(terms.count + 2)"
		return try read { try $0.query(sql, [account] + terms + [limit], Self.summary) }
	}

	/// The words of a search as quoted FTS5 prefix terms (at most six).
	static func searchTerms(_ input: String) -> [String] {
		input.split(whereSeparator: \.isWhitespace)
			.map { $0.filter { $0 != "\"" && $0 != "\0" } }
			.filter { !$0.isEmpty }.prefix(6).map { "\"\($0)\"*" }
	}

	/// Addresses seen as senders, most used first, for recipient completion.
	func suggestContacts(_ account: String, prefix: String, limit: UInt32) throws -> [EmailAddress] {
		let prefix = prefix.trimmed.lowercased().filter { $0 != "%" && $0 != "_" }
		guard !prefix.isEmpty else { return [] }
		return try read {
			try $0.query("""
				SELECT from_email, max(from_name), count(*) AS uses FROM messages
				WHERE account_id = ?1 AND from_email != ''
					AND (lower(from_email) LIKE ?2 || '%' OR lower(from_name) LIKE ?2 || '%' OR lower(from_name) LIKE '% ' || ?2 || '%')
				GROUP BY lower(from_email) ORDER BY uses DESC, from_email LIMIT ?3
				""", [account, prefix, limit]) { EmailAddress(name: $0.text(1).isEmpty ? nil : $0.text(1), email: $0.text(0)) }
		}
	}

	// MARK: Messages

	func summary(_ account: String, _ id: String) throws -> MessageSummary? {
		try read { try $0.first("SELECT \(Self.columns) FROM messages WHERE account_id = ?1 AND id = ?2", [account, id], Self.summary) }
	}

	func messageIDs(_ account: String, mailbox: String) throws -> [String] {
		try read { try $0.query("SELECT id FROM messages WHERE account_id = ?1 AND mailbox_id = ?2", [account, mailbox]) { $0.text(0) } }
	}

	/// Full rows for `ids`, so a sync can change a few fields and store them again.
	func storedMessages(_ account: String, _ ids: some Sequence<String>) throws -> [StoredMessage] {
		try read { db in
			try ids.compactMap { id in
				try db.first("SELECT \(Self.columns), size FROM messages WHERE account_id = ?1 AND id = ?2", [account, id]) {
					StoredMessage(summary: Self.summary($0), size: $0.int(12))
				}
			}
		}
	}

	/// Stores server rows. Messages with a queued flag change or move keep their local state until the
	/// queue is sent, and messages deleted here are not brought back, so a sync never undoes what the
	/// person just did.
	func upsert(_ account: String, _ rows: [StoredMessage]) throws {
		guard !rows.isEmpty else { return }
		try writeAll { db in
			let queued = try db.query("SELECT kind, payload FROM actions WHERE account_id = ?1 AND kind IN ('keywords', 'move', 'destroy')", [account]) { ($0.text(0), $0.text(1)) }
			var pending: Set<String> = [], destroyed: Set<String> = []
			for (kind, payload) in queued {
				switch kind {
				case "keywords": pending.formUnion(JSON.decode(KeywordAction.self, payload)?.ids ?? [])
				case "move": pending.formUnion(MoveAction(payload)?.moves.keys.map { $0 } ?? [])
				default: destroyed.formUnion(JSON.decode(DestroyAction.self, payload)?.ids ?? [])
				}
			}
			for row in rows where !destroyed.contains(row.summary.id) {
				let m = row.summary
				try db.run("""
					INSERT INTO messages (account_id, id, thread_id, mailbox_id, from_name, from_email, subject, preview,
						received_at, seen, flagged, has_attachment, size, to_display)
					VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?15)
					ON CONFLICT (account_id, id) DO UPDATE SET thread_id = excluded.thread_id,
						from_name = excluded.from_name, from_email = excluded.from_email, subject = excluded.subject,
						preview = excluded.preview, received_at = excluded.received_at,
						mailbox_id = CASE WHEN ?14 THEN messages.mailbox_id ELSE excluded.mailbox_id END,
						seen = CASE WHEN ?14 THEN messages.seen ELSE excluded.seen END,
						flagged = CASE WHEN ?14 THEN messages.flagged ELSE excluded.flagged END,
						has_attachment = excluded.has_attachment, size = excluded.size, to_display = excluded.to_display
					WHERE messages.thread_id IS NOT excluded.thread_id OR messages.mailbox_id IS NOT excluded.mailbox_id
						OR messages.subject IS NOT excluded.subject OR messages.preview IS NOT excluded.preview
						OR messages.from_name IS NOT excluded.from_name OR messages.from_email IS NOT excluded.from_email
						OR messages.received_at IS NOT excluded.received_at
						OR messages.seen IS NOT excluded.seen OR messages.flagged IS NOT excluded.flagged
						OR messages.has_attachment IS NOT excluded.has_attachment OR messages.to_display IS NOT excluded.to_display
					""", [account, m.id, m.threadId, m.mailboxId, m.fromName, m.fromEmail, m.subject, m.preview, m.receivedAt,
						  m.seen, m.flagged, m.hasAttachment, row.size, pending.contains(m.id), m.toDisplay])
			}
		}
	}

	/// Drops the folder's mail numbered `from` or higher that is not in `keep`. Mail moved here keeps the
	/// number of its old folder until the server's copy is read; of that, what came at `since` or later goes.
	func prune(_ account: String, mailbox: String, keep: Set<UInt32>, from: UInt32, since: Int64) throws {
		try writeAll { db in
			let local = try db.query("SELECT id, received_at FROM messages WHERE account_id = ?1 AND mailbox_id = ?2", [account, mailbox]) { ($0.text(0), $0.int(1)) }
			for (id, receivedAt) in local {
				let isGone = if let own = MailID.split(id), own.mailbox == mailbox { own.uid >= from && !keep.contains(own.uid) } else { receivedAt >= since }
				if isGone { try Self.remove(db, account, id) }
			}
		}
	}

	private static func remove(_ db: Database, _ account: String, _ id: String) throws {
		// The body goes first: its trigger finds the search row through the message.
		try db.run("DELETE FROM bodies WHERE account_id = ?1 AND id = ?2", [account, id])
		try db.run("DELETE FROM messages WHERE account_id = ?1 AND id = ?2", [account, id])
	}

	func remove(_ account: String, _ ids: [String]) throws {
		try writeAll { db in for id in ids { try Self.remove(db, account, id) } }
	}

	// MARK: Bodies

	func detail(_ account: String, _ id: String) throws -> MessageDetail? {
		guard let summary = try summary(account, id) else { return nil }
		return try read {
			try $0.first("""
				SELECT html, has_remote_content, to_json, cc_json, reply_to_json, attachments_json, message_id, references_json
				FROM bodies WHERE account_id = ?1 AND id = ?2
				""", [account, id]) { row in
				func list<T: Decodable>(_ column: Int32) -> [T] { JSON.decode([T].self, row.text(column)) ?? [] }
				return MessageDetail(
					summary: summary, to: list(2), cc: list(3), replyTo: list(4), html: row.text(0), hasRemoteContent: row.bool(1),
					attachments: list(5), messageId: row.optionalText(6), references: list(7))
			}
		}
	}

	func saveBody(_ account: String, _ id: String, _ body: StoredBody) throws {
		let values: [SQLValue?] = [
			account, id, body.html, body.hasRemoteContent, try JSON.encode(body.to), try JSON.encode(body.cc), try JSON.encode(body.replyTo),
			try JSON.encode(body.attachments), body.messageID, try JSON.encode(body.references), unixNow(),
		]
		let text = String(HTML.text(from: body.html).prefix(Self.indexedCharacters))
		try writeAll { db in
			try db.run("""
				INSERT INTO bodies (account_id, id, html, has_remote_content, to_json, cc_json, reply_to_json, attachments_json,
					message_id, references_json, fetched_at)
				VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11)
				ON CONFLICT (account_id, id) DO UPDATE SET html = excluded.html, has_remote_content = excluded.has_remote_content,
					to_json = excluded.to_json, cc_json = excluded.cc_json, reply_to_json = excluded.reply_to_json,
					attachments_json = excluded.attachments_json, message_id = excluded.message_id,
					references_json = excluded.references_json, fetched_at = excluded.fetched_at
				""", values)
			try db.run("DELETE FROM bodies_fts WHERE rowid = (SELECT pk FROM messages WHERE account_id = ?1 AND id = ?2)", [account, id])
			try db.run("INSERT INTO bodies_fts (rowid, text) SELECT pk, ?3 FROM messages WHERE account_id = ?1 AND id = ?2", [account, id, text])
		}
	}

	func hasBody(_ account: String, _ id: String) -> Bool {
		(try? read { try $0.exists("SELECT 1 FROM bodies WHERE account_id = ?1 AND id = ?2", [account, id]) }) ?? false
	}

	/// The newest inbox messages whose body is not cached yet. Very large ones wait until opened.
	func idsMissingBody(_ account: String, limit: Int) throws -> [String] {
		try read {
			try $0.query("""
				SELECT m.id FROM messages m
				WHERE m.account_id = ?1 AND m.size < 3000000
					AND m.mailbox_id IN (SELECT id FROM mailboxes WHERE account_id = ?1 AND role = 'inbox')
					AND NOT EXISTS (SELECT 1 FROM bodies b WHERE b.account_id = m.account_id AND b.id = m.id)
				ORDER BY m.received_at DESC LIMIT ?2
				""", [account, limit]) { $0.text(0) }
		}
	}

	// MARK: The action queue

	private static func enqueue(_ db: Database, _ account: String, _ clientID: String, _ kind: String, _ payload: String, _ summary: String = "") throws {
		try db.run("INSERT INTO actions (client_id, account_id, kind, payload, summary, created_at) VALUES (?1, ?2, ?3, ?4, ?5, ?6)",
				   [clientID, account, kind, payload, summary, unixNow()])
	}

	func enqueue(_ account: String, clientID: String, kind: String, payload: String, summary: String) throws {
		try write { try Self.enqueue($0, account, clientID, kind, payload, summary) }
	}

	/// Applies a flag change here and queues it for the server. Returns whether anything changed.
	func applyKeyword(_ account: String, _ action: KeywordAction) throws -> Bool {
		let column = action.keyword == "$seen" ? "seen" : "flagged"
		let payload = try JSON.encode(action)
		return try writeAll { db in
			var changed = false
			for id in action.ids {
				guard let mailbox = try db.first("SELECT mailbox_id FROM messages WHERE account_id = ?1 AND id = ?2 AND \(column) != ?3",
												 [account, id, action.value], { $0.text(0) }) else { continue }
				try db.run("UPDATE messages SET \(column) = ?3 WHERE account_id = ?1 AND id = ?2", [account, id, action.value])
				if column == "seen" { try Self.adjust(db, account, mailbox, unread: action.value ? -1 : 1, total: 0) }
				changed = true
			}
			if changed { try Self.enqueue(db, account, UUID().uuidString, "keywords", payload) }
			return changed
		}
	}

	private static func place(_ db: Database, _ account: String, _ id: String) throws -> (mailbox: String, unread: Int)? {
		try db.first("SELECT mailbox_id, seen FROM messages WHERE account_id = ?1 AND id = ?2", [account, id]) { ($0.text(0), $0.bool(1) ? 0 : 1) }
	}

	/// Moves messages here and queues the move on the server. Returns how many moved.
	func applyMove(_ account: String, _ action: MoveAction) throws -> UInt32 {
		let payload = try action.payload()
		return try writeAll { db in
			var changed: UInt32 = 0
			for (id, target) in action.moves {
				guard let (from, unread) = try Self.place(db, account, id), from != target else { continue }
				try db.run("UPDATE messages SET mailbox_id = ?3 WHERE account_id = ?1 AND id = ?2", [account, id, target])
				try Self.adjust(db, account, from, unread: -unread, total: -1)
				try Self.adjust(db, account, target, unread: unread, total: 1)
				changed += 1
			}
			if changed > 0 { try Self.enqueue(db, account, UUID().uuidString, "move", payload) }
			return changed
		}
	}

	/// Deletes messages here for good and queues it on the server. Returns how many went.
	func applyDestroy(_ account: String, _ action: DestroyAction) throws -> UInt32 {
		let payload = try JSON.encode(action)
		return try writeAll { db in
			var changed: UInt32 = 0
			for id in action.ids {
				guard let (mailbox, unread) = try Self.place(db, account, id) else { continue }
				try Self.remove(db, account, id)
				try Self.adjust(db, account, mailbox, unread: -unread, total: -1)
				changed += 1
			}
			if changed > 0 { try Self.enqueue(db, account, UUID().uuidString, "destroy", payload) }
			return changed
		}
	}

	func pendingActions(_ account: String) throws -> [PendingAction] {
		try read {
			try $0.query("SELECT seq, client_id, kind, payload, attempts, last_error, summary FROM actions WHERE account_id = ?1 ORDER BY seq", [account]) {
				PendingAction(seq: $0.int(0), clientID: $0.text(1), kind: $0.text(2), payload: $0.text(3), attempts: $0.count(4),
							  lastError: $0.optionalText(5), summary: $0.text(6))
			}
		}
	}

	func completeAction(_ seq: Int64) throws { try write { _ = try $0.run("DELETE FROM actions WHERE seq = ?1", [seq]) } }

	func failAction(_ seq: Int64, _ error: String) throws {
		try write { _ = try $0.run("UPDATE actions SET attempts = attempts + 1, last_error = ?2 WHERE seq = ?1", [seq, error]) }
	}

	/// Records the progress of a send, so a run after a crash does not repeat it.
	func updateAction(_ seq: Int64, payload: String) throws {
		try write { _ = try $0.run("UPDATE actions SET payload = ?2 WHERE seq = ?1", [seq, payload]) }
	}
}
