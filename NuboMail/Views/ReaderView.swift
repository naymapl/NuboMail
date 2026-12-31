import SwiftUI
import QuickLook
import UniformTypeIdentifiers
import WebKit
import NuboCore

struct ReaderView: View {
	@Environment(MailStore.self) private var store

	var body: some View {
		if store.multiSelection.count > 1 {
			EmptyStateView(icon: .inbox, title: L("\(store.multiSelection.count) Messages Selected", "Zaznaczone wiadomości: \(store.multiSelection.count)"), message: L("Right-click to archive, flag or delete them together.", "Kliknij prawym przyciskiem, aby je razem zarchiwizować, oznaczyć lub usunąć."))
				.background(AppTheme.background)
		} else if let message = store.selectedMessage {
			MessageDetail(message: message).id(message.id)
		} else {
			EmptyStateView(icon: .inbox, title: L("No Message Selected", "Nie zaznaczono wiadomości"))
				.background(AppTheme.background)
		}
	}
}

private struct MessageDetail: View {
	@Environment(MailStore.self) private var store
	let message: MessageSummary
	@Environment(\.colorScheme) private var colorScheme
	@State private var showDetails = false
	@State private var editingContact = false
	/// Whether this sender's mail is re-colored for the dark window; the toolbar's colors button sets it.
	private var adapts: Bool { store.adaptColors }
	/// The Settings default; changing it re-derives `adapts` for the open message.
	@AppStorage(MessageAppearance.adaptKey) private var adaptByDefault = true

	/// The message body's height once laid out; the web view is sized to it so the header, the body
	/// and the attachments scroll together as one page.
	@State private var webHeight: CGFloat = 0
	/// Remote content the user allowed for this message alone, where the settings would block it.
	@State private var loadRemoteOnce = false
	/// Files dropped on the message or the reply box, sent with the quick reply.
	@State private var replyAttachments: [OutgoingAttachment] = []
	@State private var dropError: String?
	@State private var isDropTarget = false
	@AppStorage(ReadingSettings.loadRemoteContentKey) private var loadRemoteContent = true
	/// The rest of the thread, oldest first.
	@State private var thread: [MessageSummary] = []
	/// The bodies of the thread's other messages, loaded together so the tree can be built from their headers.
	@State private var bodies: [String: NuboCore.MessageDetail] = [:]
	@State private var bodyErrors: [String: String] = [:]

	init(message: MessageSummary) {
		self.message = message
	}

	/// The dark-only toggle shows when the body has no dark styles of its own to defer to.
	private func needsAdapting(_ html: String) -> Bool {
		colorScheme == .dark && !MessageAppearance.supportsDark(html)
	}

	private func mode(for html: String) -> MessageWebView.Mode {
		guard needsAdapting(html) else { return .asIs }
		return adapts ? .adapted : .original
	}

	private var isJunk: Bool { store.role(of: message) == "junk" }
	/// Remote images and styles load when Settings allow it, except in Junk. Where blocked (they can
	/// track opens), a button loads them for the one message.
	private var allowsRemote: Bool { (loadRemoteContent && !isJunk) || loadRemoteOnce }

	var body: some View {
		// The reply box sticks to the bottom and the message scrolls under it; a draft is edited, not
		// replied to. The fade lets the text go out behind the box instead of being cut off by it.
		content
			.safeAreaInset(edge: .bottom, spacing: 0) {
				if store.role(of: message) != "drafts" {
					QuickReplyBox(message: message, attachments: $replyAttachments, error: $dropError)
						.background {
							LinearGradient(stops: [
								.init(color: AppTheme.threadBackground.opacity(0), location: 0),
								.init(color: AppTheme.threadBackground, location: 0.45),
								.init(color: AppTheme.threadBackground, location: 1),
							], startPoint: .top, endPoint: .bottom)
							.padding(.top, -32)
						}
				}
			}
		// The gray fills the whole pane, under the cards and below the last one.
		.background(AppTheme.threadBackground)
		.overlay { if isDropTarget && store.role(of: message) != "drafts" { Rectangle().stroke(Color.accentColor, lineWidth: 2).allowsHitTesting(false) } }
		.attachmentDrop(enabled: store.role(of: message) != "drafts", isTargeted: $isDropTarget) { urls in
			let result = AttachmentFiles.make(from: urls, existing: replyAttachments)
			replyAttachments += result.attachments
			dropError = result.error
		}
		.task(id: store.mailRevision) { thread = store.conversation(for: message) }
		.task(id: thread.map(\.id)) { await loadBodies() }
		.onChange(of: adaptByDefault) { _, _ in store.refreshAdaptColors() }
	}

