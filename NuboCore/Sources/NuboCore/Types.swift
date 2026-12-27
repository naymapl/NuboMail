import Foundation

// Records and enums shared with the interface. Rows are deliberately flat and small: the interface
// pages through them and never holds a whole mailbox.

/// The language of the messages the engine produces (errors, notes). The app sets it at launch.
public enum CoreLanguage {
	nonisolated(unsafe) public static var isPolish = false
}

func t(_ english: @autoclosure () -> String, _ polish: @autoclosure () -> String) -> String {
	CoreLanguage.isPolish ? polish() : english()
}

/// Every case carries a message the interface can show; the case says how to react to it.
public enum CoreError: Error, LocalizedError {
	/// The server rejected the credentials.
	case Auth(message: String)
	/// Transport failure; retrying later may succeed.
	case Network(message: String)
	/// The server answered with an error.
	case Server(message: String)
	/// Local database or file failure.
	case Storage(message: String)
	case NotFound(message: String)
	case InvalidInput(message: String)

	public var message: String {
		switch self {
		case .Auth(let m), .Network(let m), .Server(let m), .Storage(let m), .NotFound(let m), .InvalidInput(let m): m
		}
	}
	public var errorDescription: String? { message }

	/// Transport and sign-in failures stop a queue run; anything else is charged to the action.
	var isTransient: Bool {
		switch self {
		case .Network, .Auth: true
		default: false
		}
	}
}

public struct Account: Equatable, Hashable, Sendable {
	public var id: String
	public var email: String
	public var displayName: String
	public var serverUrl: String

	public init(id: String, email: String, displayName: String, serverUrl: String) {
		self.id = id; self.email = email; self.displayName = displayName; self.serverUrl = serverUrl
	}
}

public struct Mailbox: Equatable, Hashable, Sendable {
	public var id: String
	public var accountId: String
	public var name: String
	public var parentId: String?
	/// `inbox`, `sent`, `drafts`, `archive`, `junk` or `trash`, if any.
	public var role: String?
	public var sortOrder: UInt32
	public var totalEmails: UInt32
	public var unreadEmails: UInt32

	public init(id: String, accountId: String, name: String, parentId: String?, role: String?, sortOrder: UInt32, totalEmails: UInt32, unreadEmails: UInt32) {
		self.id = id; self.accountId = accountId; self.name = name; self.parentId = parentId
		self.role = role; self.sortOrder = sortOrder; self.totalEmails = totalEmails; self.unreadEmails = unreadEmails
	}
}

/// What a message list shows.
public enum Folder: Equatable, Hashable, Sendable {
	case role(role: String)
	case mailbox(id: String)
	case starred
}

public struct MessageSummary: Equatable, Hashable, Sendable {
	public var id: String
	public var threadId: String
	public var mailboxId: String
	public var fromName: String
	public var fromEmail: String
	/// Recipients for display ("Maya Chen, bob"), shown in Sent and Drafts.
	public var toDisplay: String
	public var subject: String
	public var preview: String
	/// Unix seconds.
	public var receivedAt: Int64
	public var seen: Bool
	public var flagged: Bool
	public var hasAttachment: Bool

	public init(id: String, threadId: String, mailboxId: String, fromName: String, fromEmail: String, toDisplay: String, subject: String,
				preview: String, receivedAt: Int64, seen: Bool, flagged: Bool, hasAttachment: Bool) {
		self.id = id; self.threadId = threadId; self.mailboxId = mailboxId; self.fromName = fromName; self.fromEmail = fromEmail
		self.toDisplay = toDisplay; self.subject = subject; self.preview = preview; self.receivedAt = receivedAt
		self.seen = seen; self.flagged = flagged; self.hasAttachment = hasAttachment
	}
}

public struct EmailAddress: Equatable, Hashable, Sendable, Codable {
	public var name: String?
	public var email: String

	public init(name: String?, email: String) { self.name = name; self.email = email }
}

public struct Attachment: Equatable, Hashable, Sendable, Codable {
	public var blobId: String
	public var name: String?
	public var mimeType: String
	public var size: UInt64

	public init(blobId: String, name: String?, mimeType: String, size: UInt64) {
		self.blobId = blobId; self.name = name; self.mimeType = mimeType; self.size = size
	}
}

public struct MessageDetail: Equatable, Sendable {
	public var summary: MessageSummary
	public var to: [EmailAddress]
	public var cc: [EmailAddress]
	public var replyTo: [EmailAddress]
	/// Sanitized HTML: no scripts, handlers or forms. Remote addresses are kept; the web view blocks
	/// them unless the person allows them.
	public var html: String
	public var hasRemoteContent: Bool
	public var attachments: [Attachment]
	/// Message-ID without angle brackets, for replies.
	public var messageId: String?
	public var references: [String]
}

public enum CoreEvent: Equatable, Sendable {
	case mailboxesChanged(accountId: String)
	case outboxChanged(accountId: String)
	/// A queued send reached the server.
	case messageSent(accountId: String, subject: String)
	case messagesChanged(accountId: String)
	/// A message arrived since the last sync.
	case newMail(accountId: String, messageId: String, from: String, subject: String)
	case syncStarted(accountId: String)
	case syncFinished(accountId: String, error: String?)
}

/// An address the account may send from.
public struct Identity: Equatable, Hashable, Sendable {
	public var id: String
	public var name: String
	public var email: String

	public init(id: String, name: String, email: String) { self.id = id; self.name = name; self.email = email }
}

/// An attachment of an outgoing message: a local file (copied into the outbox, so the original may
/// go), or a part of a received message to carry over when forwarding.
public struct OutgoingAttachment: Equatable, Hashable, Sendable, Codable {
	public var filePath: String?
	public var blobId: String?
	public var name: String
	public var mimeType: String
	public var size: UInt64

