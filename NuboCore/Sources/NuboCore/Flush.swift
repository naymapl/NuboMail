import Foundation

/// Sends the queue of an account to its servers, in order.
///
/// Flags, moves and deletions end up the same when repeated. Sending does not, and SMTP has no way to
/// ask whether a message went out. So a send is marked before it starts, and the mark is cleared only
/// when the message surely was not accepted. A mark found later stops it, rather than risk sending twice.
struct Flush {
	struct Report {
		var sent: [String] = []
		var outboxChanged = false
		var needsSync = false
	}

	/// A failure to charge to the action, as opposed to one that stops the run.
	private struct Failed: Error { var message: String }

	let mail: MailSync
	let dataDir: URL
	private var store: Store { mail.store }
	private var account: String { mail.account }

	init(_ mail: MailSync, dataDir: URL) { self.mail = mail; self.dataDir = dataDir }

	static func outbox(_ dataDir: URL, _ clientID: String) -> URL { dataDir.appending(path: "outbox/\(clientID)") }

	func run(_ report: inout Report) async throws {
		let pending = try store.pendingActions(account).filter { $0.attempts < maxAttempts }
		guard !pending.isEmpty else { return }
		let session = mail.config.receives ? try await mail.connect() : nil
		do {
			for action in pending { try await perform(action, session, &report) }
		} catch {
			session?.close()
			throw error
		}
		await session?.logout()
	}

	private func perform(_ action: PendingAction, _ session: IMAPSession?, _ report: inout Report) async throws {
		let isOutgoing = action.kind == "send" || action.kind == "draft"
		do {
			switch action.kind {
			case "keywords": if let session { try await keywords(action, session) }
			case "move": if let session { try await move(action, session) }
			case "destroy":
				guard let session, let destroy = JSON.decode(DestroyAction.self, action.payload) else { break }
				for (mailbox, uids) in MailID.grouped(destroy.ids) where try await open(mailbox, session) { try await session.delete(uids) }
			case "send", "draft": try await deliver(action, session, &report)
			default: throw Failed(message: t("Unknown action", "Nieznane działanie"))
			}
			try store.completeAction(action.seq)
			if isOutgoing {
				report.outboxChanged = true
				report.needsSync = true
				try? FileManager.default.removeItem(at: Self.outbox(dataDir, action.clientID))
			}
		} catch let error as CoreError where error.isTransient {
			throw error
		} catch is CancellationError {
			throw CancellationError()
		} catch {
			try store.failAction(action.seq, (error as? Failed)?.message ?? error.localizedDescription)
			if isOutgoing { report.outboxChanged = true }
		}
	}

	/// Opens a folder. One that no longer exists has taken its messages with it.
	private func open(_ mailbox: String, _ session: IMAPSession) async throws -> Bool {
		guard let path = MailID.path(mailbox) else { return false }
		do { try await session.select(path) } catch CoreError.Server { return false }
		return true
	}

	private func keywords(_ action: PendingAction, _ session: IMAPSession) async throws {
		guard let change = JSON.decode(KeywordAction.self, action.payload),
			  let flag = ["$seen": "\\Seen", "$flagged": "\\Flagged", "$draft": "\\Draft", "$answered": "\\Answered"][change.keyword] else { return }
		for (mailbox, uids) in MailID.grouped(change.ids) where try await open(mailbox, session) { try await session.setFlag(flag, on: change.value, uids: uids) }
	}

	private func move(_ action: PendingAction, _ session: IMAPSession) async throws {
		guard let moves = MoveAction(action.payload)?.moves else { return }
		var failures: [String] = []
		for (target, ids) in Dictionary(grouping: moves.keys, by: { moves[$0]! }) {
			guard let path = MailID.path(target) else { continue }
			for (mailbox, uids) in MailID.grouped(ids) where try await open(mailbox, session) {
				do { try await session.move(uids, to: path) } catch CoreError.Server(let message) { failures.append(message) }
			}
		}
		if !failures.isEmpty { throw Failed(message: failures.joined(separator: ", ")) }
	}