	private var content: some View {
		ScrollViewReader { scroller in
		ScrollView {
			VStack(alignment: .leading, spacing: 0) {
				let entries = threadEntries
				let cards = showsCards
				ForEach(entries) { entry in
					VStack(alignment: .leading, spacing: 0) {
						if entry.isOpen {
							openMessage(folds: entries.count > 1)
						} else {
							ConversationRow(listed: message, message: entry.message, detail: bodies[entry.id], error: bodyErrors[entry.id],
								allowsRemote: loadRemoteContent && !isJunk, foldsQuotes: true)
						}
					}
					.threadCard(depth: entry.depth, mine: store.isSent(entry.message, inConversationOf: message), enabled: cards)
					.id(entry.id)
				}
				// Replies sent from the reply box slide in at the end, like the rest of the conversation.
				ForEach(store.sentReplies[message.id] ?? []) { reply in
					SentReplyView(reply: reply, depth: (threadEntries.first { $0.isOpen }?.depth ?? 0) + 1) {
						// Its text is measured after it appears, so follow the growth to the bottom.
						withAnimation(.snappy(duration: 0.3)) { scroller.scrollTo("end", anchor: .bottom) }
					}
					.transition(.move(edge: .bottom).combined(with: .opacity))
				}
				Color.clear.frame(height: 1).id("end")
			}
			.padding(.vertical, 7)
			.frame(maxWidth: .infinity, alignment: .leading)
		}
		.onChange(of: store.sentReplies[message.id]?.count ?? 0) { _, _ in
			DispatchQueue.main.async { withAnimation(.snappy(duration: 0.35)) { scroller.scrollTo("end", anchor: .bottom) } }
		}
		}
	}

	/// The open message's own header and body, as one entry of the thread.
	@ViewBuilder
	private func openMessage(folds: Bool) -> some View {
		VStack(alignment: .leading, spacing: 12) {
			header
		}
		.padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 8)

