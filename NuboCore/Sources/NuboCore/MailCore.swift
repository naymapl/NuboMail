import Foundation

/// The mail engine: accounts, sync, the local store and the queue of changes. The interface reads
/// pages of rows from it and listens to its events. Network work runs in the background and is not
/// tied to the view that asked for it.
public final class MailCore: @unchecked Sendable {
	/// Messages per folder kept on this Mac unless the app says otherwise.
	private static let defaultDepth: UInt32 = 1000
	/// Newest inbox bodies read ahead after each sync.
	private static let readAhead = 100

	private let dataDir: URL
	private let store: Store
	private let credentials: CredentialStore
	private let pool = SessionPool()

	/// Guards everything below.
	private let lock = NSLock()
	private var listener: CoreListener?
	private var turns: [String: Turn] = [:]
	private var watchers: [String: Task<Void, Never>] = [:]
	/// Accounts whose background upkeep is running.
	private var upkeep: Set<String> = []
	/// Messages the server gave no body for, so reading ahead does not ask again.
	private var bodyMisses: Set<String> = []
	private var depth = defaultDepth
	/// When each folder's older mail was last compared with the server.
	private var reconciled: [String: Date] = [:]

	/// Opens (or creates) the store in `dataDir`.
	public init(dataDir: String, credentials: CredentialStore) throws {
		self.dataDir = URL(filePath: dataDir, directoryHint: .isDirectory)
		self.credentials = credentials
		do { try FileManager.default.createDirectory(at: self.dataDir, withIntermediateDirectories: true) } catch {
			throw CoreError.Storage(message: error.localizedDescription)
		}
		store = try Store(path: self.dataDir.appending(path: "mailflare.sqlite").path(percentEncoded: false))
	}

	public func setListener(listener: CoreListener?) { lock.withLock { self.listener = listener } }

	private func emit(_ event: CoreEvent) { lock.withLock { listener }?.onEvent(event: event) }

	/// Runs `work` apart from the caller's task, so closing a view does not cut a connection short.
	private func run<T: Sendable>(_ work: @escaping @Sendable () async throws -> T) async throws -> T {
		try await Task.detached(priority: .userInitiated) {
			do { return try await work() } catch let error as CoreError { throw error } catch { throw CoreError.Server(message: error.localizedDescription) }
		}.value
	}

	/// One sync or flush at a time per account.
	private func inTurn<T>(_ account: String, _ work: () async throws -> T) async throws -> T {
		let turn = lock.withLock {
			if let turn = turns[account] { return turn }
			let turn = Turn()
			turns[account] = turn
			return turn
		}
		await turn.take()
		defer { turn.give() }
		return try await work()
	}

	/// Server settings and a login that works: an access token about to expire is renewed here.
	private func mail(_ account: String) async throws -> MailSync {
		let (email, config, kind) = try store.connection(account)
		guard let secret = credentials.load(accountId: account) else {
			throw CoreError.Auth(message: t("Sign in again to continue.", "Zaloguj się ponownie, aby kontynuować."))
		}
		return MailSync(account: account, store: store, email: email, config: config,
						auth: kind == "oauth" ? .bearer(try await accessToken(account, secret)) : .password(secret), pool: pool)
	}

	private func accessToken(_ account: String, _ stored: String) async throws -> String {
		guard let secret = JSON.decode(OAuthSecret.self, stored) else {
			throw CoreError.Auth(message: t("Sign in again to continue.", "Zaloguj się ponownie, aby kontynuować."))
		}
		if secret.isFresh() { return secret.accessToken }
		return try await TokenRefresh.shared.token(account) { [credentials] in
			// Another request may have renewed it while this one waited.
			if let current = JSON.decode(OAuthSecret.self, credentials.load(accountId: account)), current.isFresh() { return current.accessToken }
			let renewed = try await OAuth.refresh(secret)
			guard credentials.save(accountId: account, secret: try JSON.encode(renewed)) else {
				throw CoreError.Storage(message: t("Couldn't save the sign-in to the Keychain", "Nie udało się zapisać logowania w Pęku kluczy"))
			}
			return renewed.accessToken
		}
	}

	// MARK: Accounts

	public func accounts() throws -> [Account] { try store.accounts() }

