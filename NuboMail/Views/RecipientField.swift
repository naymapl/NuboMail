import SwiftUI
import NuboCore

/// The composer's header fields, in the order Tab goes through them.
enum ComposeField { case to, cc, bcc, subject }

/// A request to put the caret in a field. The count makes asking for the same field twice a change.
struct ComposeFocus: Equatable {
	var field: ComposeField?
	var count = 0
	mutating func move(to field: ComposeField) { self.field = field; count += 1 }
	/// What the field watches: 0 while the caret is wanted elsewhere.
	func token(_ field: ComposeField) -> Int { self.field == field ? count : 0 }
}

/// A row of recipients: each finished address is a chip, followed by the one being typed. Contacts
/// that match are listed below it and can be chosen with the arrows and Return or Tab.
struct RecipientField<Trailing: View>: View {
	let title: String
	@Binding var text: String
	let focusToken: Int
	let suggest: (String) -> [EmailAddress]
	var onNext: () -> Void
	var onPrevious: (() -> Void)?
	@ViewBuilder var trailing: Trailing

	@State private var chips: [EmailAddress]
	@State private var typed: String
	@State private var suggestions: [EmailAddress] = []
	@State private var highlighted: Int?
	/// Backspace in an empty field marks the last chip first, and only then removes it.
	@State private var lastMarked = false
	@State private var ownFocus = 0
	@State private var contentHeight: CGFloat = 24

	private static var maxHeight: CGFloat { 92 }
	private var visibleHeight: CGFloat { min(max(contentHeight, 24), Self.maxHeight) }
	/// How much of a line the text being typed needs. An empty field only needs room for the caret, so
	/// it does not take a line of its own after the last chip.
	private var typingWidth: CGFloat {
		typed.isEmpty ? 16 : max(110, (typed as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: Typography.baseSize)]).width + 12)
	}

	init(title: String, text: Binding<String>, focusToken: Int, suggest: @escaping (String) -> [EmailAddress],
		 onNext: @escaping () -> Void, onPrevious: (() -> Void)? = nil, @ViewBuilder trailing: () -> Trailing) {
		self.title = title
		_text = text
		self.focusToken = focusToken
		self.suggest = suggest
		self.onNext = onNext
		self.onPrevious = onPrevious
		self.trailing = trailing()
		_chips = State(initialValue: Addresses.parse(text.wrappedValue))
		_typed = State(initialValue: Addresses.invalid(text.wrappedValue).joined(separator: ", "))
	}

	var body: some View {
		HStack(alignment: .top) {
			Text(title).font(Typography.notice).foregroundStyle(.secondary).frame(width: 56, height: 24, alignment: .leading)
			ScrollViewReader { proxy in
				ScrollView {
					ChipFlow(spacing: 4, typingWidth: typingWidth) {
						ForEach(Array(chips.enumerated()), id: \.offset) { index, address in
							RecipientChip(address: address, isMarked: lastMarked && index == chips.count - 1) { remove(at: index) }
						}
						typingField.id("typing")
					}
					.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
				}
				.scrollDisabled(contentHeight <= Self.maxHeight)
				.scrollIndicators(contentHeight <= Self.maxHeight ? .never : .automatic)
				.frame(height: visibleHeight)
				.onChange(of: contentHeight) { proxy.scrollTo("typing", anchor: .bottom) }
			}
			trailing.frame(height: 24)
		}
		.padding(.horizontal, 16).padding(.vertical, 6)
		// The whole row takes the caret, not just the line of text in it.
		.contentShape(Rectangle())
		.onTapGesture { ownFocus += 1 }
		.textPointer(true)
		.overlay(alignment: .topLeading) {
			// Right below the row, so it never covers what is being typed.
			if !suggestions.isEmpty { suggestionList.offset(x: 72, y: visibleHeight + 10) }
		}
		.zIndex(suggestions.isEmpty ? 0 : 10)
	}

	private var typingField: some View {
		ComposerTextField(text: $typed, focusToken: ownFocus, label: title, onCommand: handle, onEnd: finish)
			.frame(height: 24)
			.onChange(of: typed) { typedChanged() }
			.onChange(of: focusToken, initial: true) { if focusToken != 0 { ownFocus += 1 } }
	}

	private var suggestionList: some View {
		DropdownCard(width: 420, anchor: .topLeading) {
			ForEach(Array(suggestions.enumerated()), id: \.element.email) { index, address in
				SuggestionRow(address: address, isHighlighted: index == highlighted) { choose(address) }
			}
		}
		.fixedSize()
		.textPointer(false)
	}

	// MARK: Editing

	private func typedChanged() {
		lastMarked = false
		// A separator after a whole address finishes it, also for a pasted list.
		let parts = Addresses.split(typed)
		if parts.count > 1, parts.dropLast().allSatisfy({ $0.isEmpty || Addresses.one($0) != nil }) {
			add(parts.dropLast().compactMap(Addresses.one))
			typed = parts.last ?? ""
			return
		}
		publish()
		let query = typed.trimmingCharacters(in: .whitespaces)
		let taken = Set(chips.map { $0.email.lowercased() })
		suggestions = suggest(query).filter { !taken.contains($0.email.lowercased()) }
		// Return takes the first match, unless what is typed is already a whole address.
		highlighted = suggestions.isEmpty ? nil : 0
		if Addresses.isComplete(query) { highlighted = suggestions.firstIndex { $0.email.lowercased() == query.lowercased() } }
	}

	private func handle(_ command: ComposerTextField.Command) -> Bool {
		switch command {
		case .down, .up:
			guard !suggestions.isEmpty else { return false }
			let step = command == .down ? 1 : -1
			highlighted = highlighted.map { ($0 + step + suggestions.count) % suggestions.count } ?? (step > 0 ? 0 : suggestions.count - 1)
		case .enter:
			if chooseHighlighted() || commitTyped() { return true }
			if typed.trimmingCharacters(in: .whitespaces).isEmpty { onNext() } else { NSSound.beep() }
		case .tab:
			if chooseHighlighted() { return true }
			_ = commitTyped()
			closeList()
			onNext()
		case .backtab:
			guard let onPrevious else { return true }
			_ = commitTyped()
			closeList()
			onPrevious()
		case .escape:
			guard !suggestions.isEmpty else { return false }
			closeList()
		case .backspace:
			guard typed.isEmpty, !chips.isEmpty else { return false }
			if lastMarked { remove(at: chips.count - 1) } else { lastMarked = true }
		}
		return true
	}

	private func finish() {
		_ = commitTyped()
		closeList()
		lastMarked = false
	}

	private func chooseHighlighted() -> Bool {
		guard let highlighted, suggestions.indices.contains(highlighted) else { return false }
		choose(suggestions[highlighted])
		return true
	}

	private func choose(_ address: EmailAddress) {
		add([address])
		typed = ""
		closeList()
		ownFocus += 1
	}

	/// Turns what is typed into a chip when it is an address.
	private func commitTyped() -> Bool {
		guard let address = Addresses.one(typed) else { return false }
		add([address])
		typed = ""
		closeList()
		return true
	}

	private func add(_ new: [EmailAddress]) {
		for address in new where !chips.contains(where: { $0.email.lowercased() == address.email.lowercased() }) { chips.append(address) }
		publish()
	}

	private func remove(at index: Int) {
		guard chips.indices.contains(index) else { return }
		chips.remove(at: index)
		lastMarked = false
		publish()
		ownFocus += 1
	}

	private func closeList() { suggestions = []; highlighted = nil }

	private func publish() {
		let rest = typed.trimmingCharacters(in: .whitespaces)
		text = ([Addresses.format(chips), rest].filter { !$0.isEmpty }).joined(separator: ", ")
	}
}

