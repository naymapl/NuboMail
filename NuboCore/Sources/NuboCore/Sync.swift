import Foundation

// Ids: a mailbox is `m/<path>`, a message `<mailbox id>:<uid>`. One top-level "address" mailbox per
// account holds every folder. UIDVALIDITY is not tracked: a server that renumbers a folder needs the
// account added again.

enum MailID {
	static let address = "address"

	static func mailbox(_ path: String) -> String { "m/" + path }
	static func path(_ mailbox: String) -> String? { mailbox.hasPrefix("m/") ? String(mailbox.dropFirst(2)) : nil }
	static func message(_ mailbox: String, _ uid: UInt32) -> String { "\(mailbox):\(uid)" }

	static func split(_ message: String) -> (mailbox: String, uid: UInt32)? {
		guard let colon = message.lastIndex(of: ":"), let uid = UInt32(message[message.index(after: colon)...]) else { return nil }
		return (String(message[..<colon]), uid)
	}

	/// UIDs by mailbox.
	static func grouped(_ messages: some Sequence<String>) -> [String: [UInt32]] {
		var groups: [String: [UInt32]] = [:]
		for case let (mailbox, uid)? in messages.map(split) { groups[mailbox, default: []].append(uid) }
		return groups
	}
}

/// A logged-in connection per account, kept a short while for the next message to open.
final class SessionPool: @unchecked Sendable {
	private static let lifetime: TimeInterval = 150
	private let lock = NSLock()
	private var sessions: [String: (session: IMAPSession, since: Date)] = [:]

	func take(_ account: String) -> IMAPSession? {
		guard let (session, since) = lock.withLock({ sessions.removeValue(forKey: account) }) else { return nil }
		return -since.timeIntervalSinceNow < Self.lifetime ? session : nil
	}
	func put(_ account: String, _ session: IMAPSession) { lock.withLock { sessions[account] = (session, Date()) } }
	func forget(_ account: String) { lock.withLock { _ = sessions.removeValue(forKey: account) } }
}

/// Reads one account's mail into the store: the newest messages of every folder on each sync, older
/// ones on demand.
struct MailSync: Sendable {
	/// Messages of each folder re-read on every sync.
	static let window: UInt32 = 50
	/// Messages brought in at a time when scrolling back.
	static let page: UInt32 = 50
	/// Messages per request when filling the store in the background.
	static let backfillPage: UInt32 = 200
	/// Bytes read per message for the list: the headers and the start of the body.
	private static let summaryBytes = 6144
	/// For a message whose headers did not fit in that.
	private static let largeSummaryBytes = 256 * 1024
	/// Older mail is never announced, so opening the app after a while brings no burst of notifications.
	private static let announceWithin: Int64 = 2 * 24 * 3600
	/// Connections used next to the first one. Gmail allows about 15 per account.
	private static let extraConnections = 3
	private static let unreadLimit = 300

	let account: String
	let store: Store
	let email: String
	let config: MailServerConfig
	let auth: Auth
	let pool: SessionPool

	func connect() async throws -> IMAPSession { try await IMAPSession.connect(config, auth) }

	/// Runs `work` on a new connection and closes it properly.
	func withSession<T>(_ work: (IMAPSession) async throws -> T) async throws -> T {
		let session = try await connect()
		do {
			let result = try await work(session)
			await session.logout()
			return result
		} catch {
			session.close()
			throw error
		}
	}

	/// Runs `work` on the pooled connection, or on a new one if there is none or it has gone stale.
	private func withPooledSession<T>(_ work: (IMAPSession) async throws -> T) async throws -> T {
		if let pooled = pool.take(account) {
			do {
				let result = try await work(pooled)
				pool.put(account, pooled)
				return result
			} catch { pooled.close() }
		}
		let session = try await connect()
		do {
			let result = try await work(session)
			pool.put(account, session)
			return result
		} catch {
			session.close()
			throw error
		}
	}

	// MARK: Folders

