import Foundation

// What the queue in the database holds. The formats are shared with every earlier release.

struct KeywordAction: Codable {
	var ids: [String]
	/// `$seen` or `$flagged`.
	var keyword: String
	var value: Bool
}

/// Message id → target mailbox id. Written by hand: an encoder that renames keys would rename the
/// message ids too.
struct MoveAction {
	var moves: [String: String]

	init(moves: [String: String]) { self.moves = moves }

	init?(_ payload: String) {
		guard let object = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any],
			  let moves = object["moves"] as? [String: String] else { return nil }
		self.moves = moves
	}

	func payload() throws -> String {
		String(utf8: try JSONSerialization.data(withJSONObject: ["moves": moves], options: .withoutEscapingSlashes))
	}
}

struct DestroyAction: Codable { var ids: [String] }

struct OutgoingAction: Codable {
	var message: OutgoingMessage
	var send: Bool
	/// Set before the message is handed to the server and cleared when the server refused it.
	var submitAttempted: Bool? = false
}

struct OutboxSummary: Codable {
	var subject = ""
	var recipients = ""

	init() {}
	init(_ message: OutgoingMessage) {
		subject = message.subject
		recipients = (message.to + message.cc + message.bcc).map { $0.name ?? $0.email }.joined(separator: ", ")
	}
}

/// Automatic retries per action; after that it waits for the person.
let maxAttempts: UInt32 = 5

extension OutboxItem {
	init?(_ action: PendingAction) {
		guard action.kind == "send" || action.kind == "draft" else { return nil }
		let summary = JSON.decode(OutboxSummary.self, action.summary) ?? OutboxSummary()
		self.init(clientId: action.clientID, kind: action.kind == "send" ? .send : .draft, subject: summary.subject, recipients: summary.recipients,
				  attempts: action.attempts, error: action.lastError, stalled: action.attempts >= maxAttempts)
	}
}
