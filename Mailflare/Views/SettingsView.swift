import SwiftUI
import MailflareCore
import UniformTypeIdentifiers
import WebKit

/// The Settings page in the main card, chosen from the sidebar's settings menu.
struct SettingsView: View {
	@Environment(MailStore.self) private var store
	var page: SettingsPage

	var body: some View {
		VStack(spacing: 0) {
			Text(page.title)
				.font(.system(size: 15, weight: .semibold))
				.frame(maxWidth: .infinity, alignment: .leading)
				.padding(.horizontal, 24)
				.frame(height: PaneHeader.height)
			Rectangle().fill(AppTheme.cardStroke).frame(height: 1)
			ScrollView {
				VStack(alignment: .leading, spacing: 22) {
					switch page {
					case .general: GeneralSettings()
					case .notifications: NotificationSettingsPage()
					case .accounts: AccountSettings()
					case .license: LicenseSettings()
					case .support: SupportSettings()
					case .about: AboutSettings()
					}
				}
				.frame(maxWidth: 560, alignment: .leading)
				.padding(24)
				.frame(maxWidth: .infinity, alignment: .top)
			}
		}
		.background(AppTheme.background)
	}
}

// MARK: Building blocks

/// A titled card of rows. Rows are separated with `SettingsDivider`, and each brings its own
/// vertical padding, so a single row and a long list both sit evenly.
/// Set by an open dropdown so its group is drawn above the groups after it.
private struct OpenDropdownKey: PreferenceKey {
	static let defaultValue = false
	static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

struct SettingsGroup<Content: View>: View {
	var title: String
	var footer: String?
	@ViewBuilder var content: Content
	@State private var hasOpenDropdown = false

	var body: some View {
		VStack(alignment: .leading, spacing: 8) {
			Text(title).font(Typography.meta.weight(.medium)).foregroundStyle(.secondary)
			VStack(alignment: .leading, spacing: 0) { content }
				.frame(maxWidth: .infinity, alignment: .leading)
				.padding(.horizontal, 14)
				.background(AppTheme.composerContextFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
			if let footer {
				Text(footer).font(Typography.meta).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
			}
		}
		.onPreferenceChange(OpenDropdownKey.self) { hasOpenDropdown = $0 }
		.zIndex(hasOpenDropdown ? 10 : 0)
	}
}

struct SettingsDivider: View {
	var body: some View { Rectangle().fill(AppTheme.cardStroke).frame(height: 1) }
}

/// One line of a group: content with the group's row padding.
struct SettingsRow<Content: View>: View {
	@ViewBuilder var content: Content

	var body: some View {
		HStack(spacing: 10) { content }
			.frame(maxWidth: .infinity, alignment: .leading)
			.padding(.vertical, 12)
	}
}

/// The label on the left, the switch on the right.
private struct SettingsToggle: View {
	var title: String
	var detail: String?
	@Binding var isOn: Bool

	var body: some View {
		SettingsRow {
			VStack(alignment: .leading, spacing: 2) {
				Text(title).font(Typography.body)
				if let detail {
					Text(detail).font(Typography.meta).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
				}
			}
			Spacer(minLength: 12)
			Toggle("", isOn: $isOn).labelsHidden().toggleStyle(.switch)
		}
	}
}

/// A choice drawn as its current value and a chevron; opening it drops a card like the account
/// dropdown's, with a check on the chosen row.
struct SettingsPicker<Value: Hashable>: View {
	var title: String
	var options: [(label: String, value: Value)]
	@Binding var selection: Value
	/// For lists fetched on demand: shown instead of the options, as skeleton rows, while they load.
	var isLoading = false
	/// Called each time the dropdown opens, so a list can start loading then.
	var onOpen: (() -> Void)?
	var maxHeight: CGFloat = 280
	/// The label when `selection` is not among the options (yet).
	var fallbackLabel: String?
	@State private var isOpen = false
	@State private var isHovering = false
	@State private var query = ""

	/// The options whose label contains what was typed, all of them when nothing was.
	private var matches: [Int] {
		let q = query.trimmingCharacters(in: .whitespaces).lowercased()
		guard !q.isEmpty else { return Array(options.indices) }
		return options.indices.filter { options[$0].label.lowercased().contains(q) }
	}

	private var selectedIndex: Int? { options.firstIndex { $0.value == selection } }

	private var currentLabel: String { options.first { $0.value == selection }?.label ?? fallbackLabel ?? "" }

	var body: some View {
		SettingsRow {
			Text(title).font(Typography.body)
			Spacer(minLength: 12)
			Button {
				withAnimation(.snappy(duration: 0.2)) { isOpen.toggle() }
				if isOpen { onOpen?() }
			} label: {
				HStack(spacing: 6) {
					Text(currentLabel).font(Typography.body)
					HIcon(.chevronDown, size: 12).foregroundStyle(.secondary)
						.rotationEffect(.degrees(isOpen ? 180 : 0))
				}
				.padding(.horizontal, 8).padding(.vertical, 4)
				.background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(isHovering || isOpen ? AppTheme.rowHighlight : .clear))
				.contentShape(Rectangle())
			}
			.buttonStyle(.plain)
			.onHover { isHovering = $0 }
			.overlay(alignment: .topTrailing) {
				if isOpen { dropdown.offset(y: 32) }
			}
			// A click anywhere else closes it.
			.clickAway(isActive: isOpen) { withAnimation(.snappy(duration: 0.2)) { isOpen = false } }
		}
		.zIndex(isOpen ? 10 : 0)
		.preference(key: OpenDropdownKey.self, value: isOpen)
		.onChange(of: isOpen) { _, _ in query = "" }
	}