		if store.detail == nil { bodySkeleton }
		if let body = store.detail {
			if !body.attachments.isEmpty {
				AttachmentStrip(attachments: body.attachments)
				Divider().overlay(AppTheme.cardStroke)
			}
			if body.hasRemoteContent && !allowsRemote {
				remoteContentNotice
			}
			MessageWebView(html: body.html, mode: mode(for: body.html), allowsRemote: allowsRemote, foldsQuotes: folds, contentHeight: $webHeight)
				.frame(height: max(webHeight, 40))
		}
	}

	/// Loads the bodies of the thread's other messages, newest first, from this Mac or else the server.
	private func loadBodies() async {
		for other in thread.reversed() where bodies[other.id] == nil {
			do {
				if let body = try await store.conversationBody(other, of: message) { bodies[other.id] = body }
			} catch {
				bodyErrors[other.id] = describe(error)
			}
			if Task.isCancelled { return }
		}
	}

	/// Every message is a card on gray, on its own or in a conversation.
	private var showsCards: Bool { true }

	/// Every message of the thread, the open one included, as a tree: a reply sits under the message it
	/// answers (from its References header), siblings and separate branches oldest first.
	private var threadEntries: [ThreadEntry] {
		// A reply just sent from the reply box is already shown below, so its stored copy is not.
		let sentSince = store.sentReplies[message.id]?.first.map { $0.date.addingTimeInterval(-120) }
		var all = thread.filter { other in
			if let sentSince, other.date >= sentSince, store.isSent(other, inConversationOf: message) { return false }
			return true
		}
		all.append(message)
		all.sort { $0.receivedAt < $1.receivedAt }
		func norm(_ id: String) -> String { id.trimmingCharacters(in: CharacterSet(charactersIn: "<> \t\n")).lowercased() }
		func body(_ m: MessageSummary) -> NuboCore.MessageDetail? { m.id == message.id ? store.detail : bodies[m.id] }
		var position: [String: Int] = [:]
		var byHeader: [String: String] = [:]
		for (i, m) in all.enumerated() {
			position[m.id] = i
			if let mid = body(m)?.messageId, !mid.isEmpty { byHeader[norm(mid)] = m.id }
		}
		var children: [String: [MessageSummary]] = [:]
		var roots: [MessageSummary] = []
		for (i, m) in all.enumerated() {
			let parent = body(m)?.references.reversed().lazy
				.compactMap { byHeader[norm($0)] }
				.first { ($0 != m.id) && (position[$0] ?? .max) < i }
			if let parent { children[parent, default: []].append(m) } else { roots.append(m) }
		}
		var result: [ThreadEntry] = []
		func walk(_ m: MessageSummary, _ depth: Int) {
			result.append(ThreadEntry(message: m, depth: depth, isOpen: m.id == message.id))
			for child in children[m.id] ?? [] { walk(child, depth + 1) }
		}
		for root in roots { walk(root, 0) }
		return result
	}

	/// Stands in for the message while its body loads: four lines of text.
	private var bodySkeleton: some View {
		VStack(alignment: .leading, spacing: 9) {
			ForEach(Array([1.0, 0.96, 0.9, 0.55].enumerated()), id: \.offset) { _, fraction in
				GeometryReader { proxy in SkeletonBar(width: proxy.size.width * fraction, height: 13) }.frame(height: 13)
			}
		}
		.padding(.horizontal, 20).padding(.top, 14).padding(.bottom, 20)
		.accessibilityLabel(L("Loading message", "Wczytywanie wiadomości"))
	}

	private var remoteContentNotice: some View {
		HStack(spacing: 10) {
			Text(isJunk ? L("Remote content is blocked in Junk.", "Zawartość zdalna jest blokowana w spamie.") : L("Remote content is blocked.", "Zawartość zdalna jest zablokowana."))
				.font(Typography.notice).foregroundStyle(.secondary)
			Spacer(minLength: 8)
			Button(L("Load Remote Content", "Wczytaj zawartość zdalną")) { loadRemoteOnce = true }.buttonStyle(.pill)
		}
		.noticeSurface(radius: 12)
		.padding(.horizontal, 20).padding(.vertical, 4)
	}

	/// The sender and recipients, each with their address beside their name.
	private var header: some View {
		let to = store.detail?.to ?? []
		let cc = store.detail?.cc ?? []
		return HStack(alignment: .top, spacing: 10) {
			// Opens the sender's profile: picture, name and description.
			Button { editingContact = true } label: {
				SenderAvatar(email: message.fromEmail, name: message.senderDisplay, size: 36)
			}
			.buttonStyle(.plain).help(L("Edit contact", "Edytuj kontakt"))
			.popover(isPresented: $editingContact, arrowEdge: .bottom) { ContactEditor(contact: message.sender) }
			VStack(alignment: .leading, spacing: 3) {
				HStack(alignment: .firstTextBaseline, spacing: 6) {
					senderLine.contextMenu { senderMenu }
					senderActions
					Spacer(minLength: 8)
					if store.role(of: message) == "drafts" {
						Button(L("Edit Draft", "Edytuj wersję roboczą")) { store.editDraft(message.id) }.buttonStyle(.pill)
					}
					if message.hasAttachment { HIcon(.attachment, size: 13).foregroundStyle(.secondary) }
					if message.flagged { HIcon(.flag, size: 13).foregroundStyle(.orange) }
					Text(MailDate.full(message.date))
						.font(Typography.meta).foregroundStyle(.secondary).lineLimit(1).fixedSize()
				}
				HStack(alignment: .firstTextBaseline, spacing: 6) {
					if store.detail == nil {
						// Recipients arrive with the body.
						SkeletonBar(width: 220, height: 10).padding(.vertical, 3)
					} else {
						Text(recipientLine(L("To", "Do"), to))
							.font(Typography.notice).foregroundStyle(.secondary)
							.lineLimit(showDetails ? nil : 1).truncationMode(.tail)
							.textSelection(.enabled)
						// Right after the last recipient, not at the far edge.
						Button(showDetails ? L("Hide", "Ukryj") : L("Details", "Szczegóły")) { showDetails.toggle() }
							.linkCursor()
							.buttonStyle(.light).font(Typography.notice).foregroundStyle(Color.accentColor)
							.fixedSize()
					}
					Spacer(minLength: 0)
				}
				// Cc has its own line. (The core does not return Bcc for received mail.)
				if !cc.isEmpty {
					Text(recipientLine("Cc", cc))
						.font(Typography.notice).foregroundStyle(.secondary)
						.lineLimit(showDetails ? nil : 1).truncationMode(.tail)
						.textSelection(.enabled)
				}
				if showDetails {
					VStack(alignment: .leading, spacing: 2) {
						Text(L("From: \(message.sender.formatted)", "Od: \(message.sender.formatted)"))
						Text(L("Date: \(message.date.formatted(date: .complete, time: .shortened))", "Data: \(message.date.formatted(date: .complete, time: .shortened))"))
					}
					.font(Typography.meta).foregroundStyle(.secondary).textSelection(.enabled)
				}
			}
		}
	}

	/// "Name  address", the name bold and the address quieter; just the address when there is no name.
	/// A name given to the contact on this Mac replaces the sender's own. Clicking opens the contact.
	private var senderLine: some View {
		let name = store.contacts.name(for: message.fromEmail) ?? message.senderDisplay
		let address = message.fromEmail
		let named = !name.isEmpty && name.lowercased() != address.lowercased()
		return Button { editingContact = true } label: {
			(Text(named ? name : address).font(Typography.bodySemibold)
				+ Text(named ? "  \(address)" : "").font(Typography.notice).foregroundStyle(.secondary))
				.lineLimit(1).truncationMode(.tail)
		}
		.buttonStyle(.plain)
	}

	/// A message the account wrote itself has nobody else behind its sender line.
	private var isOwnMessage: Bool { ["drafts", "sent"].contains(store.role(of: message)) }

	/// Right after the sender's address: copy it, or write to it.
	@ViewBuilder private var senderActions: some View {
		if !message.fromEmail.isEmpty, !isOwnMessage {
			HStack(spacing: 0) {
				SenderActionButton(icon: .copy, help: L("Copy address", "Kopiuj adres"), doneHelp: L("Copied", "Skopiowano"), action: copySender)
				SenderActionButton(icon: .compose, help: L("New message to \(message.fromEmail)", "Nowa wiadomość do \(message.fromEmail)")) { store.write(to: message) }
			}
			.fixedSize()
			// Centred on the text of the line, without making the line taller.
			.alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 5 }
			.padding(.vertical, -4)
		}
	}

	@ViewBuilder private var senderMenu: some View {
		Button(L("Copy Address", "Kopiuj adres"), action: copySender)
		if !isOwnMessage { Button(L("New Message to Sender", "Nowa wiadomość do nadawcy")) { store.write(to: message) } }
	}

	private func copySender() {
		NSPasteboard.general.clearContents()
		NSPasteboard.general.setString(message.fromEmail, forType: .string)
	}

	/// "To: Name <address>, …" or "Cc: …", every recipient with its address.
	private func recipientLine(_ label: String, _ people: [EmailAddress]) -> String {
		"\(label): " + people.map(\.formatted).joined(separator: ", ")
	}
}