	/// The role of a folder: what the server says first, then the names providers commonly use.
	static func role(_ path: String, _ attributes: Set<String>) -> String? {
		for (attribute, role) in [("\\sent", "sent"), ("\\drafts", "drafts"), ("\\trash", "trash"), ("\\junk", "junk"), ("\\archive", "archive"), ("\\all", "archive")]
		where attributes.contains(attribute) { return role }
		if path.uppercased() == "INBOX" { return "inbox" }
		switch FolderName.decode(path).split(whereSeparator: { $0 == "/" || $0 == "." }).last?.lowercased() {
		case "sent", "sent items", "sent mail", "sent messages", "wysłane", "elementy wysłane": return "sent"
		case "drafts", "draft", "kopie robocze", "wersje robocze", "szkice", "robocze": return "drafts"
		case "trash", "deleted items", "deleted messages", "bin", "kosz", "elementy usunięte": return "trash"
		case "junk", "spam", "junk email", "junk e-mail", "bulk mail", "bulk", "wiadomości-śmieci": return "junk"
		case "archive", "archives", "all mail", "archiwum": return "archive"
		default: return nil
		}
	}

	func mailboxes(_ session: IMAPSession) async throws -> [Mailbox] {
		// Folders that only hold others, and Gmail's views that repeat mail from elsewhere.
		let skipped: Set<String> = ["\\noselect", "\\nonexistent", "\\flagged", "\\important"]
		let folders = try await session.list("*").filter { $0.attributes.isDisjoint(with: skipped) }
		// One folder per role; a folder the server marks wins over one that is only named like it.
		var roles: [String: String] = [:]
		for marked in [true, false] {
			for folder in folders {
				guard let role = Self.role(marked ? "" : folder.path, folder.attributes), roles[role] == nil, !roles.values.contains(folder.path) else { continue }
				roles[role] = folder.path
			}
		}
		let order = ["inbox": 0, "drafts": 1, "sent": 2, "archive": 3, "junk": 4, "trash": 5] as [String: UInt32]
		var list = [Mailbox(id: MailID.address, accountId: account, name: email, parentId: nil, role: nil, sortOrder: 0, totalEmails: 0, unreadEmails: 0)]
		for folder in folders {
			var counts: (total: UInt32, unseen: UInt32) = (0, 0)
			do { counts = try await session.status(folder.path) } catch CoreError.Server { /* Unknown; reading the folder tells. */ }
			let role = roles.first { $0.value == folder.path }?.key
			let path = folder.delimiter.map { folder.path.components(separatedBy: $0).map(FolderName.decode).joined(separator: " / ") } ?? FolderName.decode(folder.path)
			list.append(Mailbox(id: MailID.mailbox(folder.path), accountId: account, name: role == "inbox" ? "Inbox" : path, parentId: MailID.address,
								role: role, sortOrder: role.flatMap { order[$0] } ?? 10, totalEmails: counts.total, unreadEmails: counts.unseen))
		}
		try store.replaceMailboxes(account, list)
		try store.replaceIdentities(account, [Self.identity(email)])
		return list
	}

	static func identity(_ email: String) -> Identity { Identity(id: "imap", name: "", email: email) }

	// MARK: Summaries

	/// A list row from the head of a message.
	static func summary(_ mailbox: String, _ fetched: FetchedMessage) -> StoredMessage {
		let message = MIMEMessage(fetched.body ?? []), headers = message.headers
		let id = MailID.message(mailbox, fetched.uid)
		let from = headers.addresses("from").first ?? headers.addresses("sender").first
		let to = headers.addresses("to")
		var toDisplay = to.prefix(3).map { $0.name ?? String($0.email.prefix { $0 != "@" }) }.joined(separator: ", ")
		if to.count > 3 { toDisplay += " +\(to.count - 3)" }
		let thread = headers.ids("references").first ?? headers.ids("in-reply-to").first ?? headers.ids("message-id").first
		// A date ahead of the arrival would pin the message to the top of the list.
		let arrived = fetched.internalDate ?? 0
		let sent = headers.date.flatMap { arrived > 0 && $0 > arrived + 86_400 ? nil : $0 }
		let preview = message.plainText.prefix(4000).split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(160)
		return StoredMessage(
			summary: MessageSummary(
				id: id, threadId: thread.map { "t/" + $0 } ?? id, mailboxId: mailbox, fromName: from?.name ?? "", fromEmail: from?.email ?? "",
				toDisplay: toDisplay, subject: headers.subject, preview: String(preview), receivedAt: sent ?? arrived, seen: fetched.seen, flagged: fetched.flagged,
				hasAttachment: message.rootType.main == "multipart" && message.rootType.sub == "mixed"),
			size: fetched.size)
	}

