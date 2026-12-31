import SwiftUI

/// The release notes in the app's language: the Polish part before "What's new", the English after it.
/// Headings are dropped (the notice has its own title), so are pictures, and list markers become bullets.
func updateNotes(_ body: String) -> AttributedString {
	let parts = body.components(separatedBy: "## What's new")
	var text = AppLanguage.current == .en && parts.count > 1 ? parts[1] : parts[0]
	text = text.components(separatedBy: "\n")
		.filter { !$0.hasPrefix("#") && !$0.hasPrefix("![") }
		.map { $0.hasPrefix("- ") ? "• " + $0.dropFirst(2) : $0 }
		.joined(separator: "\n")
		.replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
		.trimmingCharacters(in: .whitespacesAndNewlines)
	return (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
}

/// A card above Settings in the sidebar when a newer NuboMail is out: what's new, Install, Later.
/// Installing asks once more, since NuboMail quits and starts again.
struct UpdateNotice: View {
	@State private var updater = Updater.shared
	@State private var showNotes = false
	@State private var confirming = false

	var body: some View {
		if let release = updater.available, !updater.snoozed || updater.state != .idle {
			VStack(alignment: .leading, spacing: 8) {
				HStack(spacing: 6) {
					Image(systemName: "arrow.down.circle.fill").foregroundStyle(Color.accentColor)
					Text(L("NuboMail \(release.version) is available", "Dostępna wersja \(release.version)"))
						.font(Typography.bodySemibold).lineLimit(1)
				}
				switch updater.state {
				case .downloading, .installing:
					HStack(spacing: 6) {
						ProgressView().controlSize(.small)
						Text(updater.state == .downloading ? L("Downloading…", "Pobieranie…") : L("Installing…", "Instalowanie…"))
							.font(Typography.meta).foregroundStyle(.secondary)
					}
				default:
					if case .failed(let message) = updater.state, !message.isEmpty {
						Text(message).font(Typography.meta).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
					}
					Button(L("What's new", "Co nowego")) { showNotes = true }
						.buttonStyle(.link).font(Typography.meta)
						.popover(isPresented: $showNotes, arrowEdge: .trailing) { notes(release) }
					HStack(spacing: 6) {
						Button { confirming = true } label: {
							Text(L("Install", "Zainstaluj")).font(.system(size: 12, weight: .medium))
								.frame(maxWidth: .infinity).padding(.vertical, 5)
						}
						.buttonStyle(ProminentButtonStyle(cornerRadius: 7))
						Button(L("Later", "Później")) { updater.later() }
							.buttonStyle(.plain).font(Typography.meta).foregroundStyle(.secondary)
							.padding(.horizontal, 6)
					}
				}
			}
			.padding(10)
			.background(AppTheme.background, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
			.overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(AppTheme.cardStroke, lineWidth: 1))
			.padding(.bottom, 6)
			.alert(L("Install NuboMail \(release.version)?", "Zainstalować NuboMail \(release.version)?"), isPresented: $confirming) {
				Button(L("Install and Restart", "Zainstaluj i uruchom ponownie")) { Task { await updater.install() } }
				Button(L("Cancel", "Anuluj"), role: .cancel) {}
			} message: {
				Text(L("NuboMail will quit, install the new version and open again. Your mail and settings stay as they are.",
					   "NuboMail zamknie się, zainstaluje nową wersję i uruchomi ponownie. Poczta i ustawienia pozostaną bez zmian."))
			}
			.transition(.opacity)
		}
	}

	private func notes(_ release: Updater.Release) -> some View {
		VStack(alignment: .leading, spacing: 10) {
			Text(release.title).font(Typography.bodySemibold)
			ScrollView {
				Text(updateNotes(release.notes)).font(Typography.notice)
					.frame(maxWidth: .infinity, alignment: .leading)
					.textSelection(.enabled)
			}
			.frame(maxHeight: 280)
		}
		.padding(16)
		.frame(width: 360)
	}
}

/// The Updates section of Settings: the daily check switch, Check Now, and what the last check found.
struct UpdateSettings: View {
	@State private var updater = Updater.shared
	@AppStorage(Updater.autoCheckKey) private var autoCheck = true

	var body: some View {
		SettingsGroup(title: L("Updates", "Aktualizacje"), footer: L("NuboMail asks GitHub once a day whether a new version is out and tells you in the sidebar. It installs only after you agree.",
																	 "NuboMail raz dziennie sprawdza na GitHubie, czy jest nowa wersja, i informuje o tym na pasku bocznym. Instaluje ją dopiero po Twojej zgodzie.")) {
			SettingsRow {
				Text(L("Check for updates daily", "Sprawdzaj aktualizacje codziennie")).font(Typography.body)
				Spacer()
				Toggle("", isOn: $autoCheck).labelsHidden().toggleStyle(.switch)
			}
			SettingsDivider()
			SettingsRow {
				VStack(alignment: .leading, spacing: 2) {
					Text(status).font(Typography.body)
					if let last = updater.lastCheck {
						Text(L("Last checked: \(last.formatted(date: .abbreviated, time: .shortened))",
							   "Ostatnio sprawdzono: \(last.formatted(date: .abbreviated, time: .shortened))"))
							.font(Typography.meta).foregroundStyle(.secondary)
					}
				}
				Spacer(minLength: 12)
				if updater.state == .checking {
					ProgressView().controlSize(.small)
				} else {
					Button(L("Check Now", "Sprawdź teraz")) { Task { await updater.check(manual: true) } }
						.buttonStyle(PillButtonStyle(prominent: false))
				}
			}
		}
		.onChange(of: autoCheck) { _, on in if on { updater.start() } }
	}

	private var status: String {
		switch updater.state {
		case .failed(let message) where !message.isEmpty: return message
		case .downloading: return L("Downloading…", "Pobieranie…")
		case .installing: return L("Installing…", "Instalowanie…")
		default:
			if let release = updater.available {
				return L("NuboMail \(release.version) is available", "Dostępna jest wersja \(release.version)")
			}
			return updater.lastCheck == nil ? L("Not checked yet", "Jeszcze nie sprawdzano")
				: L("NuboMail \(Updater.currentVersion) is up to date", "Masz najnowszą wersję (\(Updater.currentVersion))")
		}
	}
}
