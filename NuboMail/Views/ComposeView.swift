import SwiftUI
import NuboCore
import UniformTypeIdentifiers

struct ComposeView: View {
	@Environment(MailStore.self) private var store
	@State var draft: ComposeDraft
	@State private var error: String?
	@State private var controller = ComposerController()
	@Environment(\.colorScheme) private var colorScheme
	@State private var showQuoted = false
	@State private var quotedHeight: CGFloat = 0
	@State private var saveTemplateOpen = false
	@State private var templateTitle = ""
	@State private var isDropTarget = false
	@State private var sendMenuOpen = false
	@State private var sendHover = false
	@State private var fromOpen = false
	@State private var showCc: Bool
	/// Fixed when the composer opens: tall, but always shorter than the window it sits in.
	@State private var height: CGFloat = ComposeView.fittingHeight()
	@State private var showBcc: Bool
	@State private var focus = ComposeFocus()

	/// The draft as the composer opened (a reply arrives with recipients and a subject filled in).
	private let initial: ComposeDraft

	/// Whether the user has typed, attached or changed anything since it opened.
	private var hasChanges: Bool {
		func clean(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
		return clean(draft.to) != clean(initial.to) || clean(draft.cc) != clean(initial.cc) || clean(draft.bcc) != clean(initial.bcc)
			|| clean(draft.subject) != clean(initial.subject) || clean(draft.body) != clean(initial.body)
			|| draft.attachments.map(\.id) != initial.attachments.map(\.id)
	}

	init(draft: ComposeDraft) {
		initial = draft
		_draft = State(initialValue: draft)
		_showCc = State(initialValue: !draft.cc.isEmpty)
		_showBcc = State(initialValue: !draft.bcc.isEmpty)
	}

	private var canSend: Bool { !Addresses.parse(draft.to).isEmpty && !store.identities(for: draft).isEmpty }
	private static func fittingHeight() -> CGFloat {
		let window = (NSApp.mainWindow ?? NSApp.keyWindow)?.frame.height ?? 740
		return min(660, max(460, window - 80))
	}

	private static let attachmentLimit = 10 * 1024 * 1024

	var body: some View {
		VStack(spacing: 0) {
			HStack {
				Text(draft.title)
					.font(Typography.bodySemibold).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
				TitlebarIconButton(icon: .minimize, help: L("Minimize (keeps what you wrote)", "Zminimalizuj (zachowuje treść)")) { if hasChanges { store.minimize(draft) } else { store.compose = nil } }
			}
			.padding(.horizontal, 12).padding(.leading, 4).padding(.vertical, 8)
			rule

			// Headers, then the body and its tools, flat on the window with hairlines between.
			if store.senders(for: draft).count > 1 {
				fromRow
				rule
			}
			RecipientField(title: L("To", "Do"), text: $draft.to, focusToken: focus.token(.to), suggest: suggest, onNext: { leave(.to, 1) }) { ccToggles }
				.zIndex(9)
			rule
			if showCc {
				RecipientField(title: "Cc", text: $draft.cc, focusToken: focus.token(.cc), suggest: suggest, onNext: { leave(.cc, 1) }, onPrevious: { leave(.cc, -1) })
					.zIndex(8)
				rule
			}
			if showBcc {
				RecipientField(title: "Bcc", text: $draft.bcc, focusToken: focus.token(.bcc), suggest: suggest, onNext: { leave(.bcc, 1) }, onPrevious: { leave(.bcc, -1) })
					.zIndex(7)
				rule
			}
			subjectField
			rule
			// Above the editor (a web view), so tooltips and the link popover are not drawn under it.
			formattingBar.zIndex(3)
			ComposerEditor(initialHTML: draft.body, controller: controller, onChange: { draft.body = $0 }, onFiles: addFiles, onReady: { if startsInBody { controller.takeCaret() } })
				.frame(minHeight: 140, maxHeight: .infinity)
			if !draft.quotedHTML.isEmpty { quoted }
			if !draft.attachments.isEmpty {
				rule
				attachmentChips
			}

			if let error {
				Text(error).font(Typography.notice).foregroundStyle(.red).frame(maxWidth: .infinity, alignment: .leading)
					.padding(.horizontal, 16).padding(.bottom, 6)
			}


			// Its tooltips and the templates dropdown open upward over everything above.
			actionBar
				.padding(.horizontal, 16).padding(.vertical, 12)
				.zIndex(5)
		}
		.frame(width: 680, height: height)
		.onAppear {
			if initial.to.isEmpty { focus.move(to: .to) } else if initial.subject.isEmpty { focus.move(to: .subject) }
		}
		.background(AppTheme.background)
		.overlay { if isDropTarget { Rectangle().stroke(Color.accentColor, lineWidth: 2) } }
		.attachmentDrop(isTargeted: $isDropTarget) { addFiles($0) }
		.alert(L("Save as Template", "Zapisz jako szablon"), isPresented: $saveTemplateOpen) {
			TextField(L("Title", "Tytuł"), text: $templateTitle)
			Button(L("Save", "Zapisz")) { store.templates.add(title: templateTitle, html: draft.body) }
			Button(L("Cancel", "Anuluj"), role: .cancel) {}
		} message: {
			Text(L("Saves the message body so you can insert it in later messages.", "Zapisuje treść wiadomości, aby można było wstawiać ją w kolejnych wiadomościach."))
		}
	}

	/// Cc and Bcc, at the end of the To row: each shows or hides its own field.
	private var ccToggles: some View {
		HStack(spacing: 4) {
			toggleButton("Cc", isOn: showCc) { showCc.toggle(); focus.move(to: showCc ? .cc : .to) }
			toggleButton("Bcc", isOn: showBcc) { showBcc.toggle(); focus.move(to: showBcc ? .bcc : .to) }
		}
	}

	private func toggleButton(_ title: String, isOn: Bool, action: @escaping () -> Void) -> some View {
		Button(action: action) {
			Text(title).font(Typography.notice)
				.foregroundStyle(isOn ? Color.primary : Color.secondary)
				.padding(.horizontal, 7).padding(.vertical, 3)
				.background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(isOn ? AppTheme.railSelection : .clear))
				.contentShape(Rectangle())
		}
		.buttonStyle(.plain)
		.help(isOn ? L("Hide \(title)", "Ukryj \(title)") : L("Show \(title)", "Pokaż \(title)"))
	}