	/// Rows for `uids` of the open folder.
	private func summaries(_ session: IMAPSession, _ mailbox: String, _ uids: [UInt32]) async throws -> [StoredMessage] {
		var rows: [StoredMessage] = [], cut: [UInt32] = []
		func read(_ uids: [UInt32], _ bytes: Int, isLast: Bool) async throws {
			for chunk in uids.chunks(of: 100) {
				try await session.fetch(IMAPSession.set(chunk), "(UID FLAGS INTERNALDATE RFC822.SIZE BODY.PEEK[]<0.\(bytes)>)") { message in
					let body = message.body ?? []
					// Google's notifications carry several KB of signatures ahead of From and Subject.
					if !isLast, message.size > body.count, !Self.headersComplete(body) { cut.append(message.uid) } else { rows.append(Self.summary(mailbox, message)) }
				}
			}
		}
		try await read(uids, Self.summaryBytes, isLast: false)
		try await read(cut, Self.largeSummaryBytes, isLast: true)
		return rows
	}

	static func headersComplete(_ bytes: [UInt8]) -> Bool {
		var lineLength = 1
		for byte in bytes {
			if byte == 0x0A { if lineLength == 0 { return true }; lineLength = 0 } else if byte != 0x0D { lineLength += 1 }
		}
		return false
	}

	/// The sequence numbers of the `count` newest messages after skipping `skip`; they run oldest to newest.
	static func newestRange(_ exists: UInt32, skip: UInt32, count: UInt32) -> ClosedRange<UInt32>? {
		guard exists > skip else { return nil }
		let high = exists - skip
		return (high > count ? high - count + 1 : 1)...high
	}

	/// The newest UIDs of the open folder. A small request, where a search would list all of a large folder.
	private func newest(_ session: IMAPSession, _ exists: UInt32, skip: UInt32, count: UInt32) async throws -> [UInt32] {
		guard let range = Self.newestRange(exists, skip: skip, count: count) else { return [] }
		var uids: [UInt32] = []
		try await session.fetch("\(range.lowerBound):\(range.upperBound)", "(UID)", byUID: false) { uids.append($0.uid) }
		return uids.sorted(by: >)
	}

	// MARK: Syncing

	/// Re-reads the newest messages of one folder. Returns the unread inbox messages that just arrived.
	private func syncFolder(_ session: IMAPSession, _ mailbox: Mailbox, announce: Bool) async throws -> [StoredMessage] {
		guard let path = MailID.path(mailbox.id) else { return [] }
		let exists = try await session.select(path)
		let window = try await newest(session, exists, skip: 0, count: Self.window)
		let local = Set(try store.messageIDs(account, mailbox: mailbox.id))
		let known = window.filter { local.contains(MailID.message(mailbox.id, $0)) }
		var rows = try await summaries(session, mailbox.id, window.filter { !local.contains(MailID.message(mailbox.id, $0)) })

		var arrived: [StoredMessage] = []
		if announce, mailbox.role == "inbox" {
			let cutoff = unixNow() - Self.announceWithin
			// One stored under another folder was moved away here a moment ago; that is no news.
			arrived = try rows.filter { try !$0.summary.seen && $0.summary.receivedAt >= cutoff && store.summary(account, $0.summary.id) == nil }
		}
		if !known.isEmpty {
			var flags: [String: FetchedMessage] = [:]
			for chunk in known.chunks(of: 500) {
				try await session.fetch(IMAPSession.set(chunk), "(UID FLAGS)") { flags[MailID.message(mailbox.id, $0.uid)] = $0 }
			}
			var blank: [UInt32] = []
			for var row in try store.storedMessages(account, known.map { MailID.message(mailbox.id, $0) }) {
				// Stored blank by an earlier release that read too little of it.
				if row.summary.fromEmail.isEmpty, row.summary.subject.isEmpty, row.summary.preview.isEmpty, let id = MailID.split(row.summary.id) {
					blank.append(id.uid)
					continue
				}
				if let fetched = flags[row.summary.id], fetched.flags != nil {
					row.summary.seen = fetched.seen
					row.summary.flagged = fetched.flagged
				}
				rows.append(row)
			}
			rows += try await summaries(session, mailbox.id, blank)
		}
		try store.upsert(account, rows)
		// Within the window everything the server did not list is gone. The window goes by number: old mail
		// moved here lately is in it, so its dates say nothing about what else it covers.
		let isWhole = exists <= Self.window
		if isWhole || !window.isEmpty {
			try store.prune(account, mailbox: mailbox.id, keep: Set(window), from: isWhole ? 0 : window.min() ?? 0, since: isWhole ? .min : rows.map(\.summary.receivedAt).min() ?? .max)
		}
		return arrived
	}