	private var dropdown: some View {
		DropdownCard(width: 190) {
			if isLoading {
				DropdownScroll(maxHeight: maxHeight) {
					ForEach(0..<5, id: \.self) { _ in
						SkeletonBar(height: 12).padding(.horizontal, 10).padding(.vertical, 9)
					}
				}
			} else {
				// Worked out once here: asking per row would scan the whole list for every row.
				let shown = matches
				if options.count > 8 {
					DropdownSearchField(text: $query) {
						if let first = shown.first { selection = options[first].value; withAnimation(.snappy(duration: 0.2)) { isOpen = false } }
					}
				}
				DropdownScroll(maxHeight: maxHeight, target: query.isEmpty ? selectedIndex.map(String.init) : nil) {
					if shown.isEmpty { DropdownNoResults() }
					ForEach(shown, id: \.self) { index in
						DropdownRow(label: options[index].label, isSelected: options[index].value == selection) {
							selection = options[index].value
							withAnimation(.snappy(duration: 0.2)) { isOpen = false }
						}
						.id(String(index))
					}
				}
			}
		}
	}
}

struct WideButton: View {
	var title: String
	var icon: AppIcon?
	var prominent = false
	var action: () -> Void

	var body: some View {
		Button(action: action) {
			HStack(spacing: 6) {
				if let icon { HIcon(icon, size: 14) }
				Text(title)
			}
			.frame(maxWidth: .infinity)
			.padding(.vertical, 7)
		}
		.buttonStyle(PillButtonStyle(prominent: prominent))
	}
}

// MARK: Pages

private struct GeneralSettings: View {
	@AppStorage(AppAppearance.key) private var appearance = AppAppearance.system.rawValue
	@AppStorage(MessageAppearance.adaptKey) private var adaptColors = true
	@AppStorage(ReadingSettings.markReadDelayKey) private var markReadDelay = 0
	@AppStorage(ReadingSettings.loadRemoteContentKey) private var loadRemote = true
	@AppStorage(ReadingSettings.showAvatarsKey) private var showAvatars = true
	@AppStorage(ReadingSettings.offlineDepthKey) private var offlineDepth = 1000
	@AppStorage(ReadingSettings.pollIntervalKey) private var pollInterval = ReadingSettings.defaultPollInterval
	@Environment(MailStore.self) private var store
	@State private var launchAtLogin = LaunchAtLogin.isEnabled
	@AppStorage(AppLanguage.key) private var language = AppLanguage.current.rawValue

	var body: some View {
		SettingsGroup(title: L("Language", "Język")) {
			SettingsPicker(
				title: L("Interface language", "Język interfejsu"),
				options: AppLanguage.allCases.map { ($0.title, $0.rawValue) },
				selection: Binding(get: { language }, set: { value in
					language = value
					if let chosen = AppLanguage(rawValue: value) { AppLanguage.choose(chosen) }
				}))
			// The text is read once at launch, so a new language needs a restart.
			if language != AppLanguage.current.rawValue {
				SettingsDivider()
				SettingsRow {
					Text(L("Restart Mailflare to switch the language.", "Uruchom Mailflare ponownie, aby zmienić język."))
						.font(Typography.body).foregroundStyle(.secondary)
					Spacer(minLength: 8)
					Button(L("Restart Now", "Uruchom ponownie")) { AppLanguage.relaunch() }
						.buttonStyle(.pillProminent)
				}
			}
		}
		SettingsGroup(title: L("Startup", "Uruchamianie")) {
			SettingsToggle(title: L("Open Mailflare at login", "Otwieraj Mailflare po zalogowaniu"), isOn: Binding(
				get: { launchAtLogin },
				set: { launchAtLogin = $0; if !LaunchAtLogin.set($0) { launchAtLogin = LaunchAtLogin.isEnabled } }
			))
		}
		SettingsGroup(title: L("Appearance", "Wygląd")) {
			SettingsPicker(
				title: L("Theme", "Motyw"),
				options: AppAppearance.allCases.map { ($0.title, $0.rawValue) },
				selection: $appearance)
			SettingsDivider()
			SettingsToggle(
				title: L("Adapt message colors in dark mode", "Dopasowuj kolory wiadomości w trybie ciemnym"),
				detail: L("Re-colors mail that has no dark styles of its own. The reader's color button overrides it per sender.", "Zmienia kolory poczty bez własnego stylu ciemnego. Przycisk kolorów w czytniku zmienia to dla danego nadawcy."),
				isOn: $adaptColors)
		}
		SettingsGroup(title: L("Emails", "Wiadomości")) {
			SettingsPicker(
				title: L("Check for new mail", "Sprawdzaj nową pocztę"),
				options: ReadingSettings.pollIntervalOptions,
				selection: $pollInterval)
			SettingsDivider()
			SettingsToggle(
				title: L("Show avatars in the email list", "Pokazuj awatary na liście wiadomości"),
				detail: L("A sender's Gravatar, or their initial on a colored circle.", "Gravatar nadawcy lub jego inicjał na kolorowym kółku."),
				isOn: $showAvatars)
			SettingsDivider()
			SettingsPicker(
				title: L("Mark as read", "Oznaczaj jako przeczytane"),
				options: [(L("Immediately", "Natychmiast"), 0), (L("After 3 seconds", "Po 3 sekundach"), 3), (L("After 10 seconds", "Po 10 sekundach"), 10), (L("Never", "Nigdy"), -1)],
				selection: $markReadDelay)
			SettingsDivider()
			SettingsToggle(
				title: L("Load remote content", "Wczytuj zawartość zdalną"),
				detail: L("Images, styles and fonts a message loads from the internet. Always blocked in Spam.", "Obrazy, style i czcionki wczytywane przez wiadomość z internetu. W spamie zawsze blokowane."),
				isOn: $loadRemote)
		}
		SettingsGroup(title: L("Storage", "Przechowywanie")) {
			SettingsPicker(
				title: L("Keep on this Mac", "Przechowuj na tym Macu"),
				options: [(L("Newest 50 per folder", "Najnowsze 50 na folder"), 50), (L("1,000 per folder", "1000 na folder"), 1000), (L("5,000 per folder", "5000 na folder"), 5000), (L("25,000 per folder", "25 000 na folder"), 25000), (L("Everything", "Wszystko"), Int(UInt32.max))],
				selection: $offlineDepth)
			Text(L("Mail kept here opens, scrolls and searches without waiting for the server. Older mail is downloaded in the background after each sync.", "Przechowywana tu poczta otwiera się, przewija i przeszukuje bez czekania na serwer. Starsza poczta jest pobierana w tle po każdej synchronizacji."))
				.font(Typography.meta).foregroundStyle(.secondary)
				.padding(.horizontal, 14).padding(.bottom, 10)
		}
		.onChange(of: appearance) { _, value in (AppAppearance(rawValue: value) ?? .system).apply() }
		.onChange(of: offlineDepth) { _, value in store.setOfflineDepth(value) }
		.onChange(of: pollInterval) { _, _ in store.pollIntervalsChanged() }
	}
}

private struct NotificationSettingsPage: View {
	@Environment(MailStore.self) private var store
	@AppStorage(NotificationSettings.enabledKey) private var enabled = true
	@AppStorage(NotificationSettings.previewsKey) private var previews = true
	@AppStorage(NotificationSettings.soundKey) private var sound = true
	@AppStorage(NotificationSettings.badgeKey) private var badge = true

