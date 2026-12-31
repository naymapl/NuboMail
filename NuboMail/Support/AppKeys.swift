import AppKit
import WebKit

/// ⌘A in the message list selects every message, like Mail. In a text field or in a message's
/// text it keeps its usual meaning.
enum SelectAllKey {
	private static var monitor: Any?

	@MainActor static func install(_ store: MailStore) {
		guard monitor == nil else { return }
		monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak store] event in
			guard let store,
				  event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
				  event.charactersIgnoringModifiers?.lowercased() == "a",
				  !isEditingText(event.window?.firstResponder),
				  store.selectAllMessages() else { return event }
			return nil
		}
	}

	private static func isEditingText(_ responder: NSResponder?) -> Bool {
		guard let responder else { return false }
		if responder is NSText { return true }
		var view = responder as? NSView
		while let current = view {
			if current is WKWebView || current is NSTextField { return true }
			view = current.superview
		}
		return false
	}
}

/// Before the app quits, the drag pasteboard is emptied: a drag of messages that was never dropped
/// otherwise leaves data macOS insists on fetching from the quitting app, and the app hangs.
final class AppDelegate: NSObject, NSApplicationDelegate {
	/// Mail keeps being checked and announced after the window is closed; the Dock icon brings it back.
	func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

	func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
		NSPasteboard(name: .drag).clearContents()
		return .terminateNow
	}
}
