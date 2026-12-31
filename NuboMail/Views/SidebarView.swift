import SwiftUI
import NuboCore

struct SidebarView: View {
	@Environment(MailStore.self) private var store

	var body: some View {
		VStack(spacing: 0) {
			if store.settingsPage != nil {
				settingsMenu
			} else {
				mailMenu
			}
			footer
		}
	}

	/// Settings take the mailbox list's place: a way back to the inbox, then the pages.
	private var settingsMenu: some View {
		VStack(alignment: .leading, spacing: 2) {
			Button {
				store.settingsPage = nil
			} label: {
				HStack(spacing: 8) {
					HIcon(.arrowLeft, size: 15)
					Text(L("Back to Inbox", "Wróć do skrzynki")).font(Typography.body)
					Spacer(minLength: 0)
				}
				.foregroundStyle(.primary)
				.padding(.horizontal, 12).padding(.vertical, 10)
				.contentShape(Rectangle())
			}
			.buttonStyle(.light)
			.keyboardShortcut(.escape, modifiers: [])
			.help(L("Back to Inbox (Esc)", "Wróć do skrzynki (Esc)"))
			.padding(.bottom, 6)
			ForEach(SettingsSection.allCases) { group in
				Text(group.title).font(Typography.meta.weight(.medium)).foregroundStyle(.secondary)
					.padding(.horizontal, 10).padding(.top, group == .general ? 6 : 14).padding(.bottom, 4)
				ForEach(group.pages) { page in
					SidebarRow(icon: page.icon, title: page.title, badge: 0, tint: nil, isSelected: store.settingsPage == page) {
						store.settingsPage = page
					}
				}
			}
			Spacer(minLength: 0)
		}
		.padding(.horizontal, Self.gutter)
		.frame(maxHeight: .infinity, alignment: .top)
	}

	private var mailMenu: some View {
		ScrollView {
			VStack(alignment: .leading, spacing: 2) {
				topList
				if hasAccounts { allFolders } else { ownFolders }
			}
			.padding(.horizontal, Self.gutter)
			.padding(.bottom, 12)
		}
	}

	/// The same gutter on the left and the right of the sidebar.
	static let gutter: CGFloat = 10

	/// Whether there is more than one account, so rows open into them.
	private var hasAccounts: Bool { store.homeViewID != nil }

	// MARK: Mailboxes

	/// INBOX first, then the rest in the order they are used.
	private static let order: [UnifiedViewKind] = [.inbox, .sent, .trash, .drafts, .starred, .archive, .spam]
	/// The rows that open into the accounts.
	private static let divided: Set<UnifiedViewKind> = [.inbox, .sent, .trash]

	private func collapsed(_ id: String) -> Bool { store.collapsedSections.contains(id) }

	/// INBOX starts open and the others closed, so each keeps its state under a key of its own kind.
	private func isOpen(_ kind: UnifiedViewKind) -> Bool {
		kind == .inbox ? !collapsed("box:inbox") : collapsed("open:box:" + kind.rawValue)
	}

	private func toggle(_ kind: UnifiedViewKind) {
		withAnimation(.snappy(duration: 0.2)) { store.toggleSection(kind == .inbox ? "box:inbox" : "open:box:" + kind.rawValue) }
	}

	/// Whether the row over all accounts (not one account's, and not an inbox view) is what is listed.
	private func isSelected(_ item: SidebarItem) -> Bool {
		store.settingsPage == nil && store.focus == nil && store.activeViewID == store.homeViewID && store.sidebar == item
	}