	/// Syncs every folder: the inbox first, so it shows at once, then the rest over a few connections.
	func all(_ session: IMAPSession, _ mailboxes: [Mailbox], progress: @escaping @Sendable () -> Void, announce: @escaping @Sendable (StoredMessage) -> Void) async throws {
		let folders = mailboxes.filter { $0.parentId != nil }
		// The first sync fills an empty store; nothing in it is news.
		let isNews = try folders.contains { try store.localCount(account, mailbox: $0.id) > 0 }
		for inbox in folders where inbox.role == "inbox" {
			try await syncFolder(session, inbox, announce: isNews).forEach(announce)
			progress()
		}
		// Archives repeat mail from elsewhere and are the largest: they go last.
		let rest = folders.filter { $0.role != "inbox" }.sorted {
			($0.role == "archive" ? 1 : 0, $0.sortOrder) < ($1.role == "archive" ? 1 : 0, $1.sortOrder)
		}
		let queue = FolderQueue(rest)
		@Sendable func work(_ session: IMAPSession) async throws {
			while let folder = queue.next() {
				do { _ = try await syncFolder(session, folder, announce: false) } catch CoreError.Server { continue /* One unreadable folder does not stop the others. */ }
				progress()
			}
		}
		try await withThrowingTaskGroup(of: Void.self) { group in
			group.addTask { try await work(session) }
			for _ in 0..<min(Self.extraConnections, max(0, rest.count - 1)) {
				// A connection refused (too many of them) leaves its share to the others.
				group.addTask {
					guard let extra = try? await connect() else { return }
					do { try await work(extra) } catch { extra.close(); throw error }
					await extra.logout()
				}
			}
			try await group.waitForAll()
		}
	}

	private final class FolderQueue: @unchecked Sendable {
		private let lock = NSLock()
		private var folders: ArraySlice<Mailbox>
		init(_ folders: [Mailbox]) { self.folders = folders[...] }
		func next() -> Mailbox? { lock.withLock { folders.popFirst() } }
	}

	/// A light sync: only the inbox, on one connection.
	func inbox(_ session: IMAPSession, progress: () -> Void, announce: (StoredMessage) -> Void) async throws {
		for mailbox in try store.mailboxes(account) where mailbox.role == "inbox" && mailbox.parentId != nil {
			let isNews = try store.localCount(account, mailbox: mailbox.id) > 0
			guard let path = MailID.path(mailbox.id) else { continue }
			do {
				let counts = try await session.status(path)
				try store.setCounts(account, mailbox: mailbox.id, total: counts.total, unread: counts.unseen)
			} catch CoreError.Server { /* The counts wait for the next full sync. */ }
			try await syncFolder(session, mailbox, announce: isNews).forEach(announce)
			progress()
		}
	}

	/// Compares all stored mail of a folder with the server: mail read or deleted elsewhere after it
	/// left the window would otherwise never be looked at again.
	func reconcile(_ session: IMAPSession, _ mailbox: String) async throws {
		guard let path = MailID.path(mailbox) else { return }
		// Read before asking the server, so mail arriving meanwhile is not taken for deleted.
		let local = try store.messageIDs(account, mailbox: mailbox)
		guard !local.isEmpty else { return }
		let exists = try await session.select(path)
		var server: [String: (seen: Bool, flagged: Bool)] = [:]
		var low: UInt32 = 1
		while low <= exists {
			let high = min(low + 4999, exists)
			try await session.fetch("\(low):\(high)", "(UID FLAGS)", byUID: false) { server[MailID.message(mailbox, $0.uid)] = ($0.seen, $0.flagged) }
			low = high + 1
		}
		// A message moved here keeps its old id until the server's copy is read. While moves are
		// still queued it is all there is; afterwards it is a leftover.
		let moving = Set(try store.pendingActions(account).filter { $0.kind == "move" }.flatMap { MoveAction($0.payload)?.moves.keys.map { $0 } ?? [] })
		var changed: [StoredMessage] = [], gone: [String] = []
		for var row in try store.storedMessages(account, local) {
			guard let flags = server[row.summary.id] else {
				if !moving.contains(row.summary.id) { gone.append(row.summary.id) }
				continue
			}
			if flags.seen != row.summary.seen || flags.flagged != row.summary.flagged {
				row.summary.seen = flags.seen
				row.summary.flagged = flags.flagged
				changed.append(row)
			}
		}
		try store.upsert(account, changed)
		try store.remove(account, gone)
	}