	/// On means macOS allows Mailflare's notifications and the app has not muted them itself.
	private var allowSwitch: Binding<Bool> {
		Binding(
			get: { enabled && store.notifier.isAllowed },
			set: { on in
				enabled = on
				guard on else { return }
				switch store.notifier.authorization {
				case .notDetermined: Task { await store.notifier.requestAuthorization() }
				case .denied: MailNotifier.openSystemSettings()
				default: break
				}
			})
	}

	private var allowDetail: String {
		switch store.notifier.authorization {
		case .denied: L("Turned off for Mailflare in System Settings. Turn it on there, then come back.", "Wyłączone dla Mailflare w Ustawieniach systemowych. Włącz je tam i wróć.")
		case .notDetermined: L("Mailflare will ask macOS for permission.", "Mailflare poprosi macOS o pozwolenie.")
		default: L("Alert on new mail in any account's inbox. Turning this off stops Mailflare's alerts; macOS's own setting stays as it is.", "Powiadamiaj o nowej poczcie w skrzynce dowolnego konta. Wyłączenie zatrzymuje powiadomienia Mailflare; ustawienie macOS pozostaje bez zmian.")
		}
	}

	var body: some View {
		SettingsGroup(title: L("Notifications", "Powiadomienia"), footer: L("Mailflare checks for new mail while it is open, as often as set under Preferences or on an account's page. Each account can be muted on its page under Accounts.", "Mailflare sprawdza nową pocztę, gdy jest otwarty, tak często, jak ustawiono w Preferencjach lub na stronie konta. Każde konto można wyciszyć na jego stronie w Kontach.")) {
			SettingsToggle(title: L("Allow notifications", "Zezwalaj na powiadomienia"), detail: allowDetail, isOn: allowSwitch)
			SettingsDivider()
			SettingsRow {
				Text(L("Banner style and sounds for Mailflare are also managed by macOS.", "Styl banerów i dźwięki Mailflare są też zarządzane przez macOS."))
					.font(Typography.meta).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
				Spacer(minLength: 8)
				Button(L("Open System Settings", "Otwórz Ustawienia systemowe")) { MailNotifier.openSystemSettings() }
					.buttonStyle(.pill)
			}
			SettingsDivider()
			SettingsToggle(title: L("Show previews", "Pokazuj podgląd"), detail: L("Include the sender and subject. Off, a notification only says there is new mail.", "Dołącz nadawcę i temat. Gdy wyłączone, powiadomienie mówi tylko, że jest nowa poczta."), isOn: $previews)
				.disabled(!allowSwitch.wrappedValue)
			SettingsDivider()
			SettingsToggle(title: L("Play a sound", "Odtwarzaj dźwięk"), isOn: $sound)
				.disabled(!allowSwitch.wrappedValue)
			SettingsDivider()
			SettingsToggle(title: L("Show unread count on the Dock icon", "Pokazuj liczbę nieprzeczytanych na ikonie w Docku"), isOn: $badge)
		}
		.onChange(of: badge) { _, _ in store.updateBadge() }
		.task { await store.notifier.refreshAuthorization() }
		// The user may have changed it in System Settings while Mailflare was in the background.
		.onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
			Task { await store.notifier.refreshAuthorization() }
		}
	}
}