extension RecipientField where Trailing == EmptyView {
	init(title: String, text: Binding<String>, focusToken: Int, suggest: @escaping (String) -> [EmailAddress],
		 onNext: @escaping () -> Void, onPrevious: (() -> Void)? = nil) {
		self.init(title: title, text: text, focusToken: focusToken, suggest: suggest, onNext: onNext, onPrevious: onPrevious) { EmptyView() }
	}
}

extension View {
	/// The I-beam over a row that takes text, and the arrow again over the buttons in it.
	@ViewBuilder func textPointer(_ isText: Bool) -> some View {
		if #available(macOS 15, *) { pointerStyle(isText ? .horizontalText : .default) } else { self }
	}
}

private struct RecipientChip: View {
	let address: EmailAddress
	let isMarked: Bool
	let onRemove: () -> Void

	var body: some View {
		HStack(spacing: 5) {
			if let name = address.name, !name.isEmpty {
				Text(name).lineLimit(1).layoutPriority(1)
				Text(address.email).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
			} else {
				Text(address.email).lineLimit(1).truncationMode(.middle)
			}
			Button(action: onRemove) { HIcon(.close, size: 9).padding(4).contentShape(Rectangle()) }
				.buttonStyle(.light).foregroundStyle(.secondary)
				.accessibilityLabel(L("Remove \(address.email)", "Usuń \(address.email)"))
		}
		.font(Typography.notice)
		.padding(.leading, 9).padding(.trailing, 4)
		.frame(height: 24)
		.background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(isMarked ? Color.accentColor.opacity(0.28) : AppTheme.composerContextFill))
		.overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(isMarked ? Color.accentColor : AppTheme.cardStroke, lineWidth: 1))
		.textPointer(false)
	}
}

private struct SuggestionRow: View {
	let address: EmailAddress
	let isHighlighted: Bool
	let action: () -> Void
	@State private var isHovering = false

