import AppKit
import SwiftUI

/// The colors an account can be given to tell it apart: the dot in the sidebar and the message list,
/// and its folders. Saved by name, so their order here can change.
enum AccountColor: String, CaseIterable, Identifiable {
	case gmail, nayma, red, orange, amber, olive, green, teal, sky, blue, navy, indigo, purple, pink, brown, graphite

	/// What accounts get until one is chosen, in the order they are added.
	static let automatic: [AccountColor] = [.orange, .blue, .green, .purple, .pink, .teal, .amber, .navy, .red, .olive, .indigo, .brown, .sky, .graphite]

	var id: String { rawValue }

	private var rgb: UInt32 {
		switch self {
		case .gmail: 0xEA4335
		case .nayma: 0x0077D6
		case .red: 0xB8263A
		case .orange: 0xE0642B
		case .amber: 0xC08400
		case .olive: 0x6B8E1F
		case .green: 0x2B9A58
		case .teal: 0x168E9B
		case .sky: 0x1AA3DC
		case .blue: 0x3F7DF5
		case .navy: 0x243A7A
		case .indigo: 0x5B5BD6
		case .purple: 0x8A5BE0
		case .pink: 0xD9488B
		case .brown: 0x8B5E3C
		case .graphite: 0x5F6672
		}
	}

	/// The dot beside the account and its messages.
	var fill: Color { Color(nsColor: NSColor(rgb: rgb)) }

	/// For a thin icon on the window's own grey: lighter in the dark appearance, where the deep ones would vanish.
	var tint: Color {
		let base = NSColor(rgb: rgb)
		return Color(nsColor: NSColor(name: nil) { appearance in
			appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? base.blended(withFraction: 0.42, of: .white) ?? base : base
		})
	}

	/// The dot for menus, which draw only images.
	var image: NSImage {
		let color = NSColor(rgb: rgb)
		let image = NSImage(size: NSSize(width: 12, height: 12), flipped: false) { rect in
			color.setFill()
			NSBezierPath(ovalIn: rect).fill()
			return true
		}
		image.isTemplate = false
		return image
	}

	var title: String {
		switch self {
		case .red: L("Red", "Czerwony")
		case .orange: L("Orange", "Pomarańczowy")
		case .amber: L("Amber", "Bursztynowy")
		case .olive: L("Olive", "Oliwkowy")
		case .green: L("Green", "Zielony")
		case .teal: L("Teal", "Morski")
		case .sky: L("Sky Blue", "Błękitny")
		case .blue: L("Blue", "Niebieski")
		case .nayma: "nayma.pl"
		case .gmail: "Gmail"
		case .navy: L("Navy", "Granatowy")
		case .indigo: L("Indigo", "Indygo")
		case .purple: L("Purple", "Fioletowy")
		case .pink: L("Pink", "Różowy")
		case .brown: L("Brown", "Brązowy")
		case .graphite: L("Graphite", "Grafitowy")
		}
	}
}