	// MARK: Body tools

	/// The quoted original is re-colored for the dark window when it has no dark styles of its own.
	private var quoteNeedsAdapting: Bool {
		colorScheme == .dark && !draft.quotedHTML.isEmpty && !MessageAppearance.supportsDark(draft.quotedHTML)
	}

	private var formattingBar: some View {
		FormattingToolbar(controller: controller) {
			// Same state as the reader's colors button: shown where the quoted mail has no dark styles.
			if quoteNeedsAdapting {
				TitlebarIconButton(
					icon: .colors,
					help: store.adaptColors ? L("Show Original Colors", "Pokaż oryginalne kolory") : L("Adapt Colors to Dark Mode", "Dopasuj kolory do trybu ciemnego"),
					isActive: !store.adaptColors
				) { store.toggleAdaptColors() }
			}
			TitlebarIconButton(icon: .attachment, help: L("Attach files (up to 10 MB each)", "Załącz pliki (do 10 MB każdy)"), tooltipTrailing: true) { attach() }
		}
		.padding(.horizontal, 12).padding(.vertical, 4)
	}

	/// The quoted original, folded behind a toggle as in the web composer.
	private var quoted: some View {
		VStack(alignment: .leading, spacing: 0) {
			Button { withAnimation(.snappy(duration: 0.2)) { showQuoted.toggle() } } label: {
				HStack(spacing: 6) {
					HIcon(.chevronRight, size: 10).rotationEffect(.degrees(showQuoted ? 90 : 0))
					Text(showQuoted ? L("Hide quoted text", "Ukryj cytowany tekst") : L("Show quoted text", "Pokaż cytowany tekst")).font(Typography.notice)
				}
				.foregroundStyle(.secondary)
				.padding(.horizontal, 16).padding(.vertical, 6)
				.frame(maxWidth: .infinity, alignment: .leading)
				.contentShape(Rectangle())
			}
			.buttonStyle(.plain)
			if showQuoted {
				ScrollView {
					MessageWebView(html: draft.quotedHTML, mode: quoteNeedsAdapting ? (store.adaptColors ? .adapted : .original) : .asIs, contentHeight: $quotedHeight)
						.frame(height: max(quotedHeight, 40))
				}
				.frame(height: min(max(quotedHeight, 40), 200))
			}
		}
	}