	/// Each view lists all accounts together; INBOX, Sent and Trash open into one row per account.
	private var topList: some View {
		let groups = store.sidebarGroups
		return VStack(alignment: .leading, spacing: 2) {
			ForEach(Self.order.filter { store.unifiedShows($0) }) { kind in
				let divides = groups.count > 1 && Self.divided.contains(kind)
				SidebarRow(icon: kind.icon, title: kind.title, badge: kind == .inbox ? store.unreadCount(for: kind.item) : 0, tint: nil,
						   isSelected: isSelected(kind.item),
						   drop: roleDrop(kind, accountID: nil),
						   disclosure: divides ? .init(isOpen: isOpen(kind)) { toggle(kind) } : nil) {
					store.openTopItem(kind.item)
				}
				if divides && isOpen(kind) {
					// Held together by a line under the middle of the row's icon.
					VStack(alignment: .leading, spacing: 2) {
						ForEach(groups) { group in accountRow(kind, group) }
					}
					.padding(.leading, 28)
					.overlay(alignment: .leading) {
						Capsule().fill(Color.primary.opacity(0.16)).frame(width: 1).padding(.leading, 17.5).padding(.vertical, 2)
					}
					.padding(.vertical, 1)
				}
				if kind == .inbox { customRows }
			}
			// The tabs stay when INBOX itself is turned off in Settings.
			if !store.unifiedShows(.inbox) { customRows }
		}
		.padding(.top, 4)
	}

	/// One account's (or inbox's) own INBOX, Sent or Trash.
	@ViewBuilder
	private func accountRow(_ kind: UnifiedViewKind, _ group: MailStore.SidebarGroup) -> some View {
		if kind == .inbox || store.hasRole(kind == .sent ? "sent" : "trash", accountID: group.account.id, inbox: group.inbox) {
			SidebarRow(icon: kind.icon, account: (group.account.id, AvatarCache.key(account: group.account.id, mailbox: group.inbox?.id)), title: group.title,
					   badge: kind == .inbox ? store.unreadCount(accountID: group.account.id, inbox: group.inbox) : 0, tint: nil,
					   isSelected: store.settingsPage == nil && store.focus == group.focus && store.sidebar == kind.item,
					   drop: roleDrop(kind, accountID: group.account.id)) {
				store.openGroupItem(kind.item, in: group)
			}
			.help(group.help)
			.contextMenu {
				Menu(L("Account Color", "Kolor skrzynki")) {
					ForEach(AccountColor.allCases) { color in
						Toggle(isOn: Binding(
							get: { store.profiles.color(group.account.id) == color },
							set: { _ in store.profiles.setColor(color, accountID: group.account.id) })) {
							// Menus leave icons out unless asked for them.
							Label { Text(color.title) } icon: { Image(nsImage: color.image) }.labelStyle(.titleAndIcon)
						}
					}
				}
			}
		}
	}

	/// The inbox views and the tabs made in Settings, each with its unread count.
	@ViewBuilder
	private var customRows: some View {
		ForEach(store.inboxViews) { view in
			SidebarRow(icon: .smartMailbox, title: view.name, badge: store.unreadCount(of: view), tint: nil,
					   isSelected: store.settingsPage == nil && store.activeViewID == view.id) {
				store.selectView(view.id)
			}
		}
		ForEach(store.customTabs) { tab in
			let item = SidebarItem.customTab(tab.id)
			SidebarRow(icon: tab.appIcon, title: tab.name, badge: store.unreadCount(for: item), tint: nil, isSelected: isSelected(item)) {
				store.openTopItem(item)
			}
		}
	}

	/// Inbox, Archive, Spam and Trash take dropped messages; the other views do not.
	private func roleDrop(_ kind: UnifiedViewKind, accountID: String?) -> SidebarDrop? {
		guard [.inbox, .archive, .spam, .trash].contains(kind) else { return nil }
		return SidebarDrop(
			dragging: { store.draggingIDs },
			accepts: { store.canDrop($0, on: kind, accountID: accountID) },
			perform: { store.drop($0, on: kind, accountID: accountID) })
	}

	// MARK: Folders and labels

