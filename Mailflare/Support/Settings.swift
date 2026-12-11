import Foundation
import ServiceManagement

/// The pages of the Settings view, listed in the sidebar in this order.
enum SettingsPage: String, CaseIterable, Identifiable {
	case general, accounts, ai, mcp, notifications, license, support, about

	var id: String { rawValue }

	var title: String {
		switch self {
		case .general: L("Preferences", "Preferencje")
		case .notifications: L("Notifications", "Powiadomienia")
		case .accounts: L("Accounts", "Konta")
		case .ai: L("AI Providers", "Dostawcy AI")
		case .mcp: L("MCP Credentials", "Dane logowania MCP")
		case .license: L("License", "Licencja")
		case .support: L("Support", "Pomoc")
		case .about: L("Version", "Wersja")
		}
	}

	var icon: AppIcon {
		switch self {
		case .general: .settings
		case .notifications: .bell
		case .accounts: .allInboxes
		case .ai: .sparkles
		case .mcp: .link
		case .license: .vip
		case .support: .support
		case .about: .info
		}
	}
}

/// How the sidebar groups the pages while Settings is open.
enum SettingsSection: CaseIterable, Identifiable {
	case general, about

	var id: Self { self }

	var title: String {
		switch self {
		case .general: L("General", "Ogólne")
		case .about: L("About", "Informacje")
		}
	}

	var pages: [SettingsPage] {
		switch self {
		case .general: [.general, .accounts, .notifications, .ai, .mcp]
		case .about: [.support, .about]
		}
	}
}

/// Keys and defaults of the preferences that code outside the Settings view reads.
enum ReadingSettings {
	static let markReadDelayKey = "markReadDelay"
	static let loadRemoteContentKey = "loadRemoteContent"
	static let autoCheckUpdatesKey = "autoCheckUpdates"
	static let showAvatarsKey = "showListAvatars"
	static let offlineDepthKey = "offlineDepth"
	static let pollIntervalKey = "pollInterval"
	static let accountPollIntervalsKey = "accountPollIntervals"

	static let defaultPollInterval = 60
	/// The choices for how often new mail is checked, in seconds.
	static let pollIntervalOptions: [(label: String, value: Int)] = [
		(L("Every 20 seconds", "Co 20 sekund"), 20), (L("Every minute", "Co minutę"), 60), (L("Every 5 minutes", "Co 5 minut"), 300), (L("Every 15 minutes", "Co 15 minut"), 900),
	]

	/// Seconds between checks for new mail, for accounts without a setting of their own.
	static var pollInterval: Int { UserDefaults.standard.object(forKey: pollIntervalKey) as? Int ?? defaultPollInterval }

	/// How many messages of each folder are kept on this Mac for offline reading and search.
	static var offlineDepth: Int { UserDefaults.standard.object(forKey: offlineDepthKey) as? Int ?? 1000 }

	/// Whether the message list shows a sender avatar beside each row.
	static var showAvatars: Bool { UserDefaults.standard.object(forKey: showAvatarsKey) as? Bool ?? true }

	/// Seconds before an opened message is marked read: 0 at once, -1 never.
	static var markReadDelay: Int { UserDefaults.standard.object(forKey: markReadDelayKey) as? Int ?? 0 }
	static var autoCheckUpdates: Bool { UserDefaults.standard.object(forKey: autoCheckUpdatesKey) as? Bool ?? true }
}

enum LaunchAtLogin {
	static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }

	/// Registers or removes the login item; returns whether the system now agrees.
	@discardableResult
	static func set(_ enabled: Bool) -> Bool {
		do {
			if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
		} catch {}
		return isEnabled == enabled
	}
}