	/// Adds an account with a password, after trying the login on both servers. One of them may be left
	/// out (an empty host). Signing in again replaces the password.
	public func signInImap(email: String, password: String, config: MailServerConfig) async throws -> Account {
		try await run { [self] in
			let email = email.trimmed
			guard !email.isEmpty, !password.isEmpty else { throw CoreError.InvalidInput(message: t("Enter your email and password", "Wpisz adres e-mail i hasło")) }
			guard config.receives || config.sends else {
				throw CoreError.InvalidInput(message: t("Enter an incoming or outgoing server", "Wpisz serwer przychodzący albo wychodzący"))
			}
			return try await add(email, config, .password(password), secret: password, kind: "app_password")
		}
	}

	/// Adds an Outlook account with the address the browser sign-in ended on.
	public func signInOauth(email: String, client: OAuthClient, authorization: OAuthAuthorization, redirectUrl: String, config: MailServerConfig) async throws -> Account {
		try await run { [self] in
			let email = email.trimmed
			guard !email.isEmpty else { throw CoreError.InvalidInput(message: t("Enter your email", "Wpisz adres e-mail")) }
			let code = try OAuth.code(from: redirectUrl, state: authorization.state)
			let secret = try await OAuth.exchange(client, code: code, verifier: authorization.verifier)
			var config = config
			config.username = email
			return try await add(email, config, .bearer(secret.accessToken), secret: try JSON.encode(secret), kind: "oauth")
		}
	}

	private func add(_ email: String, _ config: MailServerConfig, _ auth: Auth, secret: String, kind: String) async throws -> Account {
		var config = config
		config.incoming.host = config.incoming.host.trimmed
		config.outgoing.host = config.outgoing.host.trimmed
		config.username = config.username.trimmed.isEmpty ? email : config.username.trimmed
		if config.receives { await (try IMAPSession.connect(config, auth)).logout() }
		if config.sends { try await SMTPClient.verify(config, auth) }
		let server = config.receives ? "imap://\(config.incoming.host)" : "smtp://\(config.outgoing.host)"
		let id = try store.findAccount(email: email, serverURL: server) ?? UUID().uuidString.lowercased()
		guard credentials.save(accountId: id, secret: secret) else {
			throw CoreError.Storage(message: t("Couldn't save the password to the Keychain", "Nie udało się zapisać hasła w Pęku kluczy"))
		}
		try store.insertAccount(id: id, email: email, serverURL: server, config: config, authKind: kind)
		try store.replaceIdentities(id, [MailSync.identity(email)])
		pool.forget(id)
		return Account(id: id, email: email, displayName: email, serverUrl: server)
	}

	/// Removes the account, its stored mail, its queue and its password from this Mac.
	public func signOut(accountId: String) throws {
		lock.withLock { watchers.removeValue(forKey: accountId) }?.cancel()
		pool.forget(accountId)
		for action in try store.pendingActions(accountId) { try? FileManager.default.removeItem(at: Flush.outbox(dataDir, action.clientID)) }
		try? FileManager.default.removeItem(at: dataDir.appending(path: "attachments/\(accountId)"))
		try store.deleteAccount(accountId)
		credentials.delete(accountId: accountId)
	}

	// MARK: Folders

	public func folderSupport(accountId: String) throws -> FolderSupport {
		let config = try store.connection(accountId).config
		let isGmail = config.incoming.host.trimmed.lowercased() == "imap.gmail.com"
		return FolderSupport(
			canCreate: config.receives, canRename: config.receives, canDelete: config.receives, noun: isGmail ? "label" : "folder",
			deleteNote: isGmail ? t("Messages keep their other labels and stay in All Mail.", "Wiadomości zachowają inne etykiety i zostaną w folderze Wszystkie.")
				: t("The messages in it are deleted too.", "Wiadomości z tego folderu też zostaną usunięte."))
	}

	/// Creates a folder inside `parentId`, or at the top.
	public func createFolder(accountId: String, parentId: String?, name: String) async throws {
		try await changeFolders(accountId) { try await $0.createFolder(under: parentId, name) }
	}
	/// Renames a folder. Its mail is read again: ids carry the path.
	public func renameFolder(accountId: String, mailboxId: String, name: String) async throws {
		try await changeFolders(accountId) { try await $0.renameFolder(mailboxId, name) }
	}
	/// Deletes a folder. `FolderSupport.deleteNote` says what happens to its mail.
	public func deleteFolder(accountId: String, mailboxId: String) async throws {
		try await changeFolders(accountId) { try await $0.deleteFolder(mailboxId) }
	}