	private var attachmentChips: some View {
		ScrollView(.horizontal) {
			HStack(spacing: 8) {
				ForEach(draft.attachments) { a in
					let isImage = a.mimeType.hasPrefix("image/") && a.filePath != nil
					HStack(spacing: 6) {
						if isImage, let path = a.filePath { AttachmentThumb(path: path) } else { HIcon(.attachment, size: 13) }
						Text(a.name).font(Typography.notice).lineLimit(1)
						Text(ByteCountFormatter.string(fromByteCount: Int64(a.size), countStyle: .file))
							.font(Typography.meta).foregroundStyle(.secondary)
						Button { draft.attachments.removeAll { $0.id == a.id } } label: { HIcon(.close, size: 11) }
							.buttonStyle(.light).foregroundStyle(.secondary)
					}
					.padding(.leading, isImage ? 3 : 14).padding(.trailing, 14).padding(.vertical, isImage ? 3 : 10)
					.background(AppTheme.composerContextFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
				}
			}
			.padding(10)
		}
	}

	// MARK: Actions

	private var actionBar: some View {
		HStack(spacing: 8) {
			Button(L("Discard", "Odrzuć")) { store.compose = nil }.buttonStyle(.pill)
			Spacer()
			Button(L("Save Draft", "Zapisz wersję roboczą")) { run(send: false) }.buttonStyle(.pill)
			sendButton
		}
	}

	private var sendLit: Bool { sendHover && canSend }

	/// Send, with a menu beside it for templates, as in the web composer.
	private var sendButton: some View {
		HStack(spacing: 0) {
			Button(action: submit) {
				HStack(spacing: 5) {
					HIcon(.send, size: 13)
					Text(L("Send", "Wyślij"))
				}
				.padding(.leading, 14).padding(.trailing, 12).padding(.vertical, 7)
				.contentShape(Rectangle())
			}
			.buttonStyle(.plain)
			.keyboardShortcut(.return, modifiers: .command)
			.disabled(!canSend)
			Rectangle().fill((sendLit ? Color.white : AppTheme.prominentPillText).opacity(0.25)).frame(width: 1, height: 18)
			Button {
				withAnimation(.snappy(duration: 0.2)) { sendMenuOpen.toggle() }
			} label: {
				HIcon(.chevronDown, size: 12).padding(.horizontal, 9).padding(.vertical, 7).contentShape(Rectangle())
					.rotationEffect(.degrees(sendMenuOpen ? 180 : 0))
			}
			.buttonStyle(.plain)
			.help(L("Templates", "Szablony"))
		}
		.font(.system(size: 13, weight: .medium))
		.foregroundStyle(sendLit ? Color.white : AppTheme.prominentPillText)
		.background {
			RoundedRectangle(cornerRadius: 10, style: .continuous).fill(AppTheme.prominentPillFill)
			RoundedRectangle(cornerRadius: 10, style: .continuous).fill(AppTheme.prominentPillHover).blueGlow().opacity(sendLit ? 1 : 0)
		}
		.onPointerHover { sendHover = $0 }
		.animation(.easeOut(duration: 0.16), value: sendLit)
		.opacity(canSend ? 1 : 0.45)
		// The dropdown opens upward from the chevron.
		.overlay(alignment: .bottomTrailing) {
			if sendMenuOpen { sendDropdown.offset(y: -42) }
		}
		.clickAway(isActive: sendMenuOpen) { closeSendMenu() }
	}

	private func closeSendMenu() { withAnimation(.snappy(duration: 0.2)) { sendMenuOpen = false } }

	private var sendDropdown: some View {
		DropdownCard(width: 270, anchor: .bottomTrailing) {
			DropdownLabel(title: L("Templates", "Szablony"))
			let items = store.templates.items
			if items.isEmpty {
				DropdownRow(label: L("No templates yet", "Brak szablonów"), isEnabled: false) {}
			} else {
				ScrollView {
					VStack(spacing: 2) {
						ForEach(items) { template in
							DropdownRow(label: template.title, onDelete: { store.templates.remove(template.id) }) {
								apply(template)
								closeSendMenu()
							}
						}
					}
				}
				.frame(height: min(CGFloat(items.count) * 34, 204))
			}
			DropdownDivider()
			DropdownRow(label: L("Save Message as Template…", "Zapisz wiadomość jako szablon…"), icon: .add, isEnabled: !draft.body.isEmpty) {
				templateTitle = draft.subject
				closeSendMenu()
				saveTemplateOpen = true
			}
		}
	}

	// MARK: From

	private var fromLabel: String {
		let identity = store.identities(for: draft).first { $0.id == draft.identityID } ?? store.identities(for: draft).first
		return identity.map { $0.name.isEmpty ? $0.email : "\($0.name) <\($0.email)>" } ?? ""
	}

	/// Like a Settings dropdown: the label on the left, then the choice across the rest of the row
	/// with its chevron at the far right, opening the same card below it.
	private var fromRow: some View {
		HStack(spacing: 0) {
			label(L("From", "Od"))
			FromPickerButton(text: fromLabel, isOpen: fromOpen) {
				withAnimation(.snappy(duration: 0.2)) { fromOpen.toggle() }
			}
			.overlay(alignment: .topLeading) {
				if fromOpen {
					DropdownCard(width: nil, anchor: .topLeading) {
						// IMAP accounts all call their one address "imap", so the account is part of what is chosen.
						ForEach(store.senders(for: draft), id: \.id) { sender in
							let identity = sender.identity
							DropdownRow(
								label: identity.name.isEmpty ? identity.email : "\(identity.name) <\(identity.email)>",
								isSelected: sender.accountID == draft.accountID && identity.id == (draft.identityID ?? store.identities(for: draft).first?.id)
							) {
								if sender.accountID != draft.accountID {
									draft.accountID = sender.accountID
									controller.replaceSignature(store.profiles.signatureHTML(sender.accountID))
								}
								draft.identityID = identity.id
								withAnimation(.snappy(duration: 0.2)) { fromOpen = false }
							}
						}
					}
					.offset(y: 32)
				}
			}
			.clickAway(isActive: fromOpen) { withAnimation(.snappy(duration: 0.2)) { fromOpen = false } }
		}
		.padding(.horizontal, 16).padding(.vertical, 5)
		.zIndex(fromOpen ? 10 : 0)
	}

	private func apply(_ template: ComposeTemplates.Template) {
		if draft.subject.trimmingCharacters(in: .whitespaces).isEmpty { draft.subject = template.title }
		controller.insert(html: template.html)
	}

	private func submit() {
		error = nil
		// Never send to only some of those named: text that is not an address is pointed out instead.
		if let wrong = [draft.to, draft.cc, draft.bcc].flatMap(Addresses.invalid).first {
			error = L("“\(wrong)” is not an e-mail address. Correct or remove it.", "„\(wrong)” to nie jest adres e-mail. Popraw go albo usuń.")
			return
		}
		do {
			try store.commit(draft, send: true)
		} catch { self.error = describe(error) }
	}

	private func run(send: Bool) {
		error = nil
		do { try store.commit(draft, send: send) } catch { self.error = describe(error) }
	}

	// MARK: Fields

	private var rule: some View { Rectangle().fill(AppTheme.cardStroke).frame(height: 1).padding(.horizontal, 16) }

	private func label(_ text: String) -> some View {
		Text(text).font(Typography.notice).foregroundStyle(.secondary).frame(width: 56, alignment: .leading)
	}

	private var subjectField: some View {
		HStack {
			label(L("Subject", "Temat"))
			ComposerTextField(text: $draft.subject, focusToken: focus.token(.subject), label: L("Subject", "Temat")) { command in
				switch command {
				case .enter, .tab: leave(.subject, 1)
				case .backtab: leave(.subject, -1)
				default: return false
				}
				return true
			}
			.frame(height: 24)
		}
		.padding(.horizontal, 16).padding(.vertical, 6)
		.contentShape(Rectangle())
		.onTapGesture { focus.move(to: .subject) }
		.textPointer(true)
	}

	/// A message that opens with its recipient and subject filled in (a reply) starts in the text.
	private var startsInBody: Bool { !initial.to.isEmpty && !initial.subject.isEmpty }

	/// Moves the caret to the next or previous field; after the subject comes the text.
	private func leave(_ field: ComposeField, _ step: Int) {
		let fields: [ComposeField] = [.to] + (showCc ? [.cc] : []) + (showBcc ? [.bcc] : []) + [.subject]
		guard let index = fields.firstIndex(of: field) else { return }
		let next = index + step
		if next == fields.count { controller.takeCaret() } else if next >= 0 { focus.move(to: fields[next]) }
	}

	private func suggest(_ prefix: String) -> [EmailAddress] { store.suggestions(prefix, accountID: draft.accountID) }

	// MARK: Attachments

	private func attach() {
		let panel = NSOpenPanel()
		panel.allowsMultipleSelection = true
		guard panel.runModal() == .OK else { return }
		addFiles(panel.urls)
	}

	/// Adds files as attachments, skipping folders, repeats and anything over the upload limit.
	private func addFiles(_ urls: [URL]) {
		for url in urls {
			let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey])
			if values?.isDirectory == true { error = L("\(url.lastPathComponent) is a folder. Compress it first.", "\(url.lastPathComponent) to folder. Najpierw go skompresuj."); continue }
			if draft.attachments.contains(where: { $0.filePath == url.path }) { continue }
			let size = values?.fileSize ?? 0
			if size > Self.attachmentLimit { error = L("\(url.lastPathComponent) is over the 10 MB upload limit.", "\(url.lastPathComponent) przekracza limit 10 MB."); continue }
			let type = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
			draft.attachments.append(OutgoingAttachment(filePath: url.path, blobId: nil, name: url.lastPathComponent, mimeType: type, size: UInt64(size)))
		}
	}
}

/// The From choice: its text, and a chevron at the far end, on a soft fill when hovered or open.
private struct FromPickerButton: View {
	var text: String
	var isOpen: Bool
	var action: () -> Void
	@State private var isHovering = false

	var body: some View {
		Button(action: action) {
			HStack(spacing: 6) {
				Text(text).font(Typography.body).lineLimit(1)
				Spacer(minLength: 8)
				HIcon(.chevronDown, size: 12).foregroundStyle(.secondary).rotationEffect(.degrees(isOpen ? 180 : 0))
			}
			.padding(.horizontal, 8).padding(.vertical, 4)
			.frame(maxWidth: .infinity)
			.background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(isHovering || isOpen ? AppTheme.rowHighlight : .clear))
			.contentShape(Rectangle())
		}
		.buttonStyle(.plain)
		.onHover { isHovering = $0 }
	}
}
