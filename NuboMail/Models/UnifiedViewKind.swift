import SwiftUI

/// A cross-account view the sidebar's Unified section can list.
enum UnifiedViewKind: String, CaseIterable, Identifiable {
	case inbox, drafts, sent, starred, archive, spam, trash

	var id: String { rawValue }
	var title: String {
		switch self {
		case .inbox: L("Inboxes", "Skrzynki odbiorcze")
		case .drafts: L("Drafts", "Wersje robocze")
		case .sent: L("Sent", "Wysłane")
		case .starred: L("Starred", "Oznaczone gwiazdką")
		case .archive: L("Archive", "Archiwum")
		case .spam: "Spam"
		case .trash: L("Trash", "Kosz")
		}
	}
	var icon: AppIcon {
		switch self {
		case .inbox: .allInboxes
		case .drafts: .drafts
		case .sent: .sent
		case .starred: .flag
		case .archive: .archive
		case .spam: .junk
		case .trash: .trash
		}
	}
	var item: SidebarItem {
		switch self {
		case .inbox: .allInboxes
		case .drafts: .allDrafts
		case .sent: .allSent
		case .starred: .flagged
		case .archive: .allArchive
		case .spam: .allJunk
		case .trash: .allTrash
		}
	}
	/// Folded under More unless the setting lists everything.
	var lessUsed: Bool { self == .archive || self == .spam || self == .trash }
}