	/// Brings the next older messages of the folder into the store. Returns how many came.
	func older(_ session: IMAPSession, _ mailbox: String, limit: UInt32) async throws -> UInt32 {
		guard let path = MailID.path(mailbox) else { return 0 }
		let exists = try await session.select(path)
		let uids = try await newest(session, exists, skip: try store.localCount(account, mailbox: mailbox), count: limit)
		let rows = try await summaries(session, mailbox, uids)
		try store.upsert(account, rows)
		return UInt32(rows.count)
	}

	func fetchOlder(_ folder: Folder) async throws -> UInt32 {
		let mailboxes = try store.mailboxIDs(account, in: folder)
		guard !mailboxes.isEmpty else { return 0 }
		return try await withSession { session in
			var count: UInt32 = 0
			for mailbox in mailboxes { count += try await older(session, mailbox, limit: Self.page) }
			return count
		}
	}

	/// Reads a folder's unread messages, however old, so the list matches the server's count.
	func fetchUnread(_ folder: Folder) async throws -> UInt32 {
		let mailboxes = try store.mailboxIDs(account, in: folder)
		guard !mailboxes.isEmpty else { return 0 }
		return try await withSession { session in
			var count = 0
			for mailbox in mailboxes {
				guard let path = MailID.path(mailbox) else { continue }
				try await session.select(path)
				let rows = try await summaries(session, mailbox, Array(try await session.search("UNSEEN").prefix(Self.unreadLimit)))
				try store.upsert(account, rows)
				count += rows.count
			}
			return UInt32(count)
		}
	}

	/// Searches the text of all mail on the server. What it finds is stored.
	func search(_ query: String, limit: Int) async throws -> [MessageSummary] {
		let folders = try store.mailboxes(account).filter { $0.parentId != nil && $0.role != "trash" && $0.role != "junk" }
		let found = try await withSession { session in
			var found: [StoredMessage] = [], failure: CoreError?, searched = false
			for folder in folders {
				guard let path = MailID.path(folder.id) else { continue }
				do {
					try await session.select(path)
					let rows = try await summaries(session, folder.id, Array(try await session.search("TEXT", text: query).prefix(limit)))
					try store.upsert(account, rows)
					found += rows
					searched = true
				} catch let error as CoreError {
					guard case .Server = error else { throw error }
					failure = error
				}
			}
			if let failure, !searched { throw failure }
			return found
		}
		return try found.sorted { $0.summary.receivedAt > $1.summary.receivedAt }.prefix(limit).compactMap { try store.summary(account, $0.summary.id) }
	}

	// MARK: Messages

	private static var gone: CoreError { .NotFound(message: t("This message no longer exists", "Ta wiadomość już nie istnieje")) }

	/// The whole message as the server has it.
	func raw(_ id: String) async throws -> [UInt8] {
		guard let (mailbox, uid) = MailID.split(id), let path = MailID.path(mailbox) else { throw Self.gone }
		let body = try await withPooledSession { session in
			var body: [UInt8]?
			try await session.select(path)
			try await session.fetch("\(uid)", "(UID BODY.PEEK[])") { body = $0.body ?? body }
			return body
		}
		guard let body else { throw Self.gone }
		return body
	}

	/// Reads and caches the bodies of `ids`. Returns those the server gave.
	func bodies(_ ids: [String]) async throws -> Set<String> {
		try await withPooledSession { session in
			var stored: Set<String> = []
			for (mailbox, uids) in MailID.grouped(ids) {
				guard let path = MailID.path(mailbox) else { continue }
				do { try await session.select(path) } catch CoreError.Server { continue }
				for chunk in uids.chunks(of: 10) {
					try await session.fetch(IMAPSession.set(chunk), "(UID BODY.PEEK[])") { message in
						guard let raw = message.body else { return }
						let id = MailID.message(mailbox, message.uid)
						try store.saveBody(account, id, Self.body(id, raw))
						stored.insert(id)
					}
				}
			}
			return stored
		}
	}

	func load(_ id: String) async throws -> MessageDetail {
		try store.saveBody(account, id, Self.body(id, try await raw(id)))
		guard let detail = try store.detail(account, id) else { throw Self.gone }
		return detail
	}

