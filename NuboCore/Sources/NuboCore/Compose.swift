import Foundation

/// Replies, forwards and reopened drafts, ready for the composer.
enum Compose {
	private static func display(_ address: EmailAddress) -> String {
		HTML.escape(address.name.map { "\($0) <\(address.email)>" } ?? address.email)
	}

	/// Adds `prefix` ("Re:" or "Fwd:") unless the subject already starts with one like it.
	static func subject(_ prefix: String, _ subject: String) -> String {
		let subject = subject.trimmed, lower = subject.lowercased()
		let known = prefix == "Re:" ? ["re:", "odp:"] : ["fwd:", "fw:", "pd:"]
		return known.contains(where: lower.hasPrefix) ? subject : "\(prefix) \(subject)".trimmed
	}

	private static func date(_ seconds: Int64) -> String {
		let formatter = DateFormatter()
		formatter.locale = Locale(identifier: CoreLanguage.isPolish ? "pl_PL" : "en_US")
		formatter.dateFormat = CoreLanguage.isPolish ? "EEEE, d MMMM yyyy, HH:mm" : "EEE, MMM d, yyyy 'at' h:mm a"
		return formatter.string(from: Date(timeIntervalSince1970: TimeInterval(seconds)))
	}

	/// The list without `excluded` addresses and repeats.
	private static func without(_ list: [EmailAddress], _ excluded: [String]) -> [EmailAddress] {
		var seen = Set(excluded.map { $0.trimmed.lowercased() })
		return list.filter { !$0.email.isEmpty && seen.insert($0.email.trimmed.lowercased()).inserted }
	}

	private static func same(_ a: String, _ b: String) -> Bool { a.trimmed.caseInsensitiveCompare(b.trimmed) == .orderedSame }

	/// The identity a reply comes from: the address the message was sent to, else the first one.
	private static func identity(for message: MessageDetail, _ identities: [Identity]) -> String? {
		let recipients = message.to + message.cc
		return (identities.first { identity in recipients.contains { same($0.email, identity.email) } } ?? identities.first)?.id
	}

	private static func carried(_ attachments: [Attachment]) -> [OutgoingAttachment] {
		attachments.map { OutgoingAttachment(filePath: nil, blobId: $0.blobId, name: $0.name ?? "attachment", mimeType: $0.mimeType, size: $0.size) }
	}

	static func template(_ message: MessageDetail, _ kind: ReplyKind, _ identities: [Identity]) -> ComposeTemplate {
		let summary = message.summary
		let sender = EmailAddress(name: summary.fromName.isEmpty ? nil : summary.fromName, email: summary.fromEmail)
		var template = ComposeTemplate(identityId: identity(for: message, identities))
		// The class is how the composer and the reader recognize a quote.
		let quote = "<div class=\"mailflare-quote\"><p>"

		if kind == .forward {
			var lines = [
				t("---------- Forwarded message ---------", "---------- Przekazana wiadomość ---------"),
				t("From: ", "Od: ") + display(sender),
				t("Date: ", "Data: ") + date(summary.receivedAt),
				t("Subject: ", "Temat: ") + HTML.escape(summary.subject),
			]
			if !message.to.isEmpty { lines.append(t("To: ", "Do: ") + message.to.map(display).joined(separator: ", ")) }
			if !message.cc.isEmpty { lines.append(t("Cc: ", "DW: ") + message.cc.map(display).joined(separator: ", ")) }
			template.subject = subject("Fwd:", summary.subject)
			template.quotedHtml = "\(quote)\(lines.joined(separator: "<br>"))</p>\(message.html)</div>"
			template.attachments = carried(message.attachments)
			return template
		}

		let own = identities.map(\.email)
		// Replying to your own sent message goes to its recipients.
		let fromSelf = own.contains { same($0, summary.fromEmail) }
		var to = fromSelf ? message.to : message.replyTo.isEmpty ? [sender] : message.replyTo
		if kind == .replyAll { to += message.to }
		template.to = without(to, own)
		// A note to yourself is answered to yourself.
		if template.to.isEmpty, kind == .reply || message.cc.isEmpty { template.to = Array(to.prefix(1)) }
		if kind == .replyAll { template.cc = without(message.cc, own + template.to.map(\.email)) }
		template.subject = subject("Re:", summary.subject)
		let header = t("On \(date(summary.receivedAt)), \(display(sender)) wrote:", "\(date(summary.receivedAt)), \(display(sender)) napisał(a):")
		template.quotedHtml = "\(quote)\(header)</p><blockquote style=\"margin:0 0 0 0.8ex;border-left:1px solid #ccc;padding-left:1ex\">\(message.html)</blockquote></div>"
		template.inReplyTo = message.messageId
		template.references = message.references
		if let id = message.messageId, !template.references.contains(id) { template.references.append(id) }
		return template
	}

	/// A stored draft reopened in the composer. Saving or sending it replaces the stored one.
	static func draft(_ message: MessageDetail, _ identities: [Identity]) -> ComposeTemplate {
		// A draft comes from its sender, not its recipients.
		let sender = identities.first { same($0.email, message.summary.fromEmail) }?.id
		return ComposeTemplate(
			identityId: sender ?? identity(for: message, identities), to: message.to, cc: message.cc, subject: message.summary.subject,
			bodyHtml: message.html, references: message.references, attachments: carried(message.attachments), replacesDraftId: message.summary.id)
	}
}