	var body: some View {
		Button(action: action) {
			HStack(spacing: 8) {
				if let name = address.name, !name.isEmpty {
					Text(name).font(Typography.body).lineLimit(1).layoutPriority(1)
					Text(address.email).font(Typography.notice).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
				} else {
					Text(address.email).font(Typography.body).lineLimit(1).truncationMode(.middle)
				}
				Spacer(minLength: 0)
			}
			.padding(.horizontal, 10).padding(.vertical, 7)
			.background(RoundedRectangle(cornerRadius: 9, style: .continuous)
				.fill(isHighlighted ? AppTheme.railSelection : (isHovering ? AppTheme.rowHighlight : .clear)))
			.contentShape(Rectangle())
		}
		.buttonStyle(.plain)
		.onHover { isHovering = $0 }
		.accessibilityAddTraits(isHighlighted ? .isSelected : [])
	}
}

/// Chips from left to right, wrapping; the last view (the text being typed) takes what is left of
/// its line, or a line of its own when little is left.
private struct ChipFlow: Layout {
	var spacing: CGFloat
	var typingWidth: CGFloat

	private func frames(_ width: CGFloat, _ subviews: Subviews) -> (frames: [CGRect], height: CGFloat) {
		var result: [CGRect] = [], x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0
		for (index, view) in subviews.enumerated() {
			let isLast = index == subviews.count - 1
			let ideal = isLast ? CGSize(width: min(typingWidth, width), height: 24) : view.sizeThatFits(.unspecified)
			if x > 0, x + ideal.width > width { x = 0; y += line + spacing; line = 0 }
			let w = isLast ? max(width - x, 0) : min(ideal.width, width)
			result.append(CGRect(x: x, y: y, width: w, height: ideal.height))
			x += w + spacing
			line = max(line, ideal.height)
		}
		return (result, y + line)
	}

	func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
		let width = proposal.width.map { $0.isFinite ? $0 : 480 } ?? 480
		return CGSize(width: width, height: frames(width, subviews).height)
	}

	func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
		for (view, frame) in zip(subviews, frames(bounds.width, subviews).frames) {
			view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
		}
	}
}

/// A single line of plain text that hands the keys a header field acts on to its owner, and takes the
/// caret when `focusToken` changes.
struct ComposerTextField: NSViewRepresentable {
	enum Command { case up, down, enter, tab, backtab, escape, backspace }

	@Binding var text: String
	var focusToken: Int
	var label: String
	/// Returns whether the key was used; otherwise it does what it normally does in a text field.
	var onCommand: (Command) -> Bool
	var onEnd: () -> Void = {}

	final class Field: NSTextField {
		/// Asked for before the view was in a window.
		var wantsCaret = false

		override func viewDidMoveToWindow() {
			super.viewDidMoveToWindow()
			if wantsCaret { takeCaret() }
		}

		func takeCaret() {
			wantsCaret = true
			// After SwiftUI is done updating, and after a new sheet has chosen its own first field.
			DispatchQueue.main.async { [weak self] in
				guard let self, let window, wantsCaret else { return }
				wantsCaret = false
				if currentEditor() == nil { window.makeFirstResponder(self) }
				currentEditor()?.selectedRange = NSRange(location: (stringValue as NSString).length, length: 0)
			}
		}
	}

	func makeNSView(context: Context) -> Field {
		let field = Field()
		field.isBordered = false
		field.drawsBackground = false
		field.focusRingType = .none
		field.font = .systemFont(ofSize: Typography.baseSize)
		field.usesSingleLineMode = true
		field.cell?.isScrollable = true
		field.cell?.wraps = false
		field.isAutomaticTextCompletionEnabled = false
		field.delegate = context.coordinator
		field.setAccessibilityLabel(label)
		field.setContentHuggingPriority(.defaultLow, for: .horizontal)
		field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
		return field
	}

	func updateNSView(_ field: Field, context: Context) {
		context.coordinator.parent = self
		if field.stringValue != text { field.stringValue = text }
		if context.coordinator.focusToken != focusToken {
			context.coordinator.focusToken = focusToken
			if focusToken != 0 { field.takeCaret() }
		}
	}

	func sizeThatFits(_ proposal: ProposedViewSize, nsView: Field, context: Context) -> CGSize? {
		CGSize(width: proposal.width ?? 110, height: nsView.intrinsicContentSize.height)
	}

	func makeCoordinator() -> Coordinator { Coordinator(self) }

	final class Coordinator: NSObject, NSTextFieldDelegate {
		var parent: ComposerTextField
		var focusToken = 0
		init(_ parent: ComposerTextField) { self.parent = parent }

		func controlTextDidChange(_ notification: Notification) {
			guard let field = notification.object as? NSTextField else { return }
			parent.text = field.stringValue
		}

		func controlTextDidEndEditing(_ notification: Notification) { parent.onEnd() }

		func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
			let command: Command
			switch selector {
			case #selector(NSResponder.moveUp(_:)): command = .up
			case #selector(NSResponder.moveDown(_:)): command = .down
			case #selector(NSResponder.insertNewline(_:)): command = .enter
			case #selector(NSResponder.insertTab(_:)): command = .tab
			case #selector(NSResponder.insertBacktab(_:)): command = .backtab
			case #selector(NSResponder.cancelOperation(_:)): command = .escape
			case #selector(NSResponder.deleteBackward(_:)): command = .backspace
			default: return false
			}
			return parent.onCommand(command)
		}
	}
}