/// The Accounts page: a menu of three tabs, Organize, Accounts and Inbox Views.
private struct AccountSettings: View {
	private enum Tab: String, CaseIterable, Identifiable {
		case accounts = "Accounts", organize = "Organize", views = "Inbox Views", tabs = "Custom Tabs"
		var id: String { rawValue }
		var title: String {
			switch self {
			case .accounts: L("Accounts", "Konta")
			case .organize: L("Organize", "Organizacja")
			case .views: L("Inbox Views", "Widoki skrzynek")
			case .tabs: L("Custom Tabs", "Karty własne")
			}
		}
	}

	@State private var tab: Tab = .accounts

	var body: some View {
		VStack(alignment: .leading, spacing: 22) {
			HStack(spacing: 2) {
				ForEach(Tab.allCases) { item in
					Button { tab = item } label: {
						Text(item.title).font(Typography.body)
							.foregroundStyle(tab == item ? Color.primary : Color.secondary)
							.padding(.horizontal, 12).padding(.vertical, 6)
							.background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(tab == item ? AppTheme.railSelection : .clear))
							.contentShape(Rectangle())
					}
					.buttonStyle(.plain)
				}
				Spacer(minLength: 0)
			}
			switch tab {
			case .organize: OrganizeTab()
			case .accounts: AccountsTab()
			case .views: InboxViewsTab()
			case .tabs: CustomTabsTab()
			}
		}
	}
}

/// Which views the sidebar lists, for the Unified section and for each account alike, and which
/// accounts Unified draws from.
private struct OrganizeTab: View {
	@Environment(MailStore.self) private var store

	var body: some View {
		VStack(alignment: .leading, spacing: 22) {
			SettingsGroup(title: L("Views", "Widoki"), footer: L("On: listed below Today for everything in the account dropdown. Off: listed in the section of each inbox instead.", "Włączone: pod „Dzisiaj” dla wszystkiego z listy kont. Wyłączone: w sekcji każdej skrzynki.")) {
				ForEach(Array(UnifiedViewKind.allCases.enumerated()), id: \.element.id) { index, kind in
					if index > 0 { SettingsDivider() }
					SettingsRow {
						HIcon(kind.icon, size: 16).foregroundStyle(.secondary).frame(width: 22)
						Text(kind.title).font(Typography.body)
						Spacer(minLength: 12)
						Toggle("", isOn: Binding(get: { store.unifiedShows(kind) }, set: { store.setUnified(kind, shown: $0) }))
							.labelsHidden().toggleStyle(.switch)
					}
				}
			}
		}
	}
}

/// Tabs under Today in the sidebar: Today itself, which is fixed, and the ones made here.
private struct CustomTabsTab: View {
	@Environment(MailStore.self) private var store

	var body: some View {
		VStack(alignment: .leading, spacing: 22) {
			SettingsGroup(title: L("Built in", "Wbudowane")) {
				row(.today) { Text(L("Built in", "Wbudowane")).font(Typography.meta).foregroundStyle(.tertiary) }
			}
			SettingsGroup(
				title: L("Custom Tabs", "Karty własne"),
				footer: L("Tabs are listed under Today and show the Inbox mail that matches their rules, with the unread count beside them. The newest 1,000 messages of each inbox are checked.", "Karty są wyświetlane pod „Dzisiaj” i pokazują pocztę ze skrzynki odbiorczej zgodną z ich regułami, z liczbą nieprzeczytanych obok. Sprawdzanych jest 1000 najnowszych wiadomości każdej skrzynki.")
			) {
				if store.customTabs.isEmpty {
					SettingsRow { Text(L("No custom tabs yet", "Brak kart własnych")).font(Typography.body).foregroundStyle(.secondary) }
				}
				ForEach(Array(store.customTabs.enumerated()), id: \.element.id) { index, tab in
					if index > 0 { SettingsDivider() }
					row(tab) {
						Button(L("Edit", "Edytuj")) { store.customTabEditor = tab }.buttonStyle(.pill)
						Button(L("Delete", "Usuń")) { store.deleteCustomTab(tab.id) }.buttonStyle(.pill).foregroundStyle(.red)
					}
				}
			}
			WideButton(title: L("New Custom Tab", "Nowa karta własna"), icon: .add) { store.customTabEditor = CustomTab(rules: [CustomTab.Rule(kind: .from)]) }
		}
	}

	private func row<Trailing: View>(_ tab: CustomTab, @ViewBuilder trailing: () -> Trailing) -> some View {
		SettingsRow {
			HIcon(tab.appIcon, size: 16).foregroundStyle(.secondary).frame(width: 22)
			VStack(alignment: .leading, spacing: 1) {
				Text(tab.name).font(Typography.bodySemibold).lineLimit(1)
				Text(tab.summary.prefix(1).uppercased() + tab.summary.dropFirst()).font(Typography.meta).foregroundStyle(.secondary).lineLimit(2)
			}
			Spacer(minLength: 8)
			trailing()
		}
	}
}

/// Custom inboxes that combine chosen accounts and inboxes.
private struct InboxViewsTab: View {
	@Environment(MailStore.self) private var store