	/// What is shown and cached of a message.
	static func body(_ id: String, _ raw: [UInt8]) -> StoredBody {
		let message = MIMEMessage(raw), headers = message.headers
		var html = message.html
		// Pictures inside the message go into its HTML, so they show without another request.
		var inlined: Set<Int> = []
		let pictures = message.attachments.enumerated().compactMap { index, part in message.contentID(part).map { (index, part, "cid:" + $0) } }
		// Longer ids first: one may be the beginning of another.
		for (index, part, reference) in pictures.sorted(by: { $0.2.count > $1.2.count }) where html.contains(reference) {
			let bytes = message.bytes(part)
			guard bytes.count <= 2 << 20 else { continue }
			html = html.replacingOccurrences(of: reference, with: "data:\(part.type.main)/\(part.type.sub);base64,\(Data(bytes).base64EncodedString())")
			inlined.insert(index)
		}
		var body = StoredBody()
		body.html = HTML.sanitize(html)
		body.hasRemoteContent = HTML.hasRemoteContent(body.html)
		body.to = headers.addresses("to")
		body.cc = headers.addresses("cc")
		body.replyTo = headers.addresses("reply-to")
		body.attachments = message.attachments.enumerated().filter { !inlined.contains($0.offset) }.map { index, part in
			Attachment(blobId: "\(id)#\(index)", name: message.fileName(part), mimeType: part.type.sub.isEmpty ? "application/octet-stream" : "\(part.type.main)/\(part.type.sub)",
					   size: UInt64(message.bytes(part).count))
		}
		body.messageID = headers.ids("message-id").first
		body.references = headers.ids("references")
		return body
	}

	/// The bytes `<message id>#<index>` names; `#raw` is the whole message.
	func attachment(_ blob: String) async throws -> [UInt8] {
		guard let hash = blob.lastIndex(of: "#") else { throw Self.gone }
		let raw = try await raw(String(blob[..<hash])), name = blob[blob.index(after: hash)...]
		if name == "raw" { return raw }
		let message = MIMEMessage(raw)
		guard let index = Int(name), message.attachments.indices.contains(index) else {
			throw CoreError.NotFound(message: t("This attachment is no longer available", "Ten załącznik nie jest już dostępny"))
		}
		return message.bytes(message.attachments[index])
	}

	// MARK: Changing folders

	static func cleanName(_ name: String, delimiter: String?) throws -> String {
		let name = name.trimmed
		if name.isEmpty { throw CoreError.InvalidInput(message: t("Enter a name.", "Wpisz nazwę.")) }
		if name.count > 80 { throw CoreError.InvalidInput(message: t("That name is too long.", "Ta nazwa jest za długa.")) }
		if name.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) {
			throw CoreError.InvalidInput(message: t("That name has characters a mail server won't accept.", "Ta nazwa zawiera znaki, których serwer nie przyjmie."))
		}
		if let delimiter, name.contains(delimiter) {
			throw CoreError.InvalidInput(message: t("The name can't contain \"\(delimiter)\".", "Nazwa nie może zawierać „\(delimiter)”."))
		}
		return FolderName.encode(name)
	}

	/// What separates folders in a path, if the server nests them at all.
	private func delimiter(_ session: IMAPSession) async throws -> String? { try await session.list("").first?.delimiter }

	func createFolder(under parent: String?, _ name: String) async throws {
		try await withSession { session in
			let delimiter = try await delimiter(session)
			var path = try Self.cleanName(name, delimiter: delimiter)
			if let parent = parent.flatMap(MailID.path) { path = parent + (delimiter ?? "/") + path }
			try await session.create(path)
			// So that it shows up in other mail programs too.
			try? await session.subscribe(path, true)
		}
	}

	/// Gives the folder another name in the same place.
	func renameFolder(_ mailbox: String, _ name: String) async throws {
		guard let old = MailID.path(mailbox) else { throw CoreError.InvalidInput(message: t("That folder can't be renamed.", "Nie można zmienić nazwy tego folderu.")) }
		try await withSession { session in
			let delimiter = try await delimiter(session)
			var path = try Self.cleanName(name, delimiter: delimiter)
			if let delimiter, let parent = old.range(of: delimiter, options: .backwards) { path = old[..<parent.upperBound] + path }
			guard path != old else { return }
			try await session.rename(old, to: path)
			try? await session.subscribe(old, false)
			try? await session.subscribe(path, true)
		}
	}

	func deleteFolder(_ mailbox: String) async throws {
		guard let path = MailID.path(mailbox) else { throw CoreError.InvalidInput(message: t("That folder can't be deleted.", "Nie można usunąć tego folderu.")) }
		try await withSession { session in
			try? await session.subscribe(path, false)
			try await session.deleteFolder(path)
		}
	}
}