	/// A folder or label row: of one of several accounts, its icon in the account's color, or of the only one.
	private func folderRow(_ box: Mailbox, group: MailStore.SidebarGroup?) -> some View {
		let item: SidebarItem = group != nil && hasAccounts
			? .mailbox(ViewMessageID.make(account: group!.account.id, message: box.id)) : .mailbox(box.id)
		let gmail = (group?.account ?? store.account).map(store.isGmailAccount) ?? false
		return SidebarRow(
			icon: gmail ? .label : .folder, title: box.name, badge: Int(box.unreadEmails),
			tint: hasAccounts ? group.map { store.profiles.color($0.account.id).tint } : nil,
			isSelected: store.settingsPage == nil && store.focus == group?.focus && store.sidebar == item,
			drop: SidebarDrop(
				dragging: { store.draggingIDs },
				accepts: { store.canDrop($0, into: box) },
				perform: { store.drop($0, into: box) })
		) {
			if let group { store.openGroupItem(item, in: group) } else { store.openTopItem(item) }
		}
		// Shown before the server has made it.
		.opacity(MailStore.isPending(box) ? 0.5 : 1)
		.contextMenu {
			if !MailStore.isPending(box), let account = group?.account ?? store.account, let support = store.folderSupport(accountID: account.id) {
				if support.canRename {
					Button(support.noun.lowercased().hasPrefix("label") ? L("Rename Label…", "Zmień nazwę etykiety…") : L("Rename Folder…", "Zmień nazwę folderu…")) { store.folderRequest = .init(accountID: account.id, kind: .rename(box)) }
				}
				if support.canDelete {
					Button(support.noun.lowercased().hasPrefix("label") ? L("Delete Label…", "Usuń etykietę…") : L("Delete Folder…", "Usuń folder…"), role: .destructive) { store.folderRequest = .init(accountID: account.id, kind: .delete(box)) }
				}
			}
		}
	}

	/// The folders and labels of every account in one section, each in its account's color.
	@ViewBuilder
	private var allFolders: some View {
		let id = "all-folders"
		let creators = store.accountList.filter { store.canCreateFolders(accountID: $0.id) }
		HStack(spacing: 0) {
			foldHeading(L("Labels and Folders", "Etykiety i foldery"), isOpen: !collapsed(id)) { store.toggleSection(id) }
			if !creators.isEmpty {
				Menu {
					ForEach(creators) { account in
						Button(store.isGmailAccount(account) ? L("New Label in \(store.accountName(account))…", "Nowa etykieta w: \(store.accountName(account))…") : L("New Folder in \(store.accountName(account))…", "Nowy folder w: \(store.accountName(account))…")) {
							store.folderRequest = .init(accountID: account.id, kind: .create(parentID: store.inboxAddresses(of: account.id).first?.id))
						}
					}
				} label: {
					HIcon(.add, size: 12).foregroundStyle(.secondary).frame(width: 22, height: 18).contentShape(Rectangle())
				}
				.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
				.padding(.trailing, 10).padding(.top, 14).padding(.bottom, 4)
				.help(L("New Label or Folder", "Nowa etykieta lub folder"))
			}
		}
		if !collapsed(id) {
			ForEach(store.sidebarGroups) { group in
				ForEach(store.customFolders(of: group.account.id, inbox: group.inbox)) { box in folderRow(box, group: group) }
			}
		}
	}