	var body: some View {
		VStack(alignment: .leading, spacing: 22) {
			SettingsGroup(title: L("Unified Inbox", "Wspólna skrzynka")) {
				ForEach(Array(store.accountList.enumerated()), id: \.element.id) { index, account in
					let isOn = store.unifiedIncludes(account.id)
					if index > 0 { SettingsDivider() }
					SettingsRow {
						ProfileAvatar(key: AvatarCache.key(account: account.id), name: store.accountName(account), size: 28)
						VStack(alignment: .leading, spacing: 1) {
							Text(store.accountName(account)).font(Typography.body).lineLimit(1)
							Text(account.email).font(Typography.meta).foregroundStyle(.secondary).lineLimit(1)
						}
						Spacer(minLength: 12)
						Toggle("", isOn: Binding(get: { isOn }, set: { store.setUnified(account.id, included: $0) }))
							.labelsHidden().toggleStyle(.switch)
							.disabled(isOn && store.unifiedIncludedCount <= 1)
					}
				}
			}
			if store.inboxViews.isEmpty {
				SettingsGroup(title: L("Custom Inboxes View", "Własny widok skrzynek"), footer: L("An inbox view combines the accounts and inboxes you choose into one list.", "Widok skrzynek łączy wybrane konta i skrzynki w jedną listę.")) {
					SettingsRow {
						Text(L("No inbox views yet", "Brak widoków skrzynek")).font(Typography.body).foregroundStyle(.secondary)
					}
				}
			} else {
				SettingsGroup(title: L("Inbox Views", "Widoki skrzynek")) {
					ForEach(Array(store.inboxViews.enumerated()), id: \.element.id) { index, view in
						if index > 0 { SettingsDivider() }
						SettingsRow {
							VStack(alignment: .leading, spacing: 1) {
								Text(view.name).font(Typography.bodySemibold).lineLimit(1)
								let inboxes = view.members.count, accounts = view.accountIDs.count
								Text(L("\(inboxes) inbox\(inboxes == 1 ? "" : "es") · \(accounts) account\(accounts == 1 ? "" : "s")", "\(inboxes) \(plural(inboxes, "skrzynka", "skrzynki", "skrzynek")) · \(accounts) \(plural(accounts, "konto", "konta", "kont"))"))
									.font(Typography.meta).foregroundStyle(.secondary)
							}
							Spacer(minLength: 8)
							Button(L("Edit", "Edytuj")) { store.inboxViewEditor = view }.buttonStyle(.pill)
							Button(L("Delete", "Usuń")) { store.deleteInboxView(view.id) }.buttonStyle(.pill).foregroundStyle(.red)
						}
					}
				}
			}
			WideButton(title: L("New Inbox View", "Nowy widok skrzynek"), icon: .add) { store.inboxViewEditor = InboxView() }
		}
	}
}

private struct AccountsTab: View {
	@Environment(MailStore.self) private var store
	/// The account whose page is open; nil shows the list. The page slides in from the right.
	@State private var openID: String?
	/// The account waiting on the sign-out confirmation.
	@State private var signingOut: Account?

	var body: some View {
		ZStack(alignment: .top) {
			if let account = store.accountList.first(where: { $0.id == openID }) {
				AccountDetail(account: account) { withAnimation(.snappy(duration: 0.25)) { openID = nil } }
					.transition(.move(edge: .trailing).combined(with: .opacity))
			} else {
				list.transition(.move(edge: .leading).combined(with: .opacity))
			}
		}
		.frame(maxWidth: .infinity, alignment: .top)
		.clipped()
		.confirmationDialog(
			signingOut.map { L("Sign out of \($0.email)?", "Wylogować z \($0.email)?") } ?? L("Sign out?", "Wylogować?"),
			isPresented: Binding(get: { signingOut != nil }, set: { if !$0 { signingOut = nil } }),
			titleVisibility: .visible,
			presenting: signingOut
		) { account in
			Button(L("Sign Out", "Wyloguj"), role: .destructive) { store.signOut(account) }
		} message: { _ in
			Text(L("Its saved mail and any unsent changes are removed from this Mac. Mail on the server is not affected.", "Zapisana poczta i niewysłane zmiany zostaną usunięte z tego Maca. Poczta na serwerze pozostanie bez zmian."))
		}
	}

	private var list: some View {
		VStack(alignment: .leading, spacing: 22) {
			SettingsGroup(title: L("Accounts", "Konta")) {
				ForEach(Array(store.accountList.enumerated()), id: \.element.id) { index, account in
					if index > 0 { SettingsDivider() }
					SettingsRow {
						Button { withAnimation(.snappy(duration: 0.25)) { openID = account.id } } label: {
							HStack(spacing: 10) {
								ProfileAvatar(key: AvatarCache.key(account: account.id), name: store.accountName(account), size: 32)
								VStack(alignment: .leading, spacing: 1) {
									Text(store.accountName(account)).font(Typography.bodySemibold).lineLimit(1)
									Text(account.email).font(Typography.meta).foregroundStyle(.secondary).lineLimit(1)
								}
								Spacer(minLength: 8)
							}
							.contentShape(Rectangle())
						}
						.buttonStyle(.plain)
						Button(L("Sign Out", "Wyloguj")) { signingOut = account }
							.buttonStyle(.pill).foregroundStyle(.red)
						Button { withAnimation(.snappy(duration: 0.25)) { openID = account.id } } label: {
							HIcon(.chevronRight, size: 12).foregroundStyle(.secondary).contentShape(Rectangle())
						}
						.buttonStyle(.plain)
					}
				}
			}
			WideButton(title: L("Add Account", "Dodaj konto"), icon: .add) { store.showAddAccount = true }
		}
	}
}

