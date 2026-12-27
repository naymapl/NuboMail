import SwiftUI
import NuboCore

struct SignInView: View {
	/// True when shown as a popup over the mail window (adding another account).
	var isPopup = false

	@Environment(MailStore.self) private var store
	@AppStorage("lastEmail") private var email = ""
	@State private var provider = MailProviders.common[0]
	@State private var providerPicked = false
	@State private var providerOpen = false
	@State private var password = ""
	@State private var incoming = ServerEndpoint(host: "", port: 993, security: .tls)
	@State private var outgoing = ServerEndpoint(host: "", port: 465, security: .tls)
	@State private var username = ""
	@State private var busy = false
	@State private var error: String?

	var body: some View {
		// The window fits the form: the plain layout when it fits, a scrolling one when it is taller
		// than the room (for example with the server cards open).
		ViewThatFits(in: .vertical) {
			VStack(spacing: 0) {
				form
				Spacer(minLength: 0)
				bottomBar
			}
			ScrollView { form }
				.safeAreaInset(edge: .bottom, spacing: 0) {
					bottomBar.background(alignment: .top) { ModalFade().frame(height: 24).offset(y: -24) }
				}
		}
		.frame(width: 420)
		// Tall enough that the provider dropdown opens in full.
		.frame(minHeight: min(500, maxHeight), maxHeight: maxHeight)
		.background(AppTheme.background)
		.overlay(alignment: .topTrailing) {
			if isPopup {
				TitlebarIconButton(icon: .close, help: L("Close", "Zamknij")) { store.showAddAccount = false }
					.keyboardShortcut(.cancelAction)
					.padding(14)
			}
		}
		.onAppear {
			select(MailProviders.match(email: email) ?? provider, picked: false)
		}
		.task(id: email) {
			guard !providerPicked, let domain = email.split(separator: "@", maxSplits: 1).dropFirst().first else { return }
			var match = MailProviders.match(email: email)
			if match == nil {
				// Half a known domain is not another server yet: wait until the typing pauses.
				try? await Task.sleep(for: .seconds(1))
				guard !Task.isCancelled, domain.contains("."), !domain.hasSuffix(".") else { return }
				match = MailProviders.custom
			}
			if let match, match != provider { select(match, picked: false) }
		}
	}

	private var form: some View {
		VStack(alignment: .leading, spacing: 16) {
			heading
			providerMenu
			accountFields
			hint
			if case .custom = provider.kind { customFields }
			if let message = error ?? store.banner {
				Text(message).font(Typography.notice).foregroundStyle(.red)
					.fixedSize(horizontal: false, vertical: true)
			}
		}
		.frame(maxWidth: .infinity, alignment: .leading)
		.padding(.horizontal, 28)
		.padding(.top, 28)
		.padding(.bottom, 16)
	}

	// MARK: Pieces

	private var heading: some View {
		Text(isPopup ? L("Add Account", "Dodaj konto") : L("Sign In", "Zaloguj się"))
			.font(.system(size: 21, weight: .medium))
			.padding(.top, isPopup ? 8 : 0)
	}

