import SwiftUI
import NuboCore

struct RootView: View {
	@Environment(MailStore.self) private var store

	var body: some View {
		Group {
			switch store.phase {
			case .ready: ContentView()
			// No account: the sign-in form sits alone in the middle of the window, with no popup.
			case .signedOut:
				ZStack {
					AppTheme.background
					SignInView(isPopup: false)
				}
				.ignoresSafeArea()
			case .connecting: AppTheme.background
			}
		}
		// Hidden only while the saved account is being looked for, so neither view flashes up first.
		.background(WindowVisibility(isVisible: store.phase != .connecting))
		.background(MovableByBackground(isOn: store.phase == .signedOut))
	}
}

/// Lets the window be dragged by its empty background, for the sign-in screen, which has no titlebar to grab.
private struct MovableByBackground: NSViewRepresentable {
	var isOn: Bool

	final class Host: NSView {
		var isOn = false { didSet { window?.isMovableByWindowBackground = isOn } }
		override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); window?.isMovableByWindowBackground = isOn }
	}

	func makeNSView(context: Context) -> Host { Host() }
	func updateNSView(_ view: Host, context: Context) { view.isOn = isOn }
}

/// The window: a translucent chrome holding the titlebar band and the sidebar, with
/// one rounded card set into it for the message list and the reader.
struct ContentView: View {
	@Environment(MailStore.self) private var store
	@State private var isSidebarVisible = true
	@State private var windowWidth: CGFloat = 0
	/// The sidebar shown over the content, when the window is too narrow to dock it.
	@State private var drawerOpen = false
	@AppStorage("listWidth") private var listWidth: Double = 330
	@AppStorage("sidebarWidth") private var sidebarWidth: Double = 264
	@AppStorage(NotificationSettings.enabledKey) private var notificationsOn = true
	@State private var listWidthAtDragStart: Double?
	@State private var sidebarWidthAtDragStart: Double?
	@FocusState private var searchFocused: Bool
	@State private var moreOpen = false
	@Environment(\.colorScheme) private var colorScheme
	@AppStorage(AppAppearance.key) private var appearance = AppAppearance.system.rawValue

	/// Dark Glass: the columns stay light inside the dark window.
	private var columnScheme: ColorScheme? { (AppAppearance(rawValue: appearance) ?? .system).lightColumns ? .light : nil }

	/// The window's own width is what the columns are laid out for. It is read from a reader that sits
	/// outside the content: the content's own size cannot be used, because it can never be less than
	/// its columns need, so a window narrower than that would be measured as wide as the columns.
	var body: some View {
		GeometryReader { proxy in
			mainContent
				.frame(width: proxy.size.width, height: proxy.size.height)
				.onChange(of: proxy.size.width, initial: true) { _, width in windowWidth = width }
		}
	}

