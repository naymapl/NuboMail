import CryptoKit
import Foundation

// OAuth2 (authorization code + PKCE) for Outlook / Microsoft 365 over IMAP and SMTP.
//
// The app opens the browser and hands the redirect address back; the rest happens here. The Keychain
// holds one secret per account, so an OAuth account's secret is the JSON of `OAuthSecret`. Client ids
// are public identifiers from the app's configuration; there is no client secret.

public enum OAuthProvider: String, Sendable, Codable {
	case microsoft = "Microsoft"

	fileprivate static let base = "https://login.microsoftonline.com/common/oauth2/v2.0/"
	fileprivate static let scope = "https://outlook.office.com/IMAP.AccessAsUser.All https://outlook.office.com/SMTP.Send offline_access"
}

/// The app's registration with a provider. Both values are public.
public struct OAuthClient: Equatable, Hashable, Sendable {
	public var provider: OAuthProvider
	public var clientId: String
	/// Must match the registration, e.g. `msauth.<bundle id>://auth`.
	public var redirectUri: String

	public init(provider: OAuthProvider, clientId: String, redirectUri: String) {
		self.provider = provider; self.clientId = clientId; self.redirectUri = redirectUri
	}
}

/// What to open in the browser, and what to keep until it comes back.
public struct OAuthAuthorization: Equatable, Hashable, Sendable {
	public var url: String
	public var state: String
	public var verifier: String
}

/// The browser address for an OAuth sign-in, with the values to pass back to `signInOauth`.
public func oauthAuthorization(client: OAuthClient, email: String) throws -> OAuthAuthorization {
	guard !client.clientId.trimmed.isEmpty, !client.redirectUri.trimmed.isEmpty else {
		throw CoreError.InvalidInput(message: t("Sign-in with Microsoft isn't set up in this build.", "Logowanie przez Microsoft nie jest skonfigurowane w tej wersji."))
	}
	let verifier = OAuth.randomToken(48), state = OAuth.randomToken(16)
	var query = [
		("client_id", client.clientId.trimmed), ("redirect_uri", client.redirectUri.trimmed), ("response_type", "code"),
		("scope", OAuthProvider.scope), ("state", state), ("code_challenge", OAuth.challenge(verifier)),
		("code_challenge_method", "S256"), ("prompt", "select_account"),
	]
	if !email.trimmed.isEmpty { query.append(("login_hint", email.trimmed)) }
	return OAuthAuthorization(url: OAuthProvider.base + "authorize?" + OAuth.form(query), state: state, verifier: verifier)
}

struct OAuthSecret: Codable {
	var provider: OAuthProvider
	var clientId: String
	var accessToken: String
	var refreshToken: String
	/// Unix seconds.
	var expiresAt: Int64
	/// Kept with the secret, so it is refreshed where it came from.
	var tokenUrl: String

	/// Still valid for a while (two minutes is enough to use it).
	func isFresh(at now: Int64 = unixNow()) -> Bool { expiresAt - 120 > now }
}

enum OAuth {
	private struct TokenResponse: Decodable {
		var accessToken: String
		var refreshToken: String?
		var expiresIn: Int64?
	}
	private struct TokenError: Decodable {
		var error: String?
		var errorDescription: String?
	}

	static func randomToken(_ count: Int) -> String {
		var generator = SystemRandomNumberGenerator()
		return urlSafe((0..<count).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
	}

	static func challenge(_ verifier: String) -> String { urlSafe(Array(SHA256.hash(data: Data(verifier.utf8)))) }

	private static func urlSafe(_ bytes: [UInt8]) -> String {
		Data(bytes).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
	}

	fileprivate static func form(_ pairs: [(String, String)]) -> String {
		var allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
		allowed.insert(charactersIn: "-._~")
		return pairs.map { "\($0)=\($1.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }.joined(separator: "&")
	}

	/// The authorization code in the redirect address, after checking `state` and for an error.
	static func code(from redirect: String, state: String) throws -> String {
		guard let items = URLComponents(string: redirect)?.queryItems else {
			throw CoreError.InvalidInput(message: t("The sign-in response wasn't understood.", "Nie udało się odczytać odpowiedzi logowania."))
		}
		func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
		if let error = value("error") {
			throw CoreError.Auth(message: t("Sign-in was refused: ", "Logowanie zostało odrzucone: ") + (value("error_description")?.replacingOccurrences(of: "+", with: " ") ?? error))
		}
		guard value("state") == state, let code = value("code"), !code.isEmpty else {
			throw CoreError.Auth(message: t("The sign-in response didn't match the request. Try again.", "Odpowiedź logowania nie pasuje do żądania. Spróbuj ponownie."))
		}
		return code
	}

	private static func request(_ url: String, _ pairs: [(String, String)]) async throws -> TokenResponse {
		guard let address = URL(string: url) else { throw CoreError.InvalidInput(message: url) }
		var request = URLRequest(url: address, timeoutInterval: 60)
		request.httpMethod = "POST"
		request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
		request.httpBody = Data(form(pairs).utf8)
		let data: Data, response: URLResponse
		do { (data, response) = try await URLSession.shared.data(for: request) } catch {
			throw CoreError.Network(message: t("Could not connect to the sign-in service.", "Nie można połączyć się z usługą logowania.") + " (\(error.localizedDescription))")
		}
		let status = (response as? HTTPURLResponse)?.statusCode ?? 0, body = String(utf8: data)
		if status / 100 == 2, let tokens = JSON.decode(TokenResponse.self, body) { return tokens }
		// Revoked, expired, or the password changed: only signing in again helps.
		if status / 100 == 4, status != 429 {
			let detail = JSON.decode(TokenError.self, body)
			let text = (detail?.errorDescription ?? detail?.error ?? "\(status)").split(whereSeparator: \.isNewline).first ?? ""
			throw CoreError.Auth(message: t("Sign in again to continue.", "Zaloguj się ponownie, aby kontynuować.") + " (\(text))")
		}
		throw CoreError.Server(message: t("The sign-in service failed (\(status)).", "Usługa logowania zwróciła błąd (\(status))."))
	}

	static func exchange(_ client: OAuthClient, code: String, verifier: String) async throws -> OAuthSecret {
		let url = OAuthProvider.base + "token"
		let tokens = try await request(url, [
			("grant_type", "authorization_code"), ("code", code), ("client_id", client.clientId.trimmed),
			("redirect_uri", client.redirectUri.trimmed), ("code_verifier", verifier),
		])
		guard let refresh = tokens.refreshToken, !refresh.isEmpty else {
			throw CoreError.Auth(message: t("The provider didn't allow ongoing access. Try signing in again.", "Dostawca nie zezwolił na stały dostęp. Zaloguj się ponownie."))
		}
		return OAuthSecret(provider: client.provider, clientId: client.clientId.trimmed, accessToken: tokens.accessToken, refreshToken: refresh,
						   expiresAt: unixNow() + (tokens.expiresIn ?? 3600), tokenUrl: url)
	}

	/// A new access token. Microsoft changes the refresh token along with it; otherwise the old one stays.
	static func refresh(_ secret: OAuthSecret) async throws -> OAuthSecret {
		let tokens = try await request(secret.tokenUrl, [
			("grant_type", "refresh_token"), ("refresh_token", secret.refreshToken), ("client_id", secret.clientId), ("scope", OAuthProvider.scope),
		])
		var renewed = secret
		renewed.accessToken = tokens.accessToken
		if let refresh = tokens.refreshToken, !refresh.isEmpty { renewed.refreshToken = refresh }
		renewed.expiresAt = unixNow() + (tokens.expiresIn ?? 3600)
		return renewed
	}
}