	private func changeFolders(_ account: String, _ change: @escaping @Sendable (MailSync) async throws -> Void) async throws {
		try await run { [self] in
			try await inTurn(account) { try await change(try await mail(account)) }
			try await syncAll(account)
		}
	}

	public func mailboxes(accountId: String) throws -> [Mailbox] { try store.mailboxes(accountId) }

	// MARK: Lists

	/// One page of a folder, newest first.
	public func messages(accountId: String, folder: Folder, offset: UInt32, limit: UInt32) throws -> [MessageSummary] {
		try store.messages(accountId, folder: folder, offset: offset, limit: min(limit, 500))
	}
	/// Stored unread messages of a folder. `fetchUnread` brings in those not stored yet.
	public func unreadMessages(accountId: String, folder: Folder, limit: UInt32) throws -> [MessageSummary] {
		try store.messages(accountId, folder: folder, unreadOnly: true, limit: min(limit, 1000))
	}
	/// How many messages of the folder are stored.
	public func messageCount(accountId: String, folder: Folder) throws -> UInt32 { try store.count(accountId, folder: folder) }
	/// Unread messages as the server counts them, with local changes applied.
	public func unreadCount(accountId: String, folder: Folder) throws -> UInt32 { try store.serverUnread(accountId, folder: folder) }
	/// Searches stored mail.
	public func search(accountId: String, query: String, limit: UInt32) throws -> [MessageSummary] { try store.search(accountId, query: query, limit: min(limit, 500)) }

	/// Searches the server, for mail that is not stored. What it finds is stored.
	public func searchServer(accountId: String, query: String, limit: UInt32) async throws -> [MessageSummary] {
		let query = query.trimmed
		guard !query.isEmpty else { return [] }
		return try await run { [self] in try await mail(accountId).search(query, limit: Int(limit)) }
	}

	/// Reads the folder's unread messages, however old. Returns how many rows were read.
	public func fetchUnread(accountId: String, folder: Folder) async throws -> UInt32 { try await fetch(accountId) { try await $0.fetchUnread(folder) } }
	/// Reads the next older messages of a folder. 0 means there are no more.
	public func fetchOlder(accountId: String, folder: Folder) async throws -> UInt32 { try await fetch(accountId) { try await $0.fetchOlder(folder) } }

	private func fetch(_ account: String, _ work: @escaping @Sendable (MailSync) async throws -> UInt32) async throws -> UInt32 {
		try await run { [self] in
			let count = try await inTurn(account) { try await work(try await mail(account)) }
			if count > 0 { emit(.messagesChanged(accountId: account)) }
			return count
		}
	}

	// MARK: Sync

	/// Sends queued changes, then reads every folder.
	public func sync(accountId: String) async throws {
		try await run { [self] in
			try await syncAll(accountId)
			startUpkeep(accountId)
		}
	}

	/// Reads only the inbox.
	public func syncQuick(accountId: String) async throws {
		try await run { [self] in
			// An account that never had a full sync has no inbox to look at yet.
			if try store.mailboxes(accountId).contains(where: { $0.role == "inbox" }) {
				try await inTurn(accountId) {
					let mail = try await mail(accountId)
					try await mail.withSession { try await mail.inbox($0, progress: progress(accountId), announce: announcer(accountId)) }
				}
			} else {
				try await syncAll(accountId)
			}
			startUpkeep(accountId)
		}
	}

	private func progress(_ account: String) -> @Sendable () -> Void { { [self] in emit(.messagesChanged(accountId: account)) } }

	private func announcer(_ account: String) -> @Sendable (StoredMessage) -> Void {
		{ [self] in
			let message = $0.summary, name = message.fromName.trimmed
			emit(.newMail(accountId: account, messageId: message.id, from: name.isEmpty ? message.fromEmail : name, subject: message.subject))
		}
	}

	/// Tells the interface how a sync went, whichever way it ends.
	private func reporting(_ account: String, _ work: () async throws -> Void) async throws {
		do { try await work() } catch {
			emit(.syncFinished(accountId: account, error: error.localizedDescription))
			throw error
		}
		emit(.syncFinished(accountId: account, error: nil))
	}