	/// The only account's folders or labels.
	@ViewBuilder
	private var ownFolders: some View {
		let folders = store.scopeFolders
		let canCreate = store.account.map { store.canCreateFolders(accountID: $0.id) } ?? false
		if folders.isEmpty && canCreate {
			// Nothing to list yet: a button stands in for the section until one is made.
			let noun = store.isGmail ? L("label", "etykietę") : L("folder", "folder")
			SidebarRow(icon: .add, title: L("Add \(noun)", "Dodaj \(noun)"), badge: 0, tint: nil, isSelected: false) {
				guard let account = store.account else { return }
				store.folderRequest = .init(accountID: account.id, kind: .create(parentID: store.inboxAddresses.first?.id))
			}
			.padding(.top, 10)
		} else if !folders.isEmpty {
			let subID = "open:inbox-folders"
			let open = store.collapsedSections.contains(subID)
			foldHeading(store.isGmail ? L("Labels", "Etykiety") : L("Folders", "Foldery"), isOpen: open, onAdd: canCreate ? {
				guard let account = store.account else { return }
				store.folderRequest = .init(accountID: account.id, kind: .create(parentID: store.inboxAddresses.first?.id))
			} : nil) { store.toggleSection(subID) }
			if open { ForEach(folders) { box in folderRow(box, group: nil) } }
		}
	}

	/// A small collapsible section heading.
	/// `onAdd` puts a + at the right end.
	private func foldHeading(_ title: String, isOpen: Bool, onAdd: (() -> Void)? = nil, toggle: @escaping () -> Void) -> some View {
		HStack(spacing: 0) {
			Button {
				withAnimation(.snappy(duration: 0.2)) { toggle() }
			} label: {
				HStack(spacing: 5) {
					Text(title).font(Typography.meta.weight(.medium)).lineLimit(1)
					HIcon(.chevronRight, size: 10).rotationEffect(.degrees(isOpen ? 90 : 0))
					Spacer(minLength: 0)
				}
				.foregroundStyle(.secondary)
				.contentShape(Rectangle())
			}
			.buttonStyle(.plain)
			.help(isOpen ? L("Hide \(title)", "Ukryj: \(title)") : L("Show \(title)", "Pokaż: \(title)"))
			if let onAdd { addButton(title: title, action: onAdd) }
		}
		.padding(.horizontal, 10).padding(.top, 14).padding(.bottom, 4)
	}

	private func addButton(title: String, action: @escaping () -> Void) -> some View {
		let help = title == L("Labels", "Etykiety") ? L("New Label", "Nowa etykieta") : title == L("Folders", "Foldery") ? L("New Folder", "Nowy folder") : L("Add", "Dodaj")
		return Button(action: action) {
			HIcon(.add, size: 12).foregroundStyle(.secondary).frame(width: 22, height: 18).contentShape(Rectangle())
		}
		.buttonStyle(.plain)
		.help(help)
	}

	// MARK: Footer

	/// The brand and version as a footnote, with a connection note above it when offline.
	private var footer: some View {
		VStack(alignment: .leading, spacing: 4) {
			if let note = store.connectionNote {
				Text(note).font(.footnote).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
			}
			// Inside Settings the menu above is the way around, so this entry is only for the mail view.
			if store.settingsPage == nil {
				UpdateNotice()
				HStack(spacing: 8) {
					ComposeButton(title: store.minimizedDraft == nil ? L("New Message", "Nowa wiadomość") : L("Drafting…", "Piszesz…")) { store.newMessage() }
						.help(store.minimizedDraft == nil ? L("New Message (⌘N)", "Nowa wiadomość (⌘N)") : L("Continue your draft (⌘N)", "Kontynuuj wersję roboczą (⌘N)"))
					SettingsButton { store.settingsPage = .general }
				}
			}
		}
		.frame(maxWidth: .infinity, alignment: .leading)
		.padding(.horizontal, Self.gutter).padding(.top, 8).padding(.bottom, 12)
	}
}

/// One sidebar line: glyph, name, unread count. Selected rows fill like PiCode's, hovered rows lift faintly.
private struct SidebarRow: View {
	/// The chevron that opens the row into the accounts.
	struct Disclosure {
		var isOpen: Bool
		var toggle: () -> Void
	}

	var icon: AppIcon
	/// An account's row: its picture in the icon's place, and its color as a dot at the end.
	var account: (id: String, avatarKey: String)? = nil
	var title: String
	var badge: Int
	var tint: Color?
	var isSelected: Bool
	/// When set, messages dragged from the list can be dropped here.
	var drop: SidebarDrop? = nil
	var disclosure: Disclosure? = nil
	var action: () -> Void