	private func labeled<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
		VStack(alignment: .leading, spacing: 6) {
			Text(title).font(Typography.meta.weight(.medium)).foregroundStyle(.secondary)
			content()
		}
	}

	/// The provider picker at the top: the common providers, or another server. A dropdown
	/// card like the ones in the toolbar, opening below the button.
	private var providerMenu: some View {
		Button {
			withAnimation(.snappy(duration: 0.2)) { providerOpen.toggle() }
		} label: {
			HStack(spacing: 10) {
				ProviderBadge(provider: provider, size: 26)
				Text(provider.name).font(Typography.body)
				Spacer(minLength: 0)
				HIcon(.chevronDown, size: 13).foregroundStyle(.secondary).rotationEffect(.degrees(providerOpen ? 180 : 0))
			}
			.padding(.horizontal, 12)
			.frame(height: 44)
			.frame(maxWidth: .infinity)
			.background(AppTheme.composerContextFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
			.overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(AppTheme.composerStroke, lineWidth: 1))
			.contentShape(Rectangle())
		}
		.buttonStyle(.plain)
		.overlay(alignment: .topLeading) {
			if providerOpen {
				DropdownCard(width: nil, anchor: .topLeading) {
					DropdownScroll(maxHeight: 290) {
						ForEach(MailProviders.common + [MailProviders.custom]) { item in
							DropdownRow(label: item.name, isSelected: item == provider) {
								select(item, picked: true)
								withAnimation(.snappy(duration: 0.2)) { providerOpen = false }
							}
						}
					}
				}
				.offset(y: 50)
			}
		}
		.clickAway(isActive: providerOpen) { withAnimation(.snappy(duration: 0.2)) { providerOpen = false } }
		.zIndex(providerOpen ? 10 : 0)
	}

	private var accountFields: some View {
		VStack(alignment: .leading, spacing: 14) {
			labeled(L("Email", "E-mail")) {
				TextField("you@example.com", text: $email).textFieldStyle(.card).textContentType(.username).autocorrectionDisabled()
			}
			if !usesOAuth {
				labeled(L("Password", "Hasło")) {
					CardSecureField(title: provider.kind == .custom ? L("Password", "Hasło") : L("App password", "Hasło aplikacji"), text: $password)
				}
			}
		}
		.onSubmit(submit)
	}

	@ViewBuilder
	private var hint: some View {
		if usesOAuth {
			Text(L("You'll sign in on \(provider.name)'s own page. NuboMail never sees your password.", "Zalogujesz się na stronie \(provider.name). NuboMail nigdy nie widzi Twojego hasła."))
				.font(Typography.meta).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
		} else if provider.kind != .custom {
			Text(L("\(provider.name) needs an app password here, not your account password.", "\(provider.name) wymaga tu hasła aplikacji, a nie hasła do konta."))
				.font(Typography.meta).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
		}
	}

	/// Another mail server: both of its addresses.
	private var customFields: some View {
		VStack(alignment: .leading, spacing: 14) {
			endpointCard(L("Incoming (IMAP)", "Przychodzące (IMAP)"), endpoint: $incoming, showsUsername: true)
			endpointCard(L("Outgoing (SMTP)", "Wychodzące (SMTP)"), endpoint: $outgoing, showsUsername: false)
		}
	}

	private func endpointCard(_ title: String, endpoint: Binding<ServerEndpoint>, showsUsername: Bool) -> some View {
		VStack(alignment: .leading, spacing: 6) {
			Text(title).font(Typography.meta.weight(.medium)).foregroundStyle(.secondary)
			VStack(spacing: 0) {
				settingRow(L("Server", "Serwer")) {
					TextField(showsUsername ? "imap.example.com" : "smtp.example.com", text: endpoint.host).textFieldStyle(.plain).multilineTextAlignment(.trailing).autocorrectionDisabled()
				}
				rowDivider
				settingRow("Port") {
					TextField(showsUsername ? "993" : "465", text: portText(endpoint.port)).textFieldStyle(.plain).multilineTextAlignment(.trailing)
				}
				rowDivider
				settingRow(L("Security", "Zabezpieczenia")) {
					Picker(L("Security", "Zabezpieczenia"), selection: endpoint.security) {
						ForEach(ConnectionSecurity.allCases) { Text($0 == .none ? L("None", "Brak") : $0.rawValue).tag($0) }
					}
					.labelsHidden().pickerStyle(.menu).fixedSize()
				}
				if showsUsername {
					rowDivider
					settingRow(L("Username", "Nazwa użytkownika")) {
						TextField(provider.username(for: email.isEmpty ? "you@example.com" : email), text: $username)
							.textFieldStyle(.plain).multilineTextAlignment(.trailing).autocorrectionDisabled()
					}
				}
			}
			.background(AppTheme.composerContextFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
			.overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(AppTheme.composerStroke, lineWidth: 1))
		}
	}

	private var rowDivider: some View {
		Rectangle().fill(AppTheme.composerStroke).frame(height: 1).padding(.leading, 12)
	}

	private func settingRow<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
		HStack(spacing: 12) {
			Text(label).font(Typography.body).foregroundStyle(.secondary)
			Spacer(minLength: 8)
			content().font(Typography.body)
		}
		.padding(.horizontal, 12)
		.frame(minHeight: 38)
	}

	private func portText(_ port: Binding<Int>) -> Binding<String> {
		Binding(
			get: { port.wrappedValue == 0 ? "" : String(port.wrappedValue) },
			set: { port.wrappedValue = Int($0.filter(\.isNumber).prefix(5)) ?? 0 })
	}

	private var bottomBar: some View {
		VStack(spacing: 10) {
			Button(action: submit) {
				Text(busy ? L("Signing in…", "Logowanie…") : usesOAuth ? L("Continue with \(provider.name)", "Kontynuuj z \(provider.name)") : L("Sign In", "Zaloguj się"))
					.font(.system(size: 14, weight: .semibold))
					.frame(maxWidth: .infinity)
					.padding(.vertical, 7)
			}
			.buttonStyle(.pillProminent)
			.keyboardShortcut(.defaultAction)
			.disabled(busy || !canSubmit)
		}
		.padding(.horizontal, 28)
		.padding(.top, 12)
		.padding(.bottom, 24)
		.background(AppTheme.background)
	}

	// MARK: State

	/// As a sheet the form stays inside the app window. The sign-in window has no app window behind it:
	/// ModalMetrics would measure the sign-in window itself and shrink it on every keystroke.
	private var maxHeight: CGFloat { isPopup ? min(680, ModalMetrics.maxHeight) : 680 }

	/// This build has a client id for the provider, so the browser sign-in replaces the password.
	private var usesOAuth: Bool {
		guard let oauth = provider.oauth else { return false }
		return OAuthConfig.isAvailable(oauth)
	}

	private var canSubmit: Bool {
		let blank = { (s: String) in s.trimmingCharacters(in: .whitespaces).isEmpty }
		let needsHosts = blank(incoming.host) || blank(outgoing.host)
		return !needsHosts && !blank(email) && (usesOAuth || !password.isEmpty)
	}

	private var mailServerConfig: MailServerConfig {
		let login = username.trimmingCharacters(in: .whitespaces)
		return MailServerConfig(
			incoming: incoming.core, outgoing: outgoing.core,
			username: login.isEmpty ? provider.username(for: email.trimmingCharacters(in: .whitespaces)) : login)
	}

	/// Google and most providers show an app password in groups ("abcd efgh ijkl mnop") but the server
	/// wants it without the spaces, so whitespace is dropped for the known providers.
	private var passwordToSend: String {
		if case .imap = provider.kind { return password.filter { !$0.isWhitespace } }
		return password
	}

	private func select(_ new: MailProvider, picked: Bool) {
		provider = new
		providerPicked = providerPicked || picked
		error = nil
		username = ""
		switch new.kind {
		case let .imap(defaultIncoming, defaultOutgoing):
			incoming = defaultIncoming
			outgoing = defaultOutgoing
		case .custom:
			incoming = ServerEndpoint(host: "", port: 993, security: .tls)
			outgoing = ServerEndpoint(host: "", port: 465, security: .tls)
		}
	}

	private func submit() {
		guard canSubmit, !busy else { return }
		busy = true; error = nil; store.banner = nil
		Task {
			defer { busy = false }
			do {
				if let oauth = provider.oauth, let client = OAuthConfig.client(for: oauth) {
					try await store.signInOAuth(email: email, client: client, config: mailServerConfig)
				} else {
					try await store.signInIMAP(email: email, password: passwordToSend, config: mailServerConfig)
					password = ""
				}
			} catch {
				self.error = describe(error)
			}
		}
	}
}