	private func syncAll(_ account: String) async throws {
		try await inTurn(account) {
			let mail = try await mail(account)
			emit(.syncStarted(accountId: account))
			try await reporting(account) {
				do { try await flush(mail) } catch {
					// For an account that only sends, the queue is all there is to sync.
					if !mail.config.receives { throw error }
				}
				guard mail.config.receives else { return }
				try await mail.withSession { session in
					let mailboxes = try await mail.mailboxes(session)
					emit(.mailboxesChanged(accountId: account))
					try await mail.all(session, mailboxes, progress: progress(account), announce: announcer(account))
				}
				emit(.messagesChanged(accountId: account))
			}
		}
	}

	/// Sends the queue. Returns whether a sync should follow, to show the server's copy.
	@discardableResult
	private func flush(_ mail: MailSync) async throws -> Bool {
		var report = Flush.Report()
		// What was done is reported even when the run broke off.
		defer {
			for subject in report.sent { emit(.messageSent(accountId: mail.account, subject: subject)) }
			if report.outboxChanged { emit(.outboxChanged(accountId: mail.account)) }
		}
		try await Flush(mail, dataDir: dataDir).run(&report)
		return report.needsSync
	}

	private func scheduleFlush(_ account: String) {
		_ = Task.detached { [self] in
			if try await inTurn(account, { try await flush(try await mail(account)) }) { try await syncAll(account) }
		}
	}

	/// How many messages of each folder to keep on this Mac. Folders are filled up to it in the
	/// background; a lower number keeps what is stored.
	public func setOfflineDepth(depth: UInt32) {
		lock.withLock { self.depth = max(depth, MailSync.window) }
		for account in (try? store.accounts()) ?? [] { startUpkeep(account.id) }
	}

	/// Caches these bodies, so opening the messages does not wait for the network.
	public func prefetchBodies(accountId: String, messageIds: [String]) async throws {
		try await run { [self] in try await readAhead(accountId, messageIds) }
	}

	private func readAhead(_ account: String, _ ids: [String]) async throws {
		let wanted = ids.filter { !store.hasBody(account, $0) }
		guard !wanted.isEmpty else { return }
		let stored = try await mail(account).bodies(wanted)
		lock.withLock { bodyMisses.formUnion(wanted.filter { !stored.contains($0) }) }
	}

	/// After a sync: reads the newest bodies ahead, then fills the store with older mail. One run per
	/// account at a time.
	private func startUpkeep(_ account: String) {
		guard lock.withLock({ upkeep.insert(account).inserted }) else { return }
		_ = Task.detached(priority: .utility) { [self] in
			defer { lock.withLock { _ = upkeep.remove(account) } }
			guard try store.connection(account).config.receives else { return }
			do {
				let missing = try store.idsMissingBody(account, limit: Self.readAhead * 3)
				let ids = lock.withLock { missing.filter { !bodyMisses.contains($0) } }.prefix(Self.readAhead)
				for chunk in Array(ids).chunks(of: 20) { try await readAhead(account, Array(chunk)) }
			} catch { /* The next sync tries again. */ }
			try await fillStore(account)
		}
	}

	/// Brings in older mail until each folder holds enough, inboxes first. One page per turn, so
	/// nothing the person does waits long for it.
	private func fillStore(_ account: String) async throws {
		func order(_ box: Mailbox) -> (Int, UInt32) { (box.role == "inbox" ? 0 : box.role == "archive" ? 2 : 1, box.sortOrder) }
		let folders = try store.mailboxes(account)
			.filter { $0.parentId != nil && !["trash", "junk", "drafts"].contains($0.role) }.sorted { order($0) < order($1) }
		var session: IMAPSession?
		defer { session?.close() }
		/// Runs `work` in the account's turn, on a connection kept for the whole run.
		func step<T>(_ work: (MailSync, IMAPSession) async throws -> T) async throws -> T {
			try await inTurn(account) {
				let mail = try await mail(account)
				if session == nil { session = try await mail.connect() }
				return try await work(mail, session!)
			}
		}
		for folder in folders {
			var previous: UInt32?
			while true {
				let depth = lock.withLock { self.depth }, local = try store.localCount(account, mailbox: folder.id)
				// A page that added nothing would repeat forever.
				if let previous, local <= previous { break }
				previous = local
				// A total of zero may also mean the server did not say.
				if local >= depth || (folder.totalEmails > 0 && local >= folder.totalEmails) { break }
				do {
					guard try await step({ try await $0.older($1, folder.id, limit: min(depth - local, MailSync.backfillPage)) }) > 0 else { break }
				} catch CoreError.Server { break }
				emit(.messagesChanged(accountId: account))
				try await Task.sleep(for: .milliseconds(150))
			}
			guard try store.localCount(account, mailbox: folder.id) > MailSync.window, isReconcileDue(account + "\n" + folder.id) else { continue }
			do { try await step { try await $0.reconcile($1, folder.id) } } catch CoreError.Server { continue }
			emit(.messagesChanged(accountId: account))
		}
		await session?.logout()
	}

