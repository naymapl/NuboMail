import AppKit
import Observation
import Security

/// Updates from this fork's GitHub releases, and only after the user agrees.
///
/// Once a day (and from Settings on demand) it asks GitHub for the latest release of naymapl/NuboMail.
/// A newer version is offered in the sidebar; installing downloads NuboMail.zip, unpacks it, checks
/// that the new app is signed with the same certificate as this one (so a file that did not come from
/// the same build machine is never installed), then quits, swaps the bundle and starts the new one.
/// Nothing else is sent anywhere: GitHub sees an anonymous request for the public release list.
@MainActor
@Observable
final class Updater {
	static let shared = Updater()

	struct Release: Equatable {
		var version: String
		var title: String
		var notes: String
		var download: URL
		var page: URL?
	}

	enum State: Equatable {
		case idle
		case checking
		case upToDate
		case downloading
		case installing
		case failed(String)
	}

	static let autoCheckKey = "updates.autoCheck"
	private static let lastCheckKey = "updates.lastCheck"
	private static let snoozedKey = "updates.snoozedVersion"
	private static let snoozedUntilKey = "updates.snoozedUntil"
	private static let latestURL = URL(string: "https://api.github.com/repos/naymapl/NuboMail/releases/latest")!
	private static let interval: TimeInterval = 24 * 60 * 60

	private(set) var available: Release?
	private(set) var state: State = .idle
	private(set) var lastCheck: Date? = UserDefaults.standard.object(forKey: Updater.lastCheckKey) as? Date
	/// The sidebar notice was put off with Later; it comes back a day later or for a newer version.
	private(set) var snoozed = false

	@ObservationIgnored private var timer: Timer?

	static var currentVersion: String {
		Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
	}

	/// Checks now if the last check is a day old, then looks again every hour whether a day has passed.
	func start() {
		UserDefaults.standard.register(defaults: [Self.autoCheckKey: true])
		checkIfDue()
		timer?.invalidate()
		timer = Timer.scheduledTimer(withTimeInterval: 60 * 60, repeats: true) { _ in
			Task { @MainActor in Updater.shared.checkIfDue() }
		}
	}

	private func checkIfDue() {
		guard UserDefaults.standard.bool(forKey: Self.autoCheckKey) else { return }
		if let lastCheck, Date().timeIntervalSince(lastCheck) < Self.interval { return }
		Task { await check() }
	}

	/// Asks GitHub for the latest release. `manual` comes from Settings and also clears a snooze.
	func check(manual: Bool = false) async {
		guard state != .checking, state != .downloading, state != .installing else { return }
		state = .checking
		do {
			var request = URLRequest(url: Self.latestURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
			request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
			request.setValue("NuboMail", forHTTPHeaderField: "User-Agent")
			let (data, response) = try await URLSession.shared.data(for: request)
			guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw UpdateError.server }
			let release = try JSONDecoder().decode(GitHubRelease.self, from: data)
			lastCheck = Date()
			UserDefaults.standard.set(lastCheck, forKey: Self.lastCheckKey)
			let version = release.tagName.trimmingCharacters(in: CharacterSet(charactersIn: "vV "))
			guard Self.isNewer(version, than: Self.currentVersion),
				  let asset = release.assets.first(where: { $0.name == "NuboMail.zip" }) ?? release.assets.first(where: { $0.name.hasSuffix(".zip") })
			else {
				available = nil
				state = .upToDate
				return
			}
			available = Release(version: version, title: release.name ?? "NuboMail \(version)", notes: release.body ?? "",
								download: asset.browserDownloadURL, page: release.htmlURL)
			let defaults = UserDefaults.standard
			if manual {
				defaults.removeObject(forKey: Self.snoozedKey)
				snoozed = false
			} else {
				let until = defaults.object(forKey: Self.snoozedUntilKey) as? Date ?? .distantPast
				snoozed = defaults.string(forKey: Self.snoozedKey) == version && until > Date()
			}
			state = .idle
		} catch {
			state = .failed(manual ? L("Couldn't check for updates. Check your connection and try again.",
									   "Nie udało się sprawdzić aktualizacji. Sprawdź połączenie i spróbuj ponownie.") : "")
			if !manual { state = .idle }
		}
	}

	/// Hides the notice for this version for a day.
	func later() {
		guard let available else { return }
		UserDefaults.standard.set(available.version, forKey: Self.snoozedKey)
		UserDefaults.standard.set(Date().addingTimeInterval(Self.interval), forKey: Self.snoozedUntilKey)
		snoozed = true
	}