/// A small quiet button beside the sender. With `doneHelp`, it shows a check for a moment once pressed.
private struct SenderActionButton: View {
	let icon: AppIcon
	let help: String
	var doneHelp: String?
	let action: () -> Void
	@State private var isHovering = false
	@State private var presses = 0
	@State private var isDone = false

	var body: some View {
		Button {
			action()
			if doneHelp != nil { isDone = true; presses += 1 }
		} label: {
			HIcon(isDone ? .check : icon, size: 14)
				.foregroundStyle(isDone ? Color.green : (isHovering ? Color.primary : Color.secondary))
				.frame(width: 24, height: 24)
				.background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(isHovering ? AppTheme.railSelection.opacity(0.6) : .clear))
				.contentShape(Rectangle())
		}
		.buttonStyle(.plain)
		.onHover { isHovering = $0 }
		.help(isDone ? doneHelp ?? help : help)
		.accessibilityLabel(isDone ? doneHelp ?? help : help)
		.task(id: presses) {
			guard presses > 0 else { return }
			try? await Task.sleep(for: .seconds(1.5))
			if !Task.isCancelled { isDone = false }
		}
	}
}

/// One message of the open message's thread and how deep it sits in the reply tree.
private struct ThreadEntry: Identifiable {
	let message: MessageSummary
	let depth: Int
	let isOpen: Bool
	var id: String { message.id }
}

extension View {
	/// A message of a thread as a card on the thread's gray: moved right by its depth in the reply tree,
	/// with a blue bar down its left edge when the account sent it. Off, the view is left as it is.
	@ViewBuilder
	func threadCard(depth: Int, mine: Bool, enabled: Bool = true) -> some View {
		if enabled {
			let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
			self.padding(.bottom, 6)
				.background(AppTheme.background)
				.overlay(alignment: .leading) { if mine { Rectangle().fill(Color.accentColor).frame(width: 3) } }
				.clipShape(shape)
				.overlay(shape.strokeBorder(AppTheme.cardStroke, lineWidth: 1))
				.padding(.leading, 12 + CGFloat(min(depth, 6)) * 24).padding(.trailing, 12).padding(.vertical, 5)
		} else {
			self
		}
	}
}

/// Another message of the open message's thread, shown whole; its header line folds it to one line.
private struct ConversationRow: View {
	@Environment(MailStore.self) private var store
	@Environment(\.colorScheme) private var colorScheme
	let listed: MessageSummary
	let message: MessageSummary
	/// The core's type: in this file the bare name is the reader's view.
	let detail: NuboCore.MessageDetail?
	let error: String?
	let allowsRemote: Bool
	var foldsQuotes = true
	@State private var isOpen = true
	@State private var height: CGFloat = 0

	private var isMine: Bool { store.isSent(message, inConversationOf: listed) }