/// One account: its picture, name and signature.
private struct AccountDetail: View {
	@Environment(MailStore.self) private var store
	var account: Account
	var back: () -> Void

	@State private var name = ""
	@State private var signature = ""
	@State private var htmlSignature = AccountProfiles.HTMLSignature()
	@State private var loaded = false
	@State private var saving = false
	@State private var note: String?

	private var profiles: AccountProfiles { store.profiles }
	private var key: String { AvatarCache.key(account: account.id) }
	private var remote: AccountProfiles.Remote? { profiles.remote[account.id] }
	private var savedName: String { store.accountName(account) }
	private var savedSignature: String { profiles.signature(account.id) }

	private var isDirty: Bool {
		name.trimmingCharacters(in: .whitespacesAndNewlines) != savedName
			|| signature.trimmingCharacters(in: .whitespacesAndNewlines) != savedSignature
			|| htmlSignature.enabled != profiles.htmlSignature(account.id).enabled
			|| htmlSignature.code.trimmingCharacters(in: .whitespacesAndNewlines) != profiles.htmlSignature(account.id).code
	}

	var body: some View {
		VStack(alignment: .leading, spacing: 22) {
			Button(action: back) {
				HStack(spacing: 6) {
					HIcon(.arrowLeft, size: 13)
					Text(L("Accounts", "Konta")).font(Typography.body)
				}
				.foregroundStyle(.secondary)
				.contentShape(Rectangle())
			}
			.buttonStyle(.plain)

			HStack(spacing: 16) {
				ProfileAvatar(key: key, name: name.isEmpty ? savedName : name, size: 72)
				VStack(alignment: .leading, spacing: 8) {
					Text(account.email).font(Typography.meta).foregroundStyle(.secondary).lineLimit(1)
					HStack(spacing: 8) {
						Button(L("Choose Picture…", "Wybierz zdjęcie…"), action: choosePicture).buttonStyle(.pill)
						if store.avatars.hasLocal(key) {
							Button(L("Delete", "Usuń")) { store.avatars.removeLocal(key: key); store.loadAvatars(for: account) }.buttonStyle(.pill)
						}
					}
				}
				Spacer(minLength: 0)
			}

			SettingsGroup(title: L("Profile", "Profil")) {
				SettingsRow {
					Text(L("Name", "Nazwa")).font(Typography.body)
					Spacer(minLength: 12)
					TextField(L("Your name", "Twoje imię i nazwisko"), text: $name)
						.textFieldStyle(.plain).multilineTextAlignment(.trailing).font(Typography.body)
				}
				SettingsDivider()
				SettingsRow {
					Text(L("Email", "E-mail")).font(Typography.body)
					Spacer(minLength: 12)
					Text(account.email).font(Typography.body).foregroundStyle(.secondary).lineLimit(1).textSelection(.enabled)
				}
			}

			SettingsGroup(title: L("Notifications", "Powiadomienia"), footer: L("Off: no system notification for new mail in this account. Its mail still arrives and counts toward the Dock badge.", "Wyłączone: brak powiadomień systemowych o nowej poczcie na tym koncie. Poczta nadal przychodzi i jest liczona na ikonie w Docku.")) {
				SettingsToggle(title: L("Notify about new mail", "Powiadamiaj o nowej poczcie"), isOn: Binding(
					get: { store.notifier.notifies(account.id) },
					set: { store.notifier.setNotifies($0, accountID: account.id) }))
			}

			SettingsGroup(title: L("New Mail", "Nowa poczta"), footer: store.isPushed(account.id) ? L("This account's new mail arrives as soon as the server has it, so there is no interval to choose.", "Nowa poczta tego konta przychodzi, gdy tylko serwer ją otrzyma, więc nie trzeba wybierać częstotliwości.") : L("How often this account is checked while Mailflare is open.", "Jak często to konto jest sprawdzane, gdy Mailflare jest otwarty.")) {
				if store.isPushed(account.id) {
					SettingsRow { Text(L("Delivered instantly", "Dostarczana natychmiast")).font(Typography.body) }
				} else {
					SettingsPicker(
						title: L("Check for new mail", "Sprawdzaj nową pocztę"),
						options: [(appDefaultLabel, 0)] + ReadingSettings.pollIntervalOptions,
						selection: Binding(
							get: { store.accountPollIntervals[account.id] ?? 0 },
							set: { store.setPollInterval($0 == 0 ? nil : $0, accountID: account.id) }))
				}
			}

			SettingsGroup(title: L("Signature", "Podpis"), footer: signatureFooter) {
				SettingsPicker(
					title: L("Format", "Format"),
					options: [(L("Plain text", "Zwykły tekst"), false), ("HTML", true)],
					selection: $htmlSignature.enabled)
				SettingsDivider()
				if htmlSignature.enabled {
					CodeEditor(text: $htmlSignature.code)
						.frame(height: 220)
						.padding(.vertical, 8)
				} else {
					TextEditor(text: $signature)
						.font(Typography.body)
						.scrollContentBackground(.hidden)
						.frame(minHeight: 96)
						.padding(.vertical, 8)
				}
			}

			if htmlSignature.enabled {
				SettingsGroup(title: L("Preview", "Podgląd")) {
					SignaturePreview(html: htmlSignature.code)
						.frame(height: 160)
						.padding(.vertical, 8)
				}
			}

			HStack(spacing: 8) {
				if saving { ProgressView().controlSize(.small) }
				Spacer()
				Button(L("Revert", "Przywróć")) { fill() }.buttonStyle(.pill).disabled(!isDirty || saving)
				Button(L("Save", "Zapisz"), action: save).buttonStyle(.pillProminent).disabled(!isDirty || saving)
			}
			if let note {
				Text(note).font(Typography.meta).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
			}

			WideButton(title: L("Sign Out", "Wyloguj")) { store.signOut(account) }
		}
		.task {
			fill()
			await profiles.refresh(account)
			// Take the server's values unless the user has started typing.
			if !isDirty { fill() }
			loaded = true
		}
	}