	@ViewBuilder
	private var mainContent: some View {
		@Bindable var store = store
		let inset = WindowChromeMetrics.cardInset
		let sideDocked = sidebarDocked
		let sideW = dockedSidebarW
		HStack(spacing: 0) {
			HStack(spacing: 0) {
				if sideDocked {
					SidebarView()
						.frame(width: sideW)
						// A grab handle on the sidebar's trailing edge, over its empty gutter.
						.overlay(alignment: .trailing) {
							ResizeHandle { translation in
								if sidebarWidthAtDragStart == nil { sidebarWidthAtDragStart = sidebarWidth }
								sidebarWidth = min(380, max(220, (sidebarWidthAtDragStart ?? sidebarWidth) + Double(translation)))
							} onEnded: { sidebarWidthAtDragStart = nil }
						}
						.transition(.move(edge: .leading).combined(with: .opacity))
				}
				card
					.padding(.leading, sideDocked ? 0 : inset)
					.padding(.trailing, inset)
					.padding(.bottom, inset)
			}
		}
		.padding(.top, WindowChromeMetrics.titlebarHeight)
		.frame(maxWidth: .infinity, maxHeight: .infinity)
		.background { ZStack { WindowVibrancy(); AppTheme.chrome } }
		.overlay(alignment: .topLeading) { sidebarDrawer }
		.overlay(alignment: .topLeading) { titlebarLeading }
		.overlay(alignment: .topLeading) { if store.settingsPage == nil && !(layout.single && store.selectedID != nil) { titlebarSearch } }
		.overlay(alignment: .topTrailing) { if store.settingsPage == nil { titlebarTrailing } }
		.animation(.easeInOut(duration: 0.2), value: isSidebarVisible)

		.onChange(of: layout.showSidebar) { _, docked in if docked { drawerOpen = false } }
		.onChange(of: store.sidebar) { _, _ in drawerOpen = false }
		.onChange(of: store.settingsPage) { _, _ in drawerOpen = false }
		.ignoresSafeArea()
		.coordinateSpace(name: "nubomailRoot")
		// An empty toolbar keeps the unified titlebar band, which centres the traffic lights on
		// `titlebarRowCenter`; everything in the band is drawn by this view.
		.toolbar {
			if #available(macOS 26.0, *) {
				// Without this macOS 26 draws a glass backing behind the empty item: a thin line beside the traffic lights.
				ToolbarItem(placement: .navigation) { Color.clear.frame(width: 1, height: 1) }.sharedBackgroundVisibility(.hidden)
			} else {
				ToolbarItem(placement: .navigation) { Color.clear.frame(width: 1, height: 1) }
			}
		}
		.toolbarBackground(.hidden, for: .windowToolbar)
		.overlay { if let session = store.imageEditor { ImageEditorView(session: session) { store.imageEditor = nil }.id(session.id).transition(.opacity) } }
		.sheet(item: $store.compose) { draft in ComposeView(draft: draft) }
		.sheet(isPresented: $store.showAddAccount) { SignInView(isPopup: true) }
		.sheet(item: $store.original) { message in OriginalMessageView(message: message) }
	.sheet(item: $store.inboxViewEditor) { view in
		InboxViewEditor(view: view, isNew: !store.inboxViews.contains { $0.id == view.id })
	}
		.sheet(item: $store.folderRequest) { request in FolderEditor(request: request) }
		.sheet(item: $store.customTabEditor) { tab in
			CustomTabEditor(tab: tab, isNew: !store.customTabs.contains { $0.id == tab.id })
		}
		.onChange(of: store.sidebar) { _, _ in store.sidebarChanged() }
		.onChange(of: store.unreadOnly) { _, _ in store.reload() }
		.onChange(of: store.searchText) { _, _ in store.searchChanged() }
		.overlay(alignment: .top) {
			if let banner = store.banner {
				BannerView(title: banner) { store.banner = nil }
					.padding(.top, WindowChromeMetrics.titlebarHeight + 8)
					.transition(.move(edge: .top).combined(with: .opacity))
			}
		}
		.overlay(alignment: .bottomLeading) {
			if let toast = store.toast {
				// As wide as the sidebar and just above New Message, which is never covered.
				let showsFooter = (sideDocked || drawerOpen) && store.settingsPage == nil
				ToastView(toast: toast, width: sideDocked ? max(236, sideW - SidebarView.gutter * 2) : 280)
					.padding(.leading, SidebarView.gutter)
					.padding(.bottom, showsFooter ? 60 : 20)
					.onTapGesture { store.toast = nil }
					.transition(.move(edge: .bottom).combined(with: .opacity))
			}
		}
		.animation(.easeInOut(duration: 0.2), value: store.banner)
		.animation(.snappy(duration: 0.3), value: store.toast)
	}

	// MARK: Layout

	/// Which columns fit, and how wide. The window never overflows: columns first squeeze to their
	/// minimum widths, then close in this order: sidebar, message list. With only the reader left,
	/// only the reader is left.
	struct PaneLayout {
		var showSidebar: Bool
		var sidebarW: CGFloat
		var showList: Bool
		var listW: CGFloat
		/// One column at a time: the list, or the open message.
		var single: Bool { !showList }
	}

	private static let sidebarMin: CGFloat = 220
	private static let listMin: CGFloat = 280
	private static let readerMin: CGFloat = 320

	private var layout: PaneLayout { computeLayout(sidebar: isSidebarVisible) }

	private func computeLayout(sidebar wantSidebar: Bool) -> PaneLayout {
		let width = windowWidth > 0 ? windowWidth : 1180
		let space = width - WindowChromeMetrics.cardInset * 2 - Self.readerMin
		let s = CGFloat(sidebarWidth), l = CGFloat(listWidth)
		if wantSidebar, space >= Self.sidebarMin + Self.listMin {
			if s + l <= space { return PaneLayout(showSidebar: true, sidebarW: s, showList: true, listW: l) }
			let slack = (s - Self.sidebarMin) + (l - Self.listMin)
			let t = slack > 0 ? min(1, (space - Self.sidebarMin - Self.listMin) / slack) : 0
			return PaneLayout(showSidebar: true, sidebarW: Self.sidebarMin + (s - Self.sidebarMin) * t,
							  showList: true, listW: Self.listMin + (l - Self.listMin) * t)
		}
		if space >= Self.listMin {
			return PaneLayout(showSidebar: false, sidebarW: s, showList: true, listW: min(l, space))
		}
		return PaneLayout(showSidebar: false, sidebarW: s, showList: false, listW: 0)
	}

	private var sidebarDocked: Bool { layout.showSidebar }

	private var dockedSidebarW: CGFloat {
		layout.sidebarW
	}

	/// Docks or undocks the sidebar when it fits; otherwise slides it over the content and back.
	private func toggleSidebar() {
		withAnimation(.easeInOut(duration: 0.2)) {
			if drawerOpen { drawerOpen = false }
			else if isSidebarVisible && layout.showSidebar { isSidebarVisible = false }
			else if !isSidebarVisible && computeLayout(sidebar: true).showSidebar { isSidebarVisible = true }
			else { drawerOpen = true }
		}
	}

	/// The sidebar over the content, for windows too narrow to dock it. A click outside closes it.
	@ViewBuilder
	private var sidebarDrawer: some View {
		if drawerOpen && !sidebarDocked {
			ZStack(alignment: .topLeading) {
				Color.black.opacity(0.001).contentShape(Rectangle())
					.onTapGesture { withAnimation(.easeInOut(duration: 0.2)) { drawerOpen = false } }
				SidebarView()
					.frame(width: min(CGFloat(sidebarWidth), max(200, windowWidth - 60)))
					.frame(maxHeight: .infinity)
					.background { ZStack { Rectangle().fill(.regularMaterial); AppTheme.chrome } }
					.overlay(alignment: .trailing) { Rectangle().fill(AppTheme.cardStroke).frame(width: 1) }
					.shadow(color: AppTheme.composerShadow, radius: 18, x: 4)
					.padding(.top, WindowChromeMetrics.titlebarHeight)
					.transition(.move(edge: .leading))
			}
		}
	}

	// MARK: Card

	private var card: some View {
		Group {
			if let page = store.settingsPage {
				SettingsView(page: page)
			} else if layout.single {
				// One column: the list until a message is chosen, then the message.
				if store.selectedID == nil { MessageListView() } else { ReaderView() }
			} else {
				HStack(spacing: 0) {
					MessageListView()
						.frame(width: layout.listW)
					PaneDivider { translation in
						if listWidthAtDragStart == nil { listWidthAtDragStart = listWidth }
						listWidth = min(520, max(280, (listWidthAtDragStart ?? listWidth) + Double(translation)))
					} onEnded: { listWidthAtDragStart = nil }
					ReaderView()
						.frame(minWidth: Self.readerMin, maxWidth: .infinity)
				}
			}
		}
		.environment(\.colorScheme, columnScheme ?? colorScheme)
		.background(AppTheme.background)
		// One loader bar along the top of the card: syncing, or a message body loading.
		.overlay(alignment: .top) {
			LoaderBar(isActive: store.isSyncing || store.isSearchingServer || store.isFetchingUnread || (store.selectedID != nil && store.detail == nil))
		}
		.clipShape(RoundedRectangle(cornerRadius: WindowChromeMetrics.cardCornerRadius, style: .continuous))
		.overlay(RoundedRectangle(cornerRadius: WindowChromeMetrics.cardCornerRadius, style: .continuous).stroke(AppTheme.outline, lineWidth: 1))
	}

	// MARK: Titlebar

	/// macOS has notifications off for NuboMail.
	private var blockedBySystem: Bool { store.notifier.authorization == .denied }

	private var titlebarLeading: some View {
		// With the sidebar docked the toggle ends where the sidebar's rows do, and the
		// notification warning sits to its left. Otherwise the toggle starts past the traffic lights.
		let docked = sidebarDocked
		let toggle = TitlebarIconButton(icon: .sidebar, help: L("Toggle sidebar (⌃⌘S)", "Pokaż/ukryj pasek boczny (⌃⌘S)")) { toggleSidebar() }
			.keyboardShortcut("s", modifiers: [.control, .command])
		let warning = TitlebarIconButton(icon: .notificationOff, help: L("Notification is off", "Powiadomienia są wyłączone"), tint: .orange) {
			// macOS blocks it: only System Settings can lift that. Otherwise it is NuboMail's own switch.
			if blockedBySystem { MailNotifier.openSystemSettings() } else { store.settingsPage = .notifications }
		}
		let warns = blockedBySystem || !notificationsOn
		// Each button has a place of its own, so docking and undocking moves them instead of rebuilding them.
		let size = TitlebarIconButton.size, step = TitlebarIconButton.size + 3.5
		let toggleX = docked ? max(0, dockedSidebarW - SidebarView.gutter - size) : WindowChromeMetrics.sidebarToggleLeading
		let warningX = docked ? toggleX - step : toggleX + step
		let backX = toggleX + step + (warns && !docked ? step : 0)
		return ZStack(alignment: .topLeading) {
			if warns { warning.offset(x: warningX) }
			toggle.offset(x: toggleX)
			// Narrow windows show one column at a time; this goes from the message back to the list.
			if layout.single && store.selectedID != nil && store.settingsPage == nil {
				TitlebarIconButton(icon: .arrowLeft, help: L("Back to messages", "Wróć do wiadomości")) { store.select(nil) }
					.offset(x: backX)
			}
		}
		.animation(.easeInOut(duration: 0.2), value: docked)
		.padding(.top, WindowChromeMetrics.titlebarRowCenter - TitlebarIconButton.size / 2)
	}

	/// The search field, always shown over the message list and aligned with its leading edge.
	/// With the sidebar hidden it starts past the sidebar toggle instead.
	private var titlebarSearch: some View {
		@Bindable var store = store
		let leading = searchLeading
		// One column: the field runs to the window's edge.
		let listEnd = layout.showList ? (layout.showSidebar ? layout.sidebarW : 0) + layout.listW : windowWidth - 56
		let width = max(120, listEnd - leading)
		let field = HStack(spacing: 6) {
			HIcon(.search, size: 14).foregroundStyle(.secondary)
			TextField(L("Search", "Szukaj"), text: $store.searchText)
				.textFieldStyle(.plain).font(Typography.body)
				.focused($searchFocused)
				.onExitCommand { store.searchText = ""; searchFocused = false }
			if !store.searchText.isEmpty {
				Button { store.searchText = "" } label: { HIcon(.close, size: 12) }
					.buttonStyle(.light).foregroundStyle(.secondary)
			}
		}
		.padding(.horizontal, 10)
		.frame(width: width, height: 28)
		.background(AppTheme.composerContextFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
		.contentShape(Rectangle())
		.onTapGesture { searchFocused = true }
		// ⌥⌘F focuses the field.
		.background { Button("") { searchFocused = true }.keyboardShortcut("f", modifiers: [.command, .option]).opacity(0).frame(width: 0, height: 0) }
		return field
		.padding(.leading, leading)
		// Measured 6 pt above and below, but the window's edge makes the top look tighter:
		// 7 pt above and 5 pt (plus the card's hairline) below look even.
		.padding(.top, (WindowChromeMetrics.titlebarHeight - 28) / 2 + 1)
	}

	/// Where the search field starts: the list's leading edge, or past the sidebar toggle.
	private var searchLeading: CGFloat {
		let listLeading = layout.showSidebar ? layout.sidebarW : 0
		return max(listLeading, WindowChromeMetrics.sidebarToggleLeading + TitlebarIconButton.size + 8)
	}

	/// Message actions in the order they leave the header as it narrows (first to go, first listed
	/// in `hideOrder`); the ones that go move into the More menu. Flag and More always stay.
	private enum HeaderAction: CaseIterable {
		case reply, replyAll, forward, archive, trash, junk, colors
		static let hideOrder: [HeaderAction] = [.colors, .junk, .forward, .replyAll, .archive, .trash, .reply]
	}

	/// The header actions that apply to this message.
	private func applicableActions(_ message: MessageSummary, role: String?) -> Set<HeaderAction> {
		var set: Set<HeaderAction> = [.trash]
		guard role != "drafts" else { return set }
		set.formUnion([.reply, .forward])
		if store.canReplyAll { set.insert(.replyAll) }
		if role != "archive" { set.insert(.archive) }
		if role != "junk" && role != "sent" { set.insert(.junk) }
		// Only where the body has no dark styles of its own to defer to.
		if colorScheme == .dark, columnScheme == nil, let html = store.detail.flatMap({ $0.summary.id == message.id ? $0.html : nil }),
		   !MessageAppearance.supportsDark(html) {
			set.insert(.colors)
		}
		return set
	}

	/// The width of the header's reader section: from the reader's leading edge (which lines up with
	/// the message content) to where the actions end.
	private var headerActionsSpace: CGFloat {
		guard windowWidth > 0 else { return .infinity }
		let readerLeft = layout.single ? 130 : (layout.showSidebar ? layout.sidebarW : 0) + layout.listW + WindowChromeMetrics.cardInset
		return windowWidth - readerLeft - (WindowChromeMetrics.cardInset + 8) - 20
	}

	/// How wide the header row is with `shown` actions: buttons, separators and the 8pt gaps.
	private func headerActionsWidth(_ shown: Set<HeaderAction>, isDraft: Bool) -> CGFloat {
		func count(_ actions: [HeaderAction]) -> Int { actions.filter(shown.contains).count }
		let first = count([.reply, .replyAll, .forward]), second = count([.archive, .trash, .junk])
		let buttons = first + second + count([.colors]) + (isDraft ? 0 : 2)
		let separators = 1 + (first > 0 ? 1 : 0) + (second > 0 && !isDraft ? 1 : 0)
		let items = buttons + separators
		return CGFloat(buttons) * TitlebarIconButton.size + CGFloat(separators) * 17 + CGFloat(max(items - 1, 0)) * 8
	}

	private func perform(_ action: HeaderAction, on message: MessageSummary) {
		switch action {
		case .reply: store.reply(to: message.id, all: false)
		case .replyAll: store.reply(to: message.id, all: true)
		case .forward: store.forward(message.id)
		case .archive: store.archive(message.id)
		case .trash: store.trash(message.id)
		case .junk: store.junk(message.id)
		case .colors: store.toggleAdaptColors()
		}
	}

	/// Keeps a hidden action's keyboard shortcut working.
	@ViewBuilder
	private func hiddenShortcut(_ action: HeaderAction, message: MessageSummary) -> some View {
		let button = Button("") { perform(action, on: message) }
		switch action {
		case .reply: button.keyboardShortcut("r", modifiers: [.command, .option])
		case .replyAll: button.keyboardShortcut("r", modifiers: [.command, .shift])
		case .forward: button.keyboardShortcut("f", modifiers: [.command, .shift])
		case .archive: button.keyboardShortcut("a", modifiers: [.command, .control])
		case .trash: EmptyView()
		case .junk: button.keyboardShortcut("j", modifiers: [.command, .shift])
		case .colors: EmptyView()
		}
	}

	/// The actions that apply to the selected message, on the card's trailing edge, grouped by
	/// separators. Nothing shows without a selection. As the reader narrows they leave one at a time
	/// into the More menu, and come back as it widens.
	private var titlebarTrailing: some View {
		let message = store.multiSelection.isEmpty ? store.selectedMessage : nil
		let role = message.map { store.role(of: $0) } ?? nil
		let isDraft = role == "drafts"
		var shown = message.map { applicableActions($0, role: role) } ?? []
		let applicable = shown
		for action in HeaderAction.hideOrder where headerActionsWidth(shown, isDraft: isDraft) > headerActionsSpace {
			shown.remove(action)
		}
		let hidden = HeaderAction.allCases.filter { applicable.contains($0) && !shown.contains($0) }
		return HStack(spacing: 8) {
			if let message {
				if !isDraft {
					if shown.contains(.reply) {
						TitlebarIconButton(icon: .reply, help: L("Reply (⌥⌘R)", "Odpowiedz (⌥⌘R)")) { store.reply(to: message.id, all: false) }
							.keyboardShortcut("r", modifiers: [.command, .option])
					}
					if shown.contains(.replyAll) {
						TitlebarIconButton(icon: .replyAll, help: L("Reply All (⇧⌘R)", "Odpowiedz wszystkim (⇧⌘R)")) { store.reply(to: message.id, all: true) }
							.keyboardShortcut("r", modifiers: [.command, .shift])
					}
					if shown.contains(.forward) {
						TitlebarIconButton(icon: .forward, help: L("Forward (⇧⌘F)", "Przekaż dalej (⇧⌘F)")) { store.forward(message.id) }
							.keyboardShortcut("f", modifiers: [.command, .shift])
					}
					if shown.contains(.reply) || shown.contains(.replyAll) || shown.contains(.forward) { separator }
				}
				if shown.contains(.archive) {
					TitlebarIconButton(icon: .archive, help: L("Archive (⌃⌘A)", "Archiwizuj (⌃⌘A)")) { store.archive(message.id) }
						.keyboardShortcut("a", modifiers: [.command, .control])
				}
				if shown.contains(.trash) {
					TitlebarIconButton(icon: .trash, help: L("Move to Trash (⌘⌫)", "Przenieś do kosza (⌘⌫)")) { store.trash(message.id) }
				}
				if shown.contains(.junk) {
					TitlebarIconButton(icon: .junk, help: L("Move to Junk (⇧⌘J)", "Przenieś do spamu (⇧⌘J)")) { store.junk(message.id) }
						.keyboardShortcut("j", modifiers: [.command, .shift])
				}
				if !isDraft {
					if shown.contains(.archive) || shown.contains(.trash) || shown.contains(.junk) { separator }
					if shown.contains(.colors) {
						TitlebarIconButton(
							icon: .colors,
							help: store.adaptColors ? L("Show Original Colors", "Pokaż oryginalne kolory") : L("Adapt Colors to Dark Mode", "Dopasuj kolory do trybu ciemnego"),
							tint: store.adaptColors ? nil : .blue,
							isActive: !store.adaptColors
						) { store.toggleAdaptColors() }
					}
					flagMenu(message)
					moreMenu(message, role: role, hidden: hidden)
				}
				separator
			}
		}
		.background {
			if let message { ForEach(hidden, id: \.self) { hiddenShortcut($0, message: message) }.opacity(0).frame(width: 0, height: 0) }
		}
		.animation(.snappy(duration: 0.2), value: hidden)
		.padding(.trailing, WindowChromeMetrics.cardInset + 8)
		.padding(.top, WindowChromeMetrics.titlebarRowCenter - TitlebarIconButton.size / 2)
	}

	private var separator: some View {
		Rectangle().fill(AppTheme.cardStroke).frame(width: 1, height: 16).padding(.horizontal, 8)
	}

	/// The "…" button and its dropdown: the Settings dropdown's card, opening below the button with
	/// its right edge on the button's.
	private func moreMenu(_ message: MessageSummary, role: String?, hidden: [HeaderAction]) -> some View {
		let unsubscribe = store.detail.flatMap { $0.summary.id == message.id ? UnsubscribeLink.find(in: $0.html) : nil }
		func choose(_ action: () -> Void) {
			withAnimation(.snappy(duration: 0.2)) { moreOpen = false }
			action()
		}
		return TitlebarIconButton(icon: .more, help: L("More", "Więcej"), tint: moreOpen ? .blue : nil, isActive: moreOpen) {
			withAnimation(.snappy(duration: 0.2)) { moreOpen.toggle() }
		}
		.overlay(alignment: .topTrailing) {
			if moreOpen {
				DropdownCard(width: 210, anchor: .topTrailing) {
					// Header actions that no longer fit. Archive, Junk and Trash are already under "Przenieś do".
					let moved = hidden.filter { ![.archive, .trash, .junk].contains($0) }
					ForEach(moved, id: \.self) { action in
						switch action {
						case .reply: DropdownRow(label: L("Reply", "Odpowiedz"), icon: .reply) { choose { perform(action, on: message) } }
						case .replyAll: DropdownRow(label: L("Reply All", "Odpowiedz wszystkim"), icon: .replyAll) { choose { perform(action, on: message) } }
						case .forward: DropdownRow(label: L("Forward", "Przekaż dalej"), icon: .forward) { choose { perform(action, on: message) } }
						case .colors:
							DropdownRow(label: store.adaptColors ? L("Show Original Colors", "Pokaż oryginalne kolory") : L("Adapt Colors to Dark Mode", "Dopasuj kolory do trybu ciemnego"), icon: .colors) {
								choose { perform(action, on: message) }
							}
						case .archive, .trash, .junk: EmptyView()
						}
					}
					if !moved.isEmpty { DropdownDivider() }
					DropdownRow(label: L("Unsubscribe", "Wypisz się"), icon: .unsubscribe, isEnabled: unsubscribe != nil) {
						choose { if let unsubscribe { NSWorkspace.shared.open(unsubscribe) } }
					}
					DropdownRow(label: L("Block Contact", "Zablokuj kontakt"), icon: .block) { choose { store.block(message.sender, messageID: message.id) } }
					DropdownRow(label: L("Show Original", "Pokaż oryginał"), icon: .sourceCode) { choose { store.original = message } }
					DropdownDivider()
					DropdownLabel(title: L("Move to", "Przenieś do"))
					DropdownRow(label: L("Archive", "Archiwum"), icon: .archive, isEnabled: role != "archive") { choose { store.archive(message.id) } }
					DropdownRow(label: "Spam", icon: .junk, isEnabled: role != "junk") { choose { store.junk(message.id) } }
					DropdownRow(label: L("Trash", "Kosz"), icon: .trash, isEnabled: role != "trash") { choose { store.trash(message.id) } }
					let folders = store.moveTargets(for: [message.id])
					if !folders.isEmpty {
						DropdownScroll(maxHeight: 180) {
							ForEach(folders, id: \.id) { box in
								DropdownRow(label: box.name, icon: .folder) { choose { store.move(message.id, to: box) } }
							}
						}
					}
				}
				.offset(y: TitlebarIconButton.size + 6)
			}
		}
		.clickAway(isActive: moreOpen) { withAnimation(.snappy(duration: 0.2)) { moreOpen = false } }
		.onChange(of: message.id) { _, _ in moreOpen = false }
	}

	private func flagMenu(_ message: MessageSummary?) -> some View {
		TitlebarMenu(icon: .flag, help: L("Flag", "Oznacz flagą"), isEnabled: message != nil, primaryAction: {
			if let message { store.toggleFlag(message.id) }
		}) {
			Button(message?.flagged == true ? L("Remove Flag", "Usuń flagę") : L("Flag", "Oznacz flagą")) { if let message { store.toggleFlag(message.id) } }
			Button(message?.seen == true ? L("Mark as Unread", "Oznacz jako nieprzeczytaną") : L("Mark as Read", "Oznacz jako przeczytaną")) {
				if let message { store.setRead(message.id, !message.seen) }
			}
			if store.supportsReminders {
				Divider()
				Button(L("Remind Me Tomorrow", "Przypomnij mi jutro")) {
					if let message { store.remind(message.id, at: Calendar.current.date(byAdding: .day, value: 1, to: .now)) }
				}
				if let message, store.reminders[message.id] != nil {
					Button(L("Clear Reminder", "Usuń przypomnienie")) { store.remind(message.id, at: nil) }
				}
			}
			if store.supportsVIPs {
				Divider()
				Button(store.isVIP(message?.sender) ? L("Remove Sender from VIPs", "Usuń nadawcę z VIP") : L("Add Sender to VIPs", "Dodaj nadawcę do VIP")) {
					if let sender = message?.sender { store.toggleVIP(sender) }
				}
				.disabled(message == nil)
			}
		}
	}
}