	var body: some View {
		VStack(alignment: .leading, spacing: 0) {
			Button { withAnimation(.snappy(duration: 0.2)) { isOpen.toggle() } } label: {
				HStack(alignment: .center, spacing: 10) {
					avatar
					VStack(alignment: .leading, spacing: 2) {
						HStack(alignment: .firstTextBaseline, spacing: 8) {
							Text(isMine ? L("You", "Ty") : (store.contacts.name(for: message.fromEmail) ?? message.senderDisplay))
								.font(Typography.bodySemibold).lineLimit(1)
								.foregroundStyle(isMine ? Color.accentColor : Color.primary)
							Spacer(minLength: 8)
							if message.hasAttachment { HIcon(.attachment, size: 13).foregroundStyle(.secondary) }
							Text(MailDate.full(message.date)).font(Typography.meta).foregroundStyle(.secondary).lineLimit(1).fixedSize()
							HIcon(.chevronRight, size: 10).foregroundStyle(.secondary).rotationEffect(.degrees(isOpen ? 90 : 0))
						}
						if !isOpen {
							Text(message.preview).font(Typography.notice).foregroundStyle(.secondary).lineLimit(1)
						}
					}
				}
				.padding(.horizontal, 20).padding(.top, 12).padding(.bottom, isOpen ? 4 : 12)
				.contentShape(Rectangle())
			}
			.buttonStyle(.plain)
			.help(isOpen ? L("Collapse message", "Zwiń wiadomość") : L("Expand message", "Rozwiń wiadomość"))
			if isOpen {
				if let detail {
					if !detail.attachments.isEmpty { AttachmentStrip(attachments: detail.attachments) }
					if detail.hasRemoteContent && !allowsRemote {
						Text(L("Remote content is blocked.", "Zawartość zdalna jest zablokowana.")).font(Typography.notice).foregroundStyle(.secondary).padding(.horizontal, 20)
					}
					MessageWebView(html: detail.html, mode: mode(for: detail.html), allowsRemote: allowsRemote, foldsQuotes: foldsQuotes, contentHeight: $height)
						.frame(height: max(height, 40))
				} else if let error {
					Text(error).font(Typography.meta).foregroundStyle(.orange).padding(.horizontal, 20).padding(.bottom, 10)
				} else {
					ProgressView().controlSize(.small).padding(.horizontal, 20).padding(.bottom, 10)
				}
			}
		}
	}

	@ViewBuilder
	private var avatar: some View {
		if isMine {
			let account = store.accountList.first { $0.id == store.accountID(of: listed.id) }
			ProfileAvatar(key: AvatarCache.key(account: account?.id ?? ""), name: account.map(store.accountName) ?? L("Me", "Ja"), size: 28)
		} else {
			SenderAvatar(email: message.fromEmail, name: message.senderDisplay, size: 28)
		}
	}

	private func mode(for html: String) -> MessageWebView.Mode {
		guard colorScheme == .dark, !MessageAppearance.supportsDark(html) else { return .asIs }
		return store.adaptColors ? .adapted : .original
	}
}

/// A message's attachments in a row, used like files in Finder: a click selects one, Space shows it in
/// Quick Look, the arrow keys move the selection, a double-click opens it in its app, and the
/// right-click menu also saves it. A click anywhere else clears the selection.
private struct AttachmentStrip: View {
	@State private var saveHover = false
	@Environment(MailStore.self) private var store
	let attachments: [Attachment]

	@State private var selected: String?
	@State private var pressed: String?
	@State private var previewURL: URL?
	@State private var loading: String?
	@State private var frame: CGRect = .zero
	@State private var clickMonitor: Any?
	@FocusState private var focused: Bool

	private static let ring = Animation.spring(response: 0.15, dampingFraction: 0.72)

	var body: some View {
		VStack(alignment: .leading, spacing: 0) {
			HStack(spacing: 6) {
				HIcon(.attachment, size: 13)
				Text(L("\(attachments.count) attachment\(attachments.count == 1 ? "" : "s")", "\(attachments.count) \(plural(attachments.count, "załącznik", "załączniki", "załączników"))"))
					.font(Typography.meta.weight(.medium))
				Spacer(minLength: 8)
				saveAllButton
			}
			.foregroundStyle(.secondary)
			.padding(.horizontal, 14).padding(.top, 10)
			ScrollViewReader { scroller in
				ScrollView(.horizontal) {
					HStack(spacing: 8) {
						ForEach(attachments) { a in
							chip(a).id(a.id)
						}
					}
					.padding(12)
				}
				.onChange(of: selected) { _, id in
					guard let id else { return }
					withAnimation(.easeOut(duration: 0.2)) { scroller.scrollTo(id, anchor: .center) }
				}
			}
		}
		.background(GeometryReader { g in Color.clear.onAppear { frame = g.frame(in: .global) }.onChange(of: g.frame(in: .global)) { _, f in frame = f } })
		.focusable()
		.focused($focused)
		.focusEffectDisabled()
		.onKeyPress(.space) {
			guard let a = selectedAttachment else { return .ignored }
			preview(a)
			return .handled
		}
		.onKeyPress(.leftArrow) { move(-1) }
		.onKeyPress(.rightArrow) { move(1) }
		.onKeyPress(.return) {
			guard let a = selectedAttachment else { return .ignored }
			open(a)
			return .handled
		}
		.onKeyPress(.escape) {
			guard selected != nil else { return .ignored }
			deselect()
			return .handled
		}
		.onChange(of: focused) { _, isFocused in
			// Focus moved elsewhere (the message text, the reply box…), unless Quick Look took it.
			if !isFocused && previewURL == nil { deselect() }
		}
		.onAppear(perform: watchClicks)
		.onDisappear {
			if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
			clickMonitor = nil
		}
		.quickLookPreview($previewURL)
	}

	private var selectedAttachment: Attachment? { attachments.first { $0.id == selected } }

