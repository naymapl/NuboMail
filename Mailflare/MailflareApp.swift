import SwiftUI

@main
struct MailflareApp: App {
	@State private var store: MailStore
	@State private var updater = AppUpdater()

	init() {
		AppAppearance.applySaved()
		AppLanguage.applySaved()
		// Before the store opens the mail database, which may still be in the old sandbox container.
		ContainerMigration.run()
		_store = State(initialValue: MailStore())
	}

	var body: some Scene {
		// The mail window. It stays hidden until an account is signed in.
		WindowGroup(id: "main") {
			RootView()
				.environment(store)
				.environment(updater)
				.task { await store.restore() }
				.task { await store.license.revalidate() }
				.task { await updater.checkPeriodically() }
				.frame(minWidth: 540, minHeight: 560)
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
			CommandGroup(after: .appInfo) {
				Button(L("Check for Updates…", "Sprawdź uaktualnienia…")) { Task { await updater.check() } }
			}
		}
	}
}