	/// At most every 15 minutes per folder.
	private func isReconcileDue(_ key: String) -> Bool {
		lock.withLock {
			if let last = reconciled[key], -last.timeIntervalSinceNow < 15 * 60 { return false }
			reconciled[key] = Date()
			return true
		}
	}

	// MARK: Push

	/// Keeps the inbox up to date as mail arrives (IMAP IDLE). Returns whether the account has an
	/// inbox to watch.
	public func startPush(accountId: String) -> Bool {
		guard (try? store.connection(accountId).config.receives) == true else { return false }
		lock.withLock {
			if watchers[accountId] == nil { watchers[accountId] = Task.detached(priority: .utility) { [weak self] in await self?.watch(accountId) } }
		}
		return true
	}

	private func watch(_ account: String) async {
		var delay = 5.0, isFirst = true
		while !Task.isCancelled, store.hasAccount(account) {
			let started = Date()
			do { try await listen(account, catchUp: !isFirst) } catch CoreError.Auth { break } catch { /* Tried again below. */ }
			isFirst = false
			// A connection that lasted was a good one.
			if -started.timeIntervalSinceNow > 60 { delay = 5 }
			try? await Task.sleep(for: .seconds(delay))
			delay = min(delay * 2, 300)
		}
		// Signing in again starts a new one.
		if !Task.isCancelled { lock.withLock { _ = watchers.removeValue(forKey: account) } }
	}

	/// Waits on one connection until it fails. `catchUp` looks at the inbox first, for what arrived
	/// while there was no connection.
	private func listen(_ account: String, catchUp: Bool) async throws {
		let inbox = try store.mailboxes(account).first { $0.role == "inbox" && $0.parentId != nil }
		// Not synced yet: the app does that first.
		guard let path = inbox.flatMap({ MailID.path($0.id) }) else { return }
		let mail = try await mail(account)
		let session = try await mail.connect()
		defer { session.close() }
		func syncInbox() async throws {
			try await inTurn(account) {
				try await reporting(account) { try await mail.inbox(session, progress: progress(account), announce: announcer(account)) }
			}
		}
		let canIdle = await session.supports("IDLE")
		if catchUp { try await syncInbox() } else { try await session.select(path) }
		while !Task.isCancelled {
			if canIdle {
				// Servers drop idle clients after 30 minutes.
				guard try await session.idle(renewal: 25 * 60) else { continue }
				// One sync answers a burst of changes.
				try await Task.sleep(for: .milliseconds(300))
			} else {
				try await Task.sleep(for: .seconds(120))
			}
			// The inbox stays open afterwards, so the next wait reports whatever came meanwhile.
			try await syncInbox()
		}
	}

	// MARK: Messages

	/// The message with its body, if that is cached.
	public func cachedMessage(accountId: String, messageId: String) throws -> MessageDetail? { try store.detail(accountId, messageId) }
	public func messageSummary(accountId: String, messageId: String) throws -> MessageSummary? { try store.summary(accountId, messageId) }

	/// Reads the message from the server and caches its body.
	public func loadMessage(accountId: String, messageId: String) async throws -> MessageDetail {
		try await run { [self] in try await mail(accountId).load(messageId) }
	}

	public func setSeen(accountId: String, messageIds: [String], seen: Bool) throws { try setKeyword(accountId, messageIds, "$seen", seen) }
	public func setFlagged(accountId: String, messageIds: [String], flagged: Bool) throws { try setKeyword(accountId, messageIds, "$flagged", flagged) }