	@State private var isHovering = false
	@State private var isDropTarget = false

	/// An open row shows its unread count in the chevron's place until the pointer is over it.
	private var showsChevron: Bool {
		guard let disclosure else { return false }
		return badge == 0 || !disclosure.isOpen || isHovering
	}

	var body: some View {
		Button(action: action) {
			HStack(spacing: 10) {
				if let account {
					ProfileAvatar(key: account.avatarKey, name: title, size: 20).padding(.vertical, -2)
				} else {
					HIcon(icon, size: 16).foregroundStyle(isSelected ? AppTheme.sidebarSelectionIcon : tint ?? Color.secondary)
				}
				Text(title).font(Typography.body.weight(isSelected ? .medium : .regular)).lineLimit(1)
					.foregroundStyle(Color.primary.opacity(0.94))
				Spacer(minLength: 4)
				if badge > 0 {
					Text(badge > 999 ? "999+" : "\(badge)")
						.font(Typography.meta.weight(isSelected ? .medium : .regular)).monospacedDigit()
						.foregroundStyle(.secondary)
						.opacity(showsChevron && disclosure?.isOpen == true ? 0 : 1)
						.accessibilityLabel(L("\(badge) unread", plural(badge, "\(badge) nieprzeczytana", "\(badge) nieprzeczytane", "\(badge) nieprzeczytanych")))
				}
				if let account { AccountDot(accountID: account.id).padding(.leading, -1) }
				if let disclosure, badge == 0 || !disclosure.isOpen { Color.clear.frame(width: 14, height: 1) }
			}
			.padding(.horizontal, 10)
			.padding(.vertical, 7)
			.background(
				RoundedRectangle(cornerRadius: 8, style: .continuous)
					.fill(isSelected ? AppTheme.sidebarSelectionFill : (isHovering ? AppTheme.rowHighlight : .clear))
			)
			.overlay(
				RoundedRectangle(cornerRadius: 8, style: .continuous)
					.fill(Color.accentColor.opacity(isDropTarget ? 0.16 : 0))
					.strokeBorder(Color.accentColor.opacity(isDropTarget ? 0.9 : 0), lineWidth: 1.5)
			)
			.contentShape(Rectangle())
		}
		.buttonStyle(.plain)
		// Beside the row's own button, not inside it, so opening the accounts does not open the list.
		.overlay(alignment: .trailing) {
			if let disclosure {
				Button(action: disclosure.toggle) {
					HIcon(.chevronRight, size: 11).foregroundStyle(.secondary)
						.rotationEffect(.degrees(disclosure.isOpen ? 90 : 0))
						.frame(width: 28, height: 28).contentShape(Rectangle())
				}
				.buttonStyle(.plain)
				.opacity(showsChevron ? 1 : 0)
				.help(disclosure.isOpen ? L("Hide Accounts", "Ukryj konta") : L("Show Accounts", "Pokaż konta"))
				.padding(.trailing, 2)
			}
		}
		.onHover { isHovering = $0 }
		.onDrop(of: [.nuboMessages], delegate: MessageDropDelegate(
			dragging: { drop?.dragging() ?? [] },
			accepts: { ids in drop?.accepts(ids) ?? false },
			perform: { ids in drop?.perform(ids) },
			isTargeted: $isDropTarget))
		.animation(.easeOut(duration: 0.12), value: isDropTarget)
		// Fades in and out like Ustawienia below.
		.animation(.easeOut(duration: 0.18), value: isHovering)
	}
}


/// What a sidebar row does with messages dropped on it.
struct SidebarDrop {
	var dragging: () -> [String]
	var accepts: ([String]) -> Bool
	var perform: ([String]) -> Void
}

