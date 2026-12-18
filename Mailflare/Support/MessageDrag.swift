import SwiftUI
import UniformTypeIdentifiers

extension UTType {
	/// Messages dragged from the list. Only NuboMail itself reads it (the sidebar's folders).
	static let nuboMessages = UTType(exportedAs: "pl.nayma.nubomail.messages")
}

enum MessageDrag {
	/// An item provider carrying the message ids, one per line.
	static func provider(for ids: [String]) -> NSItemProvider {
		let provider = NSItemProvider()
		let data = Data(ids.joined(separator: "\n").utf8)
		provider.registerDataRepresentation(forTypeIdentifier: UTType.nuboMessages.identifier, visibility: .all) { done in
			done(data, nil)
			return nil
		}
		return provider
	}
}

/// Lets a sidebar row take messages dropped on it. `accepts` decides from the ids being dragged
/// whether the row lights up; `perform` moves them.
struct MessageDropDelegate: DropDelegate {
	let dragging: () -> [String]
	let accepts: ([String]) -> Bool
	let perform: ([String]) -> Void
	@Binding var isTargeted: Bool

	func validateDrop(info: DropInfo) -> Bool {
		info.hasItemsConforming(to: [.nuboMessages]) && accepts(dragging())
	}

	func dropEntered(info: DropInfo) { isTargeted = validateDrop(info: info) }
	func dropExited(info: DropInfo) { isTargeted = false }
	func dropUpdated(info: DropInfo) -> DropProposal? {
		DropProposal(operation: validateDrop(info: info) ? .move : .forbidden)
	}

	func performDrop(info: DropInfo) -> Bool {
		isTargeted = false
		guard validateDrop(info: info), let provider = info.itemProviders(for: [.nuboMessages]).first else { return false }
		provider.loadDataRepresentation(forTypeIdentifier: UTType.nuboMessages.identifier) { data, _ in
			guard let data, let text = String(data: data, encoding: .utf8) else { return }
			let ids = text.split(separator: "\n").map(String.init)
			DispatchQueue.main.async {
				if accepts(ids) { perform(ids) }
				// Nothing is left behind for macOS to ask the app for later (see AppDelegate).
				NSPasteboard(name: .drag).clearContents()
			}
		}
		return true
	}
}

/// The small label that follows the pointer while messages are dragged.
struct MessageDragPreview: View {
	var title: String
	var count: Int

	var body: some View {
		HStack(spacing: 8) {
			HIcon(.inbox, size: 14)
			Text(count > 1 ? L("\(count) messages", plural(count, "\(count) wiadomość", "\(count) wiadomości", "\(count) wiadomości")) : title)
				.font(Typography.body).lineLimit(1)
		}
		.padding(.horizontal, 12).padding(.vertical, 7)
		.background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.accentColor.opacity(0.9)))
		.foregroundStyle(.white)
		.frame(maxWidth: 280)
	}
}