	/// Downloads, verifies and installs the offered version, then restarts into it.
	func install() async {
		guard let release = available, state != .downloading, state != .installing else { return }
		state = .downloading
		do {
			let fm = FileManager.default
			let current = Bundle.main.bundleURL
			guard fm.isWritableFile(atPath: current.deletingLastPathComponent().path) else { throw UpdateError.notWritable }

			let work = fm.temporaryDirectory.appendingPathComponent("NuboMail-update-\(UUID().uuidString)", isDirectory: true)
			try fm.createDirectory(at: work, withIntermediateDirectories: true)
			let (downloaded, response) = try await URLSession.shared.download(from: release.download)
			guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw UpdateError.server }
			let zip = work.appendingPathComponent("NuboMail.zip")
			try fm.moveItem(at: downloaded, to: zip)

			state = .installing
			let unpacked = work.appendingPathComponent("unpacked", isDirectory: true)
			try await Self.run("/usr/bin/ditto", ["-x", "-k", zip.path, unpacked.path])
			guard let newApp = try fm.contentsOfDirectory(at: unpacked, includingPropertiesForKeys: nil)
				.first(where: { $0.pathExtension == "app" }) else { throw UpdateError.badArchive }

			try Self.verify(newApp, version: release.version)
			_ = try? await Self.run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", newApp.path])

			try Self.swapAndRelaunch(current: current, new: newApp, work: work)
			NSApp.terminate(nil)
		} catch {
			state = .failed((error as? UpdateError)?.message ?? L("The update couldn't be installed.", "Nie udało się zainstalować aktualizacji."))
		}
	}

	// MARK: Checks

	static func isNewer(_ a: String, than b: String) -> Bool {
		let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
		for i in 0..<max(x.count, y.count) {
			let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
			if l != r { return l > r }
		}
		return false
	}

	/// The new app must be valid, be NuboMail, be the offered version, and be signed with the same
	/// certificate as the running app.
	private static func verify(_ app: URL, version: String) throws {
		guard let info = Bundle(url: app)?.infoDictionary,
			  info["CFBundleIdentifier"] as? String == Bundle.main.bundleIdentifier,
			  info["CFBundleShortVersionString"] as? String == version
		else { throw UpdateError.badArchive }

		var staticCode: SecStaticCode?
		guard SecStaticCodeCreateWithPath(app as CFURL, [], &staticCode) == errSecSuccess, let staticCode,
			  SecStaticCodeCheckValidity(staticCode, SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate), nil) == errSecSuccess
		else { throw UpdateError.signature }

		var running: SecCode?
		var runningStatic: SecStaticCode?
		guard SecCodeCopySelf([], &running) == errSecSuccess, let running,
			  SecCodeCopyStaticCode(running, [], &runningStatic) == errSecSuccess, let runningStatic,
			  let mine = leafCertificate(runningStatic), let theirs = leafCertificate(staticCode), mine == theirs
		else { throw UpdateError.signature }
	}

	private static func leafCertificate(_ code: SecStaticCode) -> Data? {
		var info: CFDictionary?
		guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
			  let dict = info as? [String: Any],
			  let certs = dict[kSecCodeInfoCertificates as String] as? [SecCertificate],
			  let leaf = certs.first
		else { return nil }
		return SecCertificateCopyData(leaf) as Data
	}

	// MARK: Installing

	/// A small script waits for this app to quit, moves the new bundle into place (putting the old
	/// one back if that fails), opens it and cleans up.
	private static func swapAndRelaunch(current: URL, new: URL, work: URL) throws {
		let backup = work.appendingPathComponent("old.app")
		let script = """
		while kill -0 "$1" 2>/dev/null; do sleep 0.2; done
		if mv "$2" "$4"; then
			if mv "$3" "$2"; then rm -rf "$4"; else mv "$4" "$2"; fi
		fi
		open "$2"
		rm -rf "$5"
		"""
		let process = Process()
		process.executableURL = URL(fileURLWithPath: "/bin/sh")
		process.arguments = ["-c", script, "nubomail-update", String(ProcessInfo.processInfo.processIdentifier),
							 current.path, new.path, backup.path, work.path]
		try process.run()
	}

	@discardableResult
	private static func run(_ tool: String, _ arguments: [String]) async throws -> Int32 {
		try await withCheckedThrowingContinuation { continuation in
			let process = Process()
			process.executableURL = URL(fileURLWithPath: tool)
			process.arguments = arguments
			process.terminationHandler = { p in
				if p.terminationStatus == 0 { continuation.resume(returning: 0) }
				else { continuation.resume(throwing: UpdateError.badArchive) }
			}
			do { try process.run() } catch { continuation.resume(throwing: error) }
		}
	}

	enum UpdateError: Error {
		case server, badArchive, signature, notWritable

		var message: String {
			switch self {
			case .server: L("GitHub didn't answer. Try again later.", "GitHub nie odpowiada. Spróbuj ponownie później.")
			case .badArchive: L("The downloaded file isn't a valid NuboMail.", "Pobrany plik nie jest prawidłowym NuboMail.")
			case .signature: L("The new version isn't signed like this one, so it wasn't installed.", "Nowa wersja nie ma tego samego podpisu co obecna, więc nie została zainstalowana.")
			case .notWritable: L("NuboMail can't replace itself in this folder. Download the update from GitHub instead.", "NuboMail nie może podmienić się w tym folderze. Pobierz aktualizację z GitHuba.")
			}
		}
	}

	private struct GitHubRelease: Decodable {
		struct Asset: Decodable {
			var name: String
			var browserDownloadURL: URL
			enum CodingKeys: String, CodingKey { case name, browserDownloadURL = "browser_download_url" }
		}
		var tagName: String
		var name: String?
		var body: String?
		var htmlURL: URL?
		var assets: [Asset]
		enum CodingKeys: String, CodingKey { case tagName = "tag_name", name, body, htmlURL = "html_url", assets }
	}
}