	private func setKeyword(_ account: String, _ ids: [String], _ keyword: String, _ value: Bool) throws {
		guard try store.applyKeyword(account, KeywordAction(ids: ids, keyword: keyword, value: value)) else { return }
		changed(account)
	}

	private func changed(_ account: String) {
		emit(.messagesChanged(accountId: account))
		emit(.mailboxesChanged(accountId: account))
		scheduleFlush(account)
	}

	/// Moves messages. A role means the folder with that role; messages already there stay.
	@discardableResult
	public func moveMessages(accountId: String, messageIds: [String], target: MoveTarget) throws -> UInt32 {
		var moves: [String: String] = [:]
		for id in messageIds {
			guard let from = try store.summary(accountId, id)?.mailboxId else { continue }
			let destination = switch target {
			case .mailbox(let id): id
			case .role(let role): try store.sibling(accountId, of: from, role: role)
			}
			if let destination, destination != from { moves[id] = destination }
		}
		guard !moves.isEmpty else { return 0 }
		let count = try store.applyMove(accountId, MoveAction(moves: moves))
		if count > 0 { changed(accountId) }
		return count
	}

	/// Moves messages to Trash; those already in Trash or Drafts are deleted for good. Returns how
	/// many were deleted for good.
	@discardableResult
	public func deleteMessages(accountId: String, messageIds: [String]) throws -> UInt32 {
		var permanent: [String] = [], toTrash: [String] = []
		for id in messageIds {
			guard let mailbox = try store.summary(accountId, id)?.mailboxId else { continue }
			if ["trash", "drafts"].contains(try store.role(accountId, ofMailbox: mailbox)) { permanent.append(id) } else { toTrash.append(id) }
		}
		if !toTrash.isEmpty { try moveMessages(accountId: accountId, messageIds: toTrash, target: .role(role: "trash")) }
		guard !permanent.isEmpty else { return 0 }
		let count = try store.applyDestroy(accountId, DestroyAction(ids: permanent))
		if count > 0 { changed(accountId) }
		return count
	}

	/// Saves an attachment to the cache and returns the path of the file. `<message id>#raw` as the
	/// blob id stands for the whole message as received.
	public func downloadAttachment(accountId: String, attachment: Attachment) async throws -> String {
		try await run { [self] in
			let folder = dataDir.appending(path: "attachments/\(accountId)/\(Self.safeName(attachment.blobId))", directoryHint: .isDirectory)
			let file = folder.appending(path: Self.safeName(attachment.name ?? "attachment"), directoryHint: .notDirectory)
			let path = file.path(percentEncoded: false)
			if FileManager.default.fileExists(atPath: path) { return path }
			let bytes = try await mail(accountId).attachment(attachment.blobId)
			do {
				try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
				try Data(bytes).write(to: file, options: .atomic)
			} catch { throw CoreError.Storage(message: error.localizedDescription) }
			return path
		}
	}

	/// A name that is one file in one folder, whatever the sender called it.
	static func safeName(_ name: String) -> String {
		var clean = String(name.map { "/\\:".contains($0) || $0.unicodeScalars.contains { $0.properties.generalCategory == .control } ? "_" : $0 }.drop { $0 == "." }).trimmed
		// Names are limited to 255 bytes; the extension is worth keeping.
		if clean.utf8.count > 200 {
			let dot = clean.lastIndex(of: ".").map { String(clean[$0...]) } ?? ""
			let ending = dot.utf8.count <= 12 ? dot : ""
			while clean.utf8.count + ending.utf8.count > 200 { clean.removeLast() }
			clean += ending
		}
		return clean.isEmpty ? "attachment" : clean
	}

	// MARK: Writing

	/// People written with whose name or address starts with `prefix`.
	public func suggestContacts(accountId: String, prefix: String, limit: UInt32) throws -> [EmailAddress] {
		try store.suggestContacts(accountId, prefix: prefix, limit: min(limit, 50))
	}

	/// Addresses the account may send from.
	public func identities(accountId: String) throws -> [Identity] { try store.identities(accountId) }

	/// A composer filled in for answering or forwarding a message.
	public func composeTemplate(accountId: String, messageId: String, kind: ReplyKind) async throws -> ComposeTemplate {
		Compose.template(try await detail(accountId, messageId), kind, try store.identities(accountId))
	}
	/// A stored draft opened for editing. Saving or sending it replaces the stored one.
	public func draftTemplate(accountId: String, messageId: String) async throws -> ComposeTemplate {
		Compose.draft(try await detail(accountId, messageId), try store.identities(accountId))
	}