	/// The choice that follows the app's setting, naming what that currently is.
	private var appDefaultLabel: String {
		let current = ReadingSettings.pollIntervalOptions.first { $0.value == ReadingSettings.pollInterval }
		return current.map { L("Default (\($0.label.lowercased()))", "Domyślnie (\($0.label.lowercased()))") } ?? L("Default", "Domyślnie")
	}

	private var signatureFooter: String {
		if htmlSignature.enabled {
			return L("Paste the HTML code of your signature, for example one made in a signature generator. Images must use full web addresses (https://…). The HTML signature is kept on this Mac.",
					 "Wklej kod HTML podpisu, np. przygotowany w generatorze podpisów. Obrazki muszą mieć pełne adresy internetowe (https://…). Podpis HTML jest przechowywany na tym Macu.")
		}
		var text = profiles.hasSignature(account.id)
			? L("Added to new messages, replies and forwards from this account.", "Dodawany do nowych wiadomości, odpowiedzi i przekazań z tego konta.")
			: L("No signature is set, so “\(AccountProfiles.defaultSignature)” is added to new messages. Write your own to replace it.", "Nie ustawiono podpisu, więc do nowych wiadomości dodawany jest „\(AccountProfiles.defaultSignature)”. Napisz własny, aby go zastąpić.")
		if remote?.editable == false { text += L(" Your server doesn't allow edits, so changes stay on this Mac.", " Twój serwer nie pozwala na zmiany, więc pozostają one na tym Macu.") }
		return text
	}

	private func fill() {
		name = savedName
		signature = savedSignature
		htmlSignature = profiles.htmlSignature(account.id)
		note = nil
	}

	private func save() {
		saving = true; note = nil
		let name = name, signature = signature
		profiles.saveHTML(account.id, htmlSignature)
		Task {
			note = await profiles.save(account, name: name, signature: signature)
			saving = false
			fill()
			if let kept = note { note = kept }
		}
	}

	private func choosePicture() {
		let panel = NSOpenPanel()
		panel.allowedContentTypes = [.image]
		panel.allowsMultipleSelection = false
		panel.message = L("Choose a picture for \(savedName)", "Wybierz zdjęcie dla: \(savedName)")
		guard panel.runModal() == .OK, let url = panel.url else { return }
		if !store.avatars.setLocal(key: key, from: url) { note = L("That file couldn't be read as a picture.", "Nie udało się odczytać pliku jako zdjęcia.") }
	}
}

/// A plain code field of fixed height: long code scrolls inside it instead of growing the page.
private struct CodeEditor: NSViewRepresentable {
	@Binding var text: String

	func makeNSView(context: Context) -> NSScrollView {
		let scroll = NSTextView.scrollableTextView()
		scroll.hasVerticalScroller = true
		scroll.hasHorizontalScroller = false
		scroll.autohidesScrollers = false
		scroll.drawsBackground = false
		scroll.borderType = .noBorder
		let view = scroll.documentView as! NSTextView
		view.delegate = context.coordinator
		view.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
		view.drawsBackground = false
		view.isRichText = false
		view.allowsUndo = true
		view.isAutomaticQuoteSubstitutionEnabled = false
		view.isAutomaticDashSubstitutionEnabled = false
		view.isAutomaticTextReplacementEnabled = false
		view.isAutomaticSpellingCorrectionEnabled = false
		view.isContinuousSpellCheckingEnabled = false
		view.textContainerInset = NSSize(width: 0, height: 2)
		view.string = text
		return scroll
	}

	func updateNSView(_ scroll: NSScrollView, context: Context) {
		guard let view = scroll.documentView as? NSTextView, view.string != text else { return }
		view.string = text
	}

	func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

	final class Coordinator: NSObject, NSTextViewDelegate {
		var text: Binding<String>
		init(text: Binding<String>) { self.text = text }

		func textDidChange(_ note: Notification) {
			if let view = note.object as? NSTextView { text.wrappedValue = view.string }
		}
	}
}

/// The HTML signature drawn as it will look in a message. Links do not open here.
private struct SignaturePreview: NSViewRepresentable {
	var html: String

	func makeNSView(context: Context) -> WKWebView {
		let config = WKWebViewConfiguration()
		config.websiteDataStore = .nonPersistent()
		let view = WKWebView(frame: .zero, configuration: config)
		view.setValue(false, forKey: "drawsBackground")
		view.navigationDelegate = context.coordinator
		return view
	}

	func updateNSView(_ view: WKWebView, context: Context) {
		guard context.coordinator.shown != html else { return }
		context.coordinator.shown = html
		let page = """
		<!doctype html><html><head><meta charset="utf-8"><style>
		html, body { margin: 0; padding: 4px; background: transparent; color: #1d1d1f;
			font: 14px -apple-system, system-ui, sans-serif; }
		@media (prefers-color-scheme: dark) { body { color: #f5f5f7; } }
		img { max-width: 100%; }
		</style></head><body>\(ComposerEditor.sanitize(html))</body></html>
		"""
		view.loadHTMLString(page, baseURL: nil)
	}