	private func chip(_ a: Attachment) -> some View {
		let isSelected = selected == a.id
		return HStack(spacing: 6) {
			Image(nsImage: Self.icon(for: a))
				.resizable().interpolation(.high)
				.frame(width: 26, height: 26)
			Text(a.displayName).font(Typography.notice).lineLimit(1)
			if loading == a.id {
				ProgressView().controlSize(.mini)
			} else {
				Text(ByteCountFormatter.string(fromByteCount: Int64(a.size), countStyle: .file))
					.font(Typography.meta).foregroundStyle(.secondary)
			}
		}
		.noticeSurface(radius: 10)
		.background(
			RoundedRectangle(cornerRadius: 10, style: .continuous)
				.fill(Color.accentColor.opacity(isSelected ? 0.10 : 0))
		)
		// A quiet selection: a faint blue wash and a thin blue edge that fade in.
		.overlay(
			RoundedRectangle(cornerRadius: 10, style: .continuous)
				.strokeBorder(Color.accentColor.opacity(0.45), lineWidth: 1)
				.opacity(isSelected ? 1 : 0)
		)
		.scaleEffect(pressed == a.id ? 0.95 : 1)
		.animation(Self.ring, value: isSelected)
		.animation(.spring(response: 0.1, dampingFraction: 0.6), value: pressed)
		.contentShape(Rectangle())
		// One tap gesture, so a single click selects at once instead of waiting to rule out a double click;
		// the second click of a double click opens the file.
		.onTapGesture {
			select(a)
			if (NSApp.currentEvent?.clickCount ?? 1) >= 2 { open(a) }
		}
		.contextMenu {
			Button(L("View", "Podgląd")) { select(a); preview(a) }
			Button(L("Open", "Otwórz")) { open(a) }
			Divider()
			Button(L("Save…", "Zapisz…")) { store.save(a) }
			if attachments.count > 1 {
				Button(L("Save All (\(attachments.count))…", "Zapisz wszystkie (\(attachments.count))…")) { store.saveAll(attachments) }
			}
		}
		.help(L("\(a.displayName) — Space: preview, double-click: open, right-click: save", "\(a.displayName) — spacja: podgląd, dwuklik: otwórz, prawy przycisk: zapisz"))
	}

	private var saveAllButton: some View {
		Button {
			// One file: the usual save panel, with its own name filled in.
			if attachments.count == 1, let only = attachments.first { store.save(only) } else { store.saveAll(attachments) }
		} label: {
			HStack(spacing: 5) {
				HIcon(.download, size: 13)
				Text(attachments.count == 1 ? L("Save Attachment", "Zapisz załącznik") : L("Save All", "Zapisz wszystkie")).font(Typography.meta.weight(.medium))
			}
			.foregroundStyle(saveHover ? Color.primary : Color.accentColor)
			.padding(.horizontal, 8).padding(.vertical, 4)
			.contentShape(Rectangle())
		}
		.buttonStyle(.light)
		.onHover { saveHover = $0 }
		.animation(.easeOut(duration: 0.18), value: saveHover)
		// The pointing hand, as over a link.
		.linkCursor()
		.help(attachments.count == 1 ? L("Save \(attachments[0].displayName)…", "Zapisz \(attachments[0].displayName)…") : L("Save all \(attachments.count) attachments to a folder", "Zapisz wszystkie załączniki (\(attachments.count)) w wybranym folderze"))
	}

	private func select(_ a: Attachment) {
		selected = a.id
		focused = true
		// A short press-in that springs back, so the click is felt.
		pressed = a.id
		DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { if pressed == a.id { pressed = nil } }
	}

	private func deselect() {
		selected = nil
		pressed = nil
	}

	/// A click outside the strip, in the reader's window, clears the selection as in Finder.
	private func watchClicks() {
		guard clickMonitor == nil else { return }
		clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { event in
			guard selected != nil, let window = event.window, let content = window.contentView,
				!(window is NSPanel) else { return event }
			let p = event.locationInWindow
			let point = CGPoint(x: p.x, y: content.bounds.height - p.y)
			if !frame.contains(point) { deselect() }
			return event
		}
	}

	private func move(_ step: Int) -> KeyPress.Result {
		guard let index = attachments.firstIndex(where: { $0.id == selected }) else { return .ignored }
		let next = attachments[max(0, min(attachments.count - 1, index + step))]
		guard next.id != selected else { return .handled }
		select(next)
		// An open preview follows the selection, as in Finder.
		if previewURL != nil { preview(next, toggle: false) }
		return .handled
	}

	/// Space again closes the preview, as in Finder.
	private func preview(_ a: Attachment, toggle: Bool = true) {
		if toggle, previewURL != nil { previewURL = nil; return }
		fetch(a) { previewURL = $0 }
	}

	private func open(_ a: Attachment) {
		fetch(a) { NSWorkspace.shared.open($0) }
	}