/// A round profile picture, or the initials on a hashed-color circle when there is none (the cache
/// tries the server's picture, then Gravatar, before this).
struct ProfileAvatar: View {
	@Environment(MailStore.self) private var store
	var key: String
	var name: String
	var size: CGFloat

	var body: some View {
		Group {
			if let image = store.avatars.images[key] {
				Image(nsImage: image).resizable().scaledToFill()
			} else {
				Text(initials)
					.font(.system(size: size * 0.42, weight: .semibold))
					.foregroundStyle(AvatarStyle.text)
					.frame(maxWidth: .infinity, maxHeight: .infinity)
					.background(AvatarStyle.background(for: key))
			}
		}
		.frame(width: size, height: size)
		.clipShape(Circle())
	}

	private var initials: String {
		let letter = name.trimmingCharacters(in: .whitespaces).first.map { String($0).uppercased() }
		return letter ?? "?"
	}
}

/// An account's color, at the end of its row in the sidebar and of each of its messages in the list.
struct AccountDot: View {
	@Environment(MailStore.self) private var store
	var accountID: String

	var body: some View {
		let name = store.accountList.first { $0.id == accountID }.map(store.accountName) ?? ""
		Circle().fill(store.profiles.color(accountID).fill)
			.frame(width: 6, height: 6)
			// A larger target than the dot itself, for the name under the pointer.
			.padding(.vertical, 4)
			.contentShape(Rectangle())
			.help(name)
			.accessibilityElement()
			.accessibilityLabel(name)
	}
}

/// The height New Message and Settings share.
private let footerButtonHeight: CGFloat = 36

/// Settings, a square as tall as New Message beside it.
private struct SettingsButton: View {
	let action: () -> Void
	@State private var hovering = false

	var body: some View {
		Button(action: action) {
			HIcon(.settings, size: 17)
				.foregroundStyle(hovering ? AppTheme.sidebarSelectionIcon : Color.secondary)
				.frame(width: footerButtonHeight, height: footerButtonHeight)
				.background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(AppTheme.sidebarButtonFill))
				.contentShape(Rectangle())
		}
		.buttonStyle(.plain)
		.linkCursor()
		.onHover { hovering = $0 }
		.animation(.easeOut(duration: 0.18), value: hovering)
		.help(L("Settings (⌘,)", "Ustawienia (⌘,)"))
		.accessibilityLabel(L("Settings", "Ustawienia"))
	}
}

/// New Message: near-black, full blue with a glow under the pointer, and it gives a little under the click.
private struct ComposeButton: View {
	let title: String
	let action: () -> Void
	@State private var hovering = false
	@State private var pressed = false

	var body: some View {
		HStack(spacing: 6) {
			HIcon(.compose, size: 15)
			Text(title)
		}
		.font(.system(size: 13, weight: .medium))
		.foregroundStyle(hovering ? Color.white : AppTheme.prominentPillText)
		.frame(maxWidth: .infinity)
		.frame(height: footerButtonHeight)
		.background {
			ZStack {
				RoundedRectangle(cornerRadius: 10, style: .continuous).fill(AppTheme.prominentPillFill)
				RoundedRectangle(cornerRadius: 10, style: .continuous)
					.fill(AppTheme.prominentPillHover)
					.blueGlow()
					.opacity(hovering ? 1 : 0)
			}
		}
		.scaleEffect(pressed ? 0.97 : 1)
		.contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
		.linkCursor()
		.onHover { hovering = $0 }
		.gesture(
			DragGesture(minimumDistance: 0)
				.onChanged { _ in pressed = true }
				.onEnded { value in
					pressed = false
					if abs(value.translation.width) < 30 && abs(value.translation.height) < 30 { action() }
				}
		)
		.animation(.easeOut(duration: 0.16), value: hovering)
		.animation(.spring(response: 0.12, dampingFraction: 0.6), value: pressed)
		.accessibilityAddTraits(.isButton)
		.accessibilityAction { action() }
	}
}