	private func detail(_ account: String, _ id: String) async throws -> MessageDetail {
		if let cached = try store.detail(account, id) { return cached }
		return try await loadMessage(accountId: account, messageId: id)
	}

	/// Queues a message for sending and returns its outbox id. It goes out as soon as the server can
	/// be reached.
	@discardableResult
	public func send(accountId: String, message: OutgoingMessage) throws -> String { try enqueue(accountId, message, send: true) }
	/// Queues saving a draft on the server.
	@discardableResult
	public func saveDraft(accountId: String, message: OutgoingMessage) throws -> String { try enqueue(accountId, message, send: false) }

	private func enqueue(_ account: String, _ message: OutgoingMessage, send: Bool) throws -> String {
		var message = message
		if send {
			let recipients = message.to + message.cc + message.bcc
			guard !recipients.isEmpty else { throw CoreError.InvalidInput(message: t("Add at least one recipient", "Dodaj co najmniej jednego odbiorcę")) }
			for recipient in recipients { _ = try MessageBuilder.checked(recipient.email) }
		}
		guard try store.identities(account).contains(where: { $0.id == message.identityId }) else {
			throw CoreError.InvalidInput(message: t("Choose an address to send from", "Wybierz adres nadawcy"))
		}
		let config = try store.connection(account).config
		if send, !config.sends { throw CoreError.InvalidInput(message: t("This account only receives mail.", "To konto tylko odbiera pocztę.")) }
		if !send, !config.receives {
			throw CoreError.InvalidInput(message: t("This account only sends mail, so it has nowhere to keep drafts.", "To konto tylko wysyła pocztę, więc nie ma gdzie zapisać wersji roboczej."))
		}
		// Local files are copied, so the originals may change or go.
		let id = UUID().uuidString.lowercased(), folder = Flush.outbox(dataDir, id)
		for index in message.attachments.indices {
			guard let path = message.attachments[index].filePath else { continue }
			let copy = folder.appending(path: "\(index)")
			do {
				try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
				try FileManager.default.copyItem(at: URL(filePath: path), to: copy)
			} catch {
				try? FileManager.default.removeItem(at: folder)
				let name = message.attachments[index].name
				throw CoreError.Storage(message: t("Couldn't attach \(name): ", "Nie udało się dołączyć \(name): ") + error.localizedDescription)
			}
			message.attachments[index].filePath = copy.path(percentEncoded: false)
		}
		try store.enqueue(account, clientID: id, kind: send ? "send" : "draft", payload: try JSON.encode(OutgoingAction(message: message, send: send)),
						  summary: try JSON.encode(OutboxSummary(message)))
		emit(.outboxChanged(accountId: account))
		scheduleFlush(account)
		return id
	}

	/// Messages and drafts waiting to reach the server.
	public func outbox(accountId: String) throws -> [OutboxItem] { try store.pendingActions(accountId).compactMap(OutboxItem.init) }
}

/// A lock that is waited for without blocking a thread, first come, first served.
private final class Turn: @unchecked Sendable {
	private let lock = NSLock()
	private var isTaken = false
	private var waiting: [CheckedContinuation<Void, Never>] = []

	func take() async {
		await withCheckedContinuation { continuation in
			let isFree = lock.withLock {
				if isTaken { waiting.append(continuation); return false }
				isTaken = true
				return true
			}
			if isFree { continuation.resume() }
		}
	}

	func give() {
		let next: CheckedContinuation<Void, Never>? = lock.withLock {
			if waiting.isEmpty { isTaken = false; return nil }
			return waiting.removeFirst()
		}
		next?.resume()
	}
}

/// Renews each account's token once, however many requests need it. Microsoft replaces the refresh
/// token each time, so two renewals at once could leave the older one stored.
private actor TokenRefresh {
	static let shared = TokenRefresh()
	private var running: [String: Task<String, Error>] = [:]

	func token(_ account: String, _ renew: @escaping @Sendable () async throws -> String) async throws -> String {
		if let task = running[account] { return try await task.value }
		let task = Task { try await renew() }
		running[account] = task
		defer { running[account] = nil }
		return try await task.value
	}
}