	private func fetch(_ a: Attachment, then use: @escaping (URL) -> Void) {
		loading = a.id
		Task {
			defer { loading = nil }
			do { use(try await store.attachmentFileURL(a)) } catch { store.banner = describe(error) }
		}
	}

	/// The Finder icon for the file's type (PDF, JPEG, Word…), from its extension or else its MIME type.
	static func icon(for a: Attachment) -> NSImage {
		let ext = (a.displayName as NSString).pathExtension
		let type = (ext.isEmpty ? nil : UTType(filenameExtension: ext)) ?? UTType(mimeType: a.mimeType) ?? .data
		return NSWorkspace.shared.icon(for: type)
	}
}

/// A reply sent from the reply box, shown after the message with the same parts: who it is from, who
/// it went to, when, and the text.
private struct SentReplyView: View {
	@Environment(MailStore.self) private var store
	let reply: MailStore.SentReply
	/// How deep it sits in the reply tree: under the open message.
	var depth = 0
	/// Called when the text's height is known or changes.
	var onSized: () -> Void = {}
	@State private var height: CGFloat = 0

	var body: some View {
		VStack(alignment: .leading, spacing: 0) {
			HStack(alignment: .top, spacing: 10) {
				ProfileAvatar(
					key: AvatarCache.key(account: reply.accountID),
					name: store.accountList.first { $0.id == reply.accountID }.map(store.accountName) ?? L("Me", "Ja"), size: 36)
				VStack(alignment: .leading, spacing: 3) {
					HStack(alignment: .firstTextBaseline, spacing: 6) {
						Text(L("You", "Ty")).font(Typography.bodySemibold).foregroundStyle(Color.accentColor)
						Spacer(minLength: 8)
						Text(MailDate.full(reply.date)).font(Typography.meta).foregroundStyle(.secondary).lineLimit(1).fixedSize()
					}
					Text(L("To: \(reply.to)", "Do: \(reply.to)")).font(Typography.notice).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
				}
			}
			.padding(.horizontal, 20).padding(.top, 14).padding(.bottom, 8)
			MessageWebView(html: reply.html, mode: .asIs, foldsQuotes: true, contentHeight: $height)
				.frame(height: max(height, 40))
		}
		.threadCard(depth: depth, mine: true)
		.onChange(of: height) { _, _ in onSized() }
	}
}

struct Avatar: View {
	let contact: EmailAddress
	var size: CGFloat = 32

	var body: some View {
		Text(contact.initials)
			.font(.system(size: size * 0.38, weight: .semibold))
			.foregroundStyle(.primary)
			.frame(width: size, height: size)
			.background(AppTheme.railSelection, in: Circle())
	}
}

/// A web view that never scrolls on its own: scroll gestures go to the scroll view around it, and
/// it reports its content's height so it can be sized to show all of it.
private final class PassthroughWebView: WKWebView {
	override func scrollWheel(with event: NSEvent) { nextResponder?.scrollWheel(with: event) }
	/// The reader takes no drops itself; leaving them to the page would swallow dropped files.
	override func registerForDraggedTypes(_ newTypes: [NSPasteboard.PasteboardType]) {}
}

/// Renders mail HTML with JavaScript off. Remote images, styles and fonts load only when
/// `allowsRemote` is set; otherwise a CSP blocks every remote load. (The height is read
/// with a script the app runs itself; that is not the page's JavaScript, which stays off.)
struct MessageWebView: NSViewRepresentable {
	/// `asIs` follows the app theme (light mode, or mail with its own dark styles); `adapted` runs
	/// `MessageAppearance`'s re-coloring; `original` shows the sender's light design on a white page.
	enum Mode { case asIs, adapted, original }

	let html: String
	let mode: Mode
	var allowsRemote = false
	/// Hides the quoted earlier message at the end behind a "•••" button, as threads show it already.
	var foldsQuotes = false
	@Binding var contentHeight: CGFloat

	func makeNSView(context: Context) -> WKWebView {
		let config = WKWebViewConfiguration()
		config.defaultWebpagePreferences.allowsContentJavaScript = false
		config.userContentController.addUserScript(QuoteFold.userScript)
		config.userContentController.add(context.coordinator, contentWorld: .defaultClient, name: QuoteFold.handlerName)
		config.userContentController.addUserScript(MessageAppearance.userScript)
		let view = PassthroughWebView(frame: .zero, configuration: config)
		view.navigationDelegate = context.coordinator
		view.unregisterDraggedTypes()
		view.setValue(false, forKey: "drawsBackground")
		view.postsFrameChangedNotifications = true
		context.coordinator.observe(view)
		return view
	}