	func makeCoordinator() -> Coordinator { Coordinator() }

	final class Coordinator: NSObject, WKNavigationDelegate {
		var shown: String?

		func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
			decisionHandler(action.navigationType == .linkActivated ? .cancel : .allow)
		}
	}
}

private struct LicenseSettings: View {
	@Environment(MailStore.self) private var store
	@Environment(\.openURL) private var openURL
	@State private var keyText = ""

	private var license: LicenseManager { store.license }

	var body: some View {
		SettingsGroup(title: "Mailflare Pro", footer: footer) {
			SettingsRow {
				Text("Plan").font(Typography.body)
				Spacer()
				Text(license.isPro ? "Pro" : "Free").font(Typography.body).foregroundStyle(.secondary)
			}
			if license.serverLicensed {
				SettingsDivider()
				SettingsRow {
					Text("Activated by").font(Typography.body)
					Spacer(minLength: 16)
					Text(store.account.map { "\($0.serverUrl)" } ?? "Your server")
						.font(Typography.meta).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
				}
			}
			if let masked = license.maskedKey {
				SettingsDivider()
				SettingsRow {
					Text("License key").font(Typography.body)
					Spacer(minLength: 16)
					Text(masked).font(.system(.footnote, design: .monospaced)).foregroundStyle(.secondary)
				}
			}
		}
		if license.licenseKey != nil {
			if license.busy {
				ProgressView().controlSize(.small).frame(maxWidth: .infinity)
			} else {
				WideButton(title: "Deactivate This Mac") { Task { await license.deactivate() } }
			}
		} else {
			SettingsGroup(title: "Activate a license key") {
				SettingsRow {
					TextField("License key", text: $keyText)
						.textFieldStyle(.plain)
						.font(Typography.body)
						.onSubmit(activate)
					Button("Activate", action: activate)
						.buttonStyle(.pillProminent)
						.disabled(keyText.trimmingCharacters(in: .whitespaces).isEmpty || license.busy)
				}
			}
			if license.busy { ProgressView().controlSize(.small).frame(maxWidth: .infinity) }
			if !license.isPro {
				WideButton(title: "Buy Mailflare Pro", prominent: true) { openURL(LicenseManager.buyURL) }
			}
		}
		if let message = license.message {
			Text(message).font(Typography.meta).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
		}
	}

	private var footer: String {
		license.serverLicensed
			? "Your Mailflare server has an active license, so this app is activated while you are signed in to it."
			: "Signing in to a Mailflare account whose server has a Pro license activates the app automatically. Otherwise enter the key from your purchase email."
	}

	private func activate() {
		let key = keyText
		Task { await license.activate(key: key); if license.keyActive { keyText = "" } }
	}
}

private struct SupportSettings: View {
	private static let issuesURL = URL(string: "https://github.com/hieunc229/mailflare-macos/issues")!

	var body: some View {
		SettingsGroup(title: L("Need help?", "Potrzebujesz pomocy?"), footer: L("Include your macOS version, the Mailflare version (see Version) and, for a bug, the steps that cause it. Please leave out passwords, API keys and private mail.", "Podaj wersję macOS, wersję Mailflare (zobacz Wersja) oraz, w przypadku błędu, kroki, które go wywołują. Nie podawaj haseł, kluczy API ani prywatnej poczty.")) {
			VStack(alignment: .leading, spacing: 6) {
				Text(L("Found a bug, or want a feature?", "Znalazłeś błąd albo chcesz nowej funkcji?")).font(Typography.bodySemibold)
				Text(L("Create an issue on GitHub and describe what happened or what you would like. Every report is read there.", "Utwórz zgłoszenie na GitHubie i opisz, co się stało lub czego potrzebujesz. Każde zgłoszenie jest czytane."))
					.font(Typography.body).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
			}
			.padding(.vertical, 12)
			SettingsDivider()
			SettingsRow {
				Text(L("Issues", "Zgłoszenia")).font(Typography.body)
				Spacer(minLength: 16)
				Text("github.com/hieunc229/mailflare-macos/issues").font(Typography.meta).foregroundStyle(.secondary)
					.lineLimit(1).truncationMode(.middle).textSelection(.enabled)
			}
		}
		WideButton(title: L("Create a GitHub Issue", "Utwórz zgłoszenie na GitHubie"), icon: .support, prominent: true) { NSWorkspace.shared.open(Self.issuesURL) }
	}
}

private struct AboutSettings: View {
	private static var version: String {
		let info = Bundle.main.infoDictionary
		return info?["CFBundleShortVersionString"] as? String ?? "?"
	}

	var body: some View {
		SettingsGroup(title: "Mailflare") {
			SettingsRow {
				Text(L("Version", "Wersja")).font(Typography.body)
				Spacer()
				Text(Self.version).font(Typography.body).foregroundStyle(.secondary)
			}
			SettingsDivider()
			SettingsRow {
				Text(L("Mail data", "Dane poczty")).font(Typography.body)
				Spacer(minLength: 16)
				Text(MailStore.dataDirectoryDescription).font(Typography.meta).foregroundStyle(.secondary)
					.lineLimit(1).truncationMode(.middle).textSelection(.enabled)
			}
		}
	}
}
