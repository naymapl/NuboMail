import SwiftUI

@main
struct NuboMailApp: App {
	@NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
	@State private var store: MailStore

	init() {
		// First, so the settings below already read the values carried over from Mailflare PL.
		RenameMigration.run()
		AppAppearance.applySaved()
		AppLanguage.applySaved()
		// Before the store opens the mail database, which may still be in the old sandbox container.
		ContainerMigration.run()
		let store = MailStore()
		_store = State(initialValue: store)
		SelectAllKey.install(store)
		Updater.shared.start()
	}

	var body: some Scene {
		// The mail window. It stays hidden until an account is signed in.
		// One window only: with a `WindowGroup` a clicked mailto link could open a second one, as a tab.
		Window("NuboMail", id: "main") {
			RootView()
				.environment(store)
				.task { await store.restore() }
				.frame(minWidth: 540, minHeight: 560)
				.onOpenURL { store.openMailto($0) }
		}
		// The window draws its own titlebar band; the content runs to the top of the window.
		.windowStyle(.hiddenTitleBar)
		.windowToolbarStyle(.unifiedCompact)
		.defaultSize(width: 1180, height: 740)
		.commands {
			CommandGroup(replacing: .newItem) {
				Button(L("New Message", "Nowa wiadomość")) { store.newMessage() }
					.keyboardShortcut("n")
					.disabled(store.phase != .ready)
				Button(L("Add Account…", "Dodaj konto…")) { store.showAddAccount = true }
					.disabled(store.phase != .ready)
				Divider()
				Button(L("Check for New Mail", "Sprawdź pocztę")) { store.checkMailNow() }
					.keyboardShortcut("r")
					.disabled(store.phase != .ready)
			}
			CommandGroup(after: .pasteboard) {
				Divider()
				Button(L("Delete Message", "Usuń wiadomość")) {
					// In a text field ⌘⌫ keeps its usual meaning: delete to the start of the line.
					if NSApp.keyWindow?.firstResponder is NSText {
						NSApp.sendAction(#selector(NSResponder.deleteToBeginningOfLine(_:)), to: nil, from: nil)
					} else {
						store.trashSelection()
					}
				}
				.keyboardShortcut(.delete, modifiers: .command)
				.disabled(store.phase != .ready || (store.selectedID == nil && store.multiSelection.isEmpty))
			}
			CommandGroup(replacing: .appSettings) {
				Button(L("Settings…", "Ustawienia…")) { store.settingsPage = store.settingsPage ?? .general }
					.keyboardShortcut(",")
					.disabled(store.phase != .ready)
			}
		}
	}
}