	func updateNSView(_ view: WKWebView, context: Context) {
		let height = $contentHeight
		context.coordinator.onHeight = { h in if abs(height.wrappedValue - h) > 0.5 { height.wrappedValue = h } }
		let key = "\(mode)\u{0}\(allowsRemote)\u{0}\(foldsQuotes)\u{0}\(html)"
		guard context.coordinator.loaded != key else { return }
		context.coordinator.loaded = key
		let csp = allowsRemote
			? "default-src 'none'; img-src data: cid: http: https:; style-src 'unsafe-inline' http: https:; font-src data: http: https:; media-src http: https:"
			: "default-src 'none'; img-src data:; style-src 'unsafe-inline'; font-src data:"
		// Adapted pages stay hidden until the script has re-colored them, so they never flash light.
		let fold = foldsQuotes ? #" data-fold="1""# : ""
		let htmlTag = mode == .adapted ? #"<html data-adapt="1"\#(fold) style="visibility:hidden">"# : "<html\(fold)>"
		let scheme = mode == .original ? "light" : "light dark"
		let paper = mode == .original ? "html{background:#fff}" : ""
		let doc = """
		<!doctype html>\(htmlTag)<head><meta charset="utf-8">
		<meta http-equiv="Content-Security-Policy" content="\(csp)">
		<meta name="color-scheme" content="\(scheme)">
		<style>html,body{margin:0;padding:0;overflow-x:hidden}\(paper)
		/* flow-root: the wrapper holds floated mail layouts too, so its height is the whole message */
		#c{display:flow-root;font:14px -apple-system,system-ui;padding:16px 20px;word-wrap:break-word;overflow-wrap:anywhere}
		img{max-width:100%;height:auto}pre{font-family:inherit;white-space:pre-wrap}\(QuoteFold.style)</style></head><body><div id="c">\(html)</div></body></html>
		"""
		view.loadHTMLString(doc, baseURL: nil)
	}

	func makeCoordinator() -> Coordinator { Coordinator() }

	final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
		var loaded = ""
		var onHeight: (CGFloat) -> Void = { _ in }
		private var lastWidth: CGFloat = 0
		private var pendingMeasure: DispatchWorkItem?
		private var observer: NSObjectProtocol?

		/// A new width reflows the text, so the height is read again.
		func observe(_ view: WKWebView) {
			observer = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: view, queue: .main) { [weak self, weak view] _ in
				guard let self, let view, abs(view.frame.width - self.lastWidth) > 0.5 else { return }
				self.lastWidth = view.frame.width
				// While a pane is being resized the width changes every frame; measuring each time made
				// the thread jump. It is measured once the width has held still for a moment.
				self.pendingMeasure?.cancel()
				let work = DispatchWorkItem { [weak self, weak view] in if let view { self?.measure(view) } }
				self.pendingMeasure = work
				DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
			}
		}

		deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

		/// Re-coloring has run by now; the page is shown even if it failed, then measured.
		func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
			webView.evaluateJavaScript("document.documentElement.style.removeProperty('visibility')", in: nil, in: .defaultClient) { _ in }
			measure(webView)
		}

		/// Mail with fixed-width layouts (tables, wide images) is zoomed down to the view's width
		/// instead of scrolling sideways; narrower content stays full size. Returns the wrapper's
		/// own height, which does not stretch to the view's, so it can shrink again.
		private static let fitScript = """
		(function(){
		var c=document.getElementById('c')||document.body;
		c.style.zoom='';
		var w=document.documentElement.clientWidth,s=c.scrollWidth;
		if(w>0&&s>w+1){c.style.zoom=String(w/s);}
		return c.getBoundingClientRect().height;
		})()
		"""

		/// A quote was folded or unfolded.
		func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
			if let view = message.webView { measure(view) }
		}

		func measure(_ view: WKWebView) {
			view.evaluateJavaScript(Self.fitScript) { [weak self] result, _ in
				guard let height = (result as? NSNumber)?.doubleValue, height > 0 else { return }
				DispatchQueue.main.async { self?.onHeight(CGFloat(height.rounded(.up))) }
			}
		}

		func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
			if action.request.url?.scheme == QuoteFold.scheme {
				await MainActor.run {
					webView.evaluateJavaScript(QuoteFold.toggleScript, in: nil, in: .defaultClient) { [weak self] _ in self?.measure(webView) }
				}
				return .cancel
			}
			if action.navigationType == .linkActivated, let url = action.request.url, ["http", "https", "mailto"].contains(url.scheme ?? "") {
				NSWorkspace.shared.open(url)
				return .cancel
			}
			return action.navigationType == .other ? .allow : .cancel
		}
	}
}


/// Starts WebKit's content process before the first message is opened, so that message does not pay
/// for it. A web view loads an empty page and is let go a few seconds later.
@MainActor
enum WebViewWarmup {
	private static var view: WKWebView?

	static func run() {
		guard view == nil else { return }
		let config = WKWebViewConfiguration()
		config.defaultWebpagePreferences.allowsContentJavaScript = false
		let warm = WKWebView(frame: .zero, configuration: config)
		warm.loadHTMLString("<!doctype html><html><body></body></html>", baseURL: nil)
		view = warm
		Task {
			try? await Task.sleep(for: .seconds(5))
			view = nil
		}
	}
}
