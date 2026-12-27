import AppKit

/// The interface language, chosen in Settings › General. Read once at launch: the whole interface,
/// and the system's own menus and panels (through `AppleLanguages`), switch when the app restarts.
enum AppLanguage: String, CaseIterable, Sendable {
	case pl, en

	static let key = "MailflareLanguage"

	/// The language this run of the app shows.
	static let current: AppLanguage = {
		if let saved = UserDefaults.standard.string(forKey: key), let language = AppLanguage(rawValue: saved) { return language }
		return .pl
	}()

	var title: String {
		switch self {
		case .pl: "Polski"
		case .en: "English"
		}
	}

	/// Saves the choice for the next launch, for this app and for the menus macOS draws for it.
	static func choose(_ language: AppLanguage) {
		UserDefaults.standard.set(language.rawValue, forKey: key)
		UserDefaults.standard.set([language.rawValue], forKey: "AppleLanguages")
	}

	/// Keeps the system's menus in step with the saved choice (for a choice saved before this existed).
	static func applySaved() {
		UserDefaults.standard.set([current.rawValue], forKey: "AppleLanguages")
	}

	/// Quits and opens the app again once this copy has exited, so two copies never share the mail database.
	@MainActor static func relaunch() {
		let path = Bundle.main.bundlePath
		let pid = ProcessInfo.processInfo.processIdentifier
		let script = "while kill -0 \(pid) 2>/dev/null; do sleep 0.2; done; /usr/bin/open \"\(path)\""
		let task = Process()
		task.executableURL = URL(fileURLWithPath: "/bin/sh")
		task.arguments = ["-c", script]
		try? task.run()
		NSApp.terminate(nil)
	}
}

/// The interface text in the chosen language: `L("Inbox", "Skrzynka odbiorcza")`.
func L(_ english: String, _ polish: String) -> String {
	AppLanguage.current == .en ? english : polish
}