	private func path(role: String) throws -> String? {
		try store.mailboxes(account).first { $0.role == role }.flatMap { MailID.path($0.id) }
	}

	/// Whether the provider files sent mail itself; another copy would double it.
	static func filesSentMail(_ host: String) -> Bool {
		["gmail.com", "googlemail.com", "office365.com", "outlook.com", "hotmail.com"].contains { host.lowercased().hasSuffix($0) }
	}

	private func deliver(_ action: PendingAction, _ session: IMAPSession?, _ report: inout Report) async throws {
		guard var outgoing = JSON.decode(OutgoingAction.self, action.payload) else { return }
		let uncertain = Failed(message: t("The connection broke while sending this message. It may have been sent: check Sent before sending it again.",
										 "Połączenie zostało przerwane podczas wysyłania. Wiadomość mogła zostać wysłana: sprawdź folder Wysłane, zanim wyślesz ją ponownie."))
		if outgoing.submitAttempted == true { throw uncertain }
		let message = outgoing.message
		guard let identity = try store.identities(account).first(where: { $0.id == message.identityId }) else {
			throw Failed(message: t("The address this was written from is gone", "Adres nadawcy tej wiadomości już nie istnieje"))
		}
		var files: [MessageBuilder.File] = []
		for attachment in message.attachments {
			let bytes: [UInt8]
			if let path = attachment.filePath {
				do { bytes = Array(try Data(contentsOf: URL(filePath: path))) } catch {
					throw Failed(message: t("Couldn't read \(attachment.name): ", "Nie udało się odczytać \(attachment.name): ") + error.localizedDescription)
				}
			} else if let blob = attachment.blobId { bytes = try await mail.attachment(blob) } else { continue }
			files.append(.init(name: attachment.name, mimeType: attachment.mimeType, bytes: bytes))
		}
		let raw = try MessageBuilder.build(from: identity, message, files: files, isDraft: !outgoing.send)

		guard outgoing.send else {
			guard let session else {
				throw Failed(message: t("This account only sends mail, so it has nowhere to keep drafts.", "To konto tylko wysyła pocztę, więc nie ma gdzie zapisać wersji roboczej."))
			}
			guard let drafts = try path(role: "drafts") else { throw Failed(message: t("This account has no Drafts folder.", "To konto nie ma folderu wersji roboczych.")) }
			try await session.append(raw, to: drafts, flags: "\\Draft \\Seen")
			// The new version is safe on the server; failing now would only store it again.
			try? await deleteReplaced(message, session)
			return
		}

		func mark(_ attempted: Bool) throws {
			outgoing.submitAttempted = attempted
			try store.updateAction(action.seq, payload: try JSON.encode(outgoing))
		}
		try mark(true)
		do {
			let recipients = try (message.to + message.cc + message.bcc).map { try MessageBuilder.checked($0.email) }
			try await SMTPClient.send(raw, from: identity.email, to: Array(Set(recipients)), mail.config, mail.auth)
		} catch is SMTPClient.Uncertain {
			throw uncertain
		} catch {
			try mark(false)
			throw error
		}
		report.sent.append(message.subject)
		// The message is out. What follows is worth trying and no reason to report a failure.
		if let session {
			if !Self.filesSentMail(mail.config.outgoing.host), let sent = try? path(role: "sent") { try? await session.append(raw, to: sent, flags: "\\Seen") }
			try? await deleteReplaced(message, session)
		}
	}

	/// Removes the stored draft that a sent or saved message replaces.
	private func deleteReplaced(_ message: OutgoingMessage, _ session: IMAPSession) async throws {
		guard let id = message.replacesDraftId.flatMap(MailID.split), try await open(id.mailbox, session) else { return }
		try await session.delete([id.uid])
	}
}
