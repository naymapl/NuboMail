import SwiftUI
import MailflareCore

/// The "Oryginalna wiadomość" popup: the message's details, taken from its headers, and the full source.
struct OriginalMessageView: View {
	@Environment(MailStore.self) private var store
	@Environment(\.dismiss) private var dismiss
	let message: MessageSummary

	@State private var phase = Phase.loading
	@State private var copied = false
	@State private var height: CGFloat = OriginalMessageView.fittingHeight()

	private enum Phase {
		case loading
		case failed(String)
		case loaded(source: String, path: String, summary: MessageSourceSummary)
	}

	var body: some View {
		VStack(spacing: 0) {
			HStack(spacing: 2) {
				VStack(alignment: .leading, spacing: 2) {
					Text(L("Original Message", "Oryginalna wiadomość")).font(Typography.bodySemibold)
					Text(L("Message details and full source, including headers and MIME body.", "Szczegóły wiadomości i pełne źródło, w tym nagłówki i treść MIME."))
						.font(Typography.meta).foregroundStyle(.secondary)
				}
				Spacer()
				if case .loaded(let source, let path, _) = phase {
					TitlebarIconButton(icon: .download, help: L("Download Original", "Pobierz oryginał")) { download(path) }
					TitlebarIconButton(icon: copied ? .check : .copy, help: copied ? L("Copied", "Skopiowano") : L("Copy to Clipboard", "Kopiuj do schowka")) { copy(source) }
				}
				TitlebarIconButton(icon: .cancel, help: L("Close", "Zamknij")) { dismiss() }
			}
			.padding(.horizontal, 12).padding(.leading, 4).padding(.vertical, 10)
			Rectangle().fill(AppTheme.cardStroke).frame(height: 1).padding(.horizontal, 16)

			switch phase {
			case .loading:
				HStack(spacing: 8) {
					ProgressView().controlSize(.small)
					Text(L("Loading source…", "Wczytywanie źródła…")).font(Typography.body).foregroundStyle(.secondary)
				}
				.frame(maxWidth: .infinity, maxHeight: .infinity)
			case .failed(let reason):
				Text(reason).font(Typography.body).foregroundStyle(.secondary).multilineTextAlignment(.center)
					.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
			case .loaded(let source, _, let summary):
				// The details and the source are one table, scrolling together.
				ScrollView {
					details(summary, source: source)
						.padding(16)
				}
			}
		}
		.frame(width: 760, height: height)
		.background(AppTheme.background)
		.task(id: message.id) { await load() }
	}

	/// The headline rows, one bordered group with a rule between rows.
	private func details(_ s: MessageSourceSummary, source: String) -> some View {
		VStack(spacing: 0) {
			row(L("Message ID", "ID wiadomości"), s.messageID, tint: s.messageID != nil ? .green : nil)
			rule
			row(L("Created at", "Utworzono"), s.createdAt)
			rule
			row(L("From", "Od"), s.from)
			rule
			row(L("To", "Do"), s.to)
			rule
			row(L("Subject", "Temat"), s.subject)
			rule
			authRow("SPF", s.spf)
			rule
			authRow("DKIM", s.dkim)
			rule
			authRow("DMARC", s.dmarc)
			rule
			VStack(alignment: .leading, spacing: 6) {
				Text(L("Content", "Treść")).font(Typography.notice.weight(.medium))
				SourceTextView(text: source)
			}
			.padding(.vertical, 8)
		}
		.padding(.horizontal, 14)
		.background(AppTheme.composerContextFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
	}

	private var rule: some View { Rectangle().fill(AppTheme.cardStroke).frame(height: 1) }

	private func row(_ title: String, _ value: String?, tint: Color? = nil) -> some View {
		HStack(alignment: .firstTextBaseline, spacing: 16) {
			Text(title).font(Typography.notice.weight(.medium)).frame(width: 100, alignment: .leading)
			Text(value?.isEmpty == false ? value! : L("Unavailable", "Niedostępne"))
				.font(Typography.notice)
				.foregroundStyle(value?.isEmpty == false ? (tint ?? Color.primary) : Color.secondary)
				.textSelection(.enabled)
				.frame(maxWidth: .infinity, alignment: .leading)
		}
		.padding(.vertical, 8)
	}

	private func authRow(_ title: String, _ result: MessageSourceSummary.Authentication?) -> some View {
		HStack(alignment: .firstTextBaseline, spacing: 16) {
			Text(title).font(Typography.notice.weight(.medium)).frame(width: 100, alignment: .leading)
			HStack(spacing: 6) {
				if result?.passed == true { HIcon(.check, size: 13).foregroundStyle(.green) }
				Text(result?.text ?? L("No result in message headers", "Brak wyniku w nagłówkach wiadomości")).font(Typography.notice)
					.foregroundStyle(result == nil ? Color.secondary : Color.primary)
					.textSelection(.enabled)
			}
			.frame(maxWidth: .infinity, alignment: .leading)
		}
		.padding(.vertical, 8)
	}

	private func load() async {
		phase = .loading
		copied = false
		do {
			let loaded = try await store.loadOriginal(message.id)
			phase = .loaded(source: loaded.source, path: loaded.path, summary: MessageSourceSummary(source: loaded.source))
		} catch {
			phase = .failed(L("Unable to load original message. \(describe(error))", "Nie można wczytać oryginalnej wiadomości. \(describe(error))"))
		}
	}

	private func copy(_ source: String) {
		NSPasteboard.general.clearContents()
		NSPasteboard.general.setString(source, forType: .string)
		copied = true
		Task {
			try? await Task.sleep(for: .seconds(2))
			copied = false
		}
	}

	private func download(_ path: String) {
		let panel = NSSavePanel()
		panel.nameFieldStringValue = "original-\(message.id).eml"
		guard panel.runModal() == .OK, let url = panel.url else { return }
		try? FileManager.default.removeItem(at: url)
		do { try FileManager.default.copyItem(at: URL(fileURLWithPath: path), to: url) } catch { store.banner = describe(error) }
	}

	private static func fittingHeight() -> CGFloat {
		let window = (NSApp.mainWindow ?? NSApp.keyWindow)?.frame.height ?? 740
		return min(720, max(460, window - 80))
	}
}

/// The raw source: monospaced, selectable and wrapped, sized to its full height so the page around
/// it does the scrolling. A text view rather than `Text`, which would struggle with a large message.
private struct SourceTextView: NSViewRepresentable {
	let text: String

	func makeNSView(context: Context) -> NSTextView {
		let view = NSTextView()
		view.isEditable = false
		view.isSelectable = true
		view.drawsBackground = false
		view.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
		view.textColor = .labelColor
		view.textContainerInset = .zero
		view.textContainer?.lineFragmentPadding = 0
		view.textContainer?.widthTracksTextView = true
		view.isVerticallyResizable = false
		view.isHorizontallyResizable = false
		view.string = text
		return view
	}

	func updateNSView(_ view: NSTextView, context: Context) {
		if view.string != text { view.string = text }
	}

	func sizeThatFits(_ proposal: ProposedViewSize, nsView view: NSTextView, context: Context) -> CGSize? {
		let width = proposal.width ?? 600
		guard let container = view.textContainer, let layout = view.layoutManager else { return nil }
		container.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
		layout.ensureLayout(for: container)
		return CGSize(width: width, height: ceil(layout.usedRect(for: container).height))
	}
}