	public init(filePath: String?, blobId: String?, name: String, mimeType: String, size: UInt64) {
		self.filePath = filePath; self.blobId = blobId; self.name = name; self.mimeType = mimeType; self.size = size
	}
}

public struct OutgoingMessage: Equatable, Sendable, Codable {
	public var identityId: String
	public var to: [EmailAddress]
	public var cc: [EmailAddress]
	public var bcc: [EmailAddress]
	public var subject: String
	/// The body as HTML; the plain-text part is derived from it.
	public var html: String
	public var inReplyTo: String?
	public var references: [String]
	public var attachments: [OutgoingAttachment]
	/// A server draft this message replaces; it is deleted once this one is stored.
	public var replacesDraftId: String?

	public init(identityId: String, to: [EmailAddress], cc: [EmailAddress], bcc: [EmailAddress], subject: String, html: String,
				inReplyTo: String?, references: [String], attachments: [OutgoingAttachment], replacesDraftId: String?) {
		self.identityId = identityId; self.to = to; self.cc = cc; self.bcc = bcc; self.subject = subject; self.html = html
		self.inReplyTo = inReplyTo; self.references = references; self.attachments = attachments; self.replacesDraftId = replacesDraftId
	}
}

public enum ReplyKind: Sendable { case reply, replyAll, forward }

/// A prefilled composer for a reply, reply-all, forward or opened draft.
public struct ComposeTemplate: Equatable, Sendable {
	public var identityId: String?
	public var to: [EmailAddress] = []
	public var cc: [EmailAddress] = []
	public var bcc: [EmailAddress] = []
	public var subject = ""
	/// The editable part of the body (empty for replies and forwards).
	public var bodyHtml = ""
	/// Quoted original, appended below the editable body when sending.
	public var quotedHtml = ""
	public var inReplyTo: String?
	public var references: [String] = []
	public var attachments: [OutgoingAttachment] = []
	public var replacesDraftId: String?
}

public enum MoveTarget: Equatable, Sendable {
	/// The account's mailbox with this role.
	case role(role: String)
	case mailbox(id: String)
}

public enum OutboxKind: Sendable { case send, draft }

/// A queued send or draft save.
public struct OutboxItem: Equatable, Sendable {
	public var clientId: String
	public var kind: OutboxKind
	public var subject: String
	public var recipients: String
	public var attempts: UInt32
	public var error: String?
	/// True once automatic retries stopped.
	public var stalled: Bool
}

/// How a mail server connection is secured. The raw values are how the database stores them.
public enum TransportSecurity: String, Sendable, Codable {
	/// TLS from the first byte (IMAP 993, SMTP 465).
	case tls = "Tls"
	/// Plain connection upgraded with STARTTLS (IMAP 143, SMTP 587).
	case startTls = "StartTls"
	/// No encryption; refused except for a server on this Mac.
	case none = "None"
}

public struct MailEndpoint: Equatable, Hashable, Sendable, Codable {
	public var host: String
	public var port: UInt16
	public var security: TransportSecurity

	public init(host: String, port: UInt16, security: TransportSecurity) {
		self.host = host; self.port = port; self.security = security
	}
}

/// Where an account reads and sends mail, and the login name for both. An endpoint with an empty
/// host is off: without `incoming` the account only sends, without `outgoing` it only receives.
public struct MailServerConfig: Equatable, Hashable, Sendable, Codable {
	public var incoming: MailEndpoint
	public var outgoing: MailEndpoint
	public var username: String

	public init(incoming: MailEndpoint, outgoing: MailEndpoint, username: String) {
		self.incoming = incoming; self.outgoing = outgoing; self.username = username
	}

	var receives: Bool { !incoming.host.trimmed.isEmpty }
	var sends: Bool { !outgoing.host.trimmed.isEmpty }
}

/// What an account lets a person do with folders, and how to word it.
public struct FolderSupport: Equatable, Sendable {
	public var canCreate: Bool
	public var canRename: Bool
	public var canDelete: Bool
	/// "folder", or "label" on Gmail.
	public var noun: String
	/// What deleting does to the mail inside, for the confirmation.
	public var deleteNote: String
}

/// Secrets live in the Keychain, never in the database. The app implements this.
public protocol CredentialStore: AnyObject, Sendable {
	func load(accountId: String) -> String?
	func save(accountId: String, secret: String) -> Bool
	func delete(accountId: String)
}

public protocol CoreListener: AnyObject, Sendable {
	func onEvent(event: CoreEvent)
}

// MARK: Small helpers

extension StringProtocol {
	var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

extension String {
	init(utf8 bytes: some Collection<UInt8>) { self.init(decoding: bytes, as: UTF8.self) }
}

extension Array {
	func chunks(of size: Int) -> [ArraySlice<Element>] {
		stride(from: 0, to: count, by: size).map { self[$0..<Swift.min($0 + size, count)] }
	}
}

/// JSON as the database, the queue and the Keychain hold it: snake_case keys.
enum JSON {
	static func encode(_ value: some Encodable) throws -> String {
		let encoder = JSONEncoder()
		encoder.keyEncodingStrategy = .convertToSnakeCase
		encoder.outputFormatting = .withoutEscapingSlashes
		do { return String(utf8: try encoder.encode(value)) } catch { throw CoreError.Storage(message: "\(error)") }
	}

	static func decode<T: Decodable>(_ type: T.Type, _ text: String?) -> T? {
		guard let text else { return nil }
		let decoder = JSONDecoder()
		decoder.keyDecodingStrategy = .convertFromSnakeCase
		return try? decoder.decode(type, from: Data(text.utf8))
	}
}

func unixNow() -> Int64 { Int64(Date().timeIntervalSince1970) }
