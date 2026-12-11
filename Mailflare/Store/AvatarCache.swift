import AppKit
import CryptoKit
import SwiftUI
import MailflareCore
import Observation

/// Profile pictures for accounts and inboxes: the Mailflare server's own picture when it has one,
/// Gravatar for other servers. Cached on disk so they show at launch; a 404 keeps the initials.
@MainActor
@Observable
final class AvatarCache {
	private(set) var images: [String: NSImage] = [:]
	@ObservationIgnored private var requested: Set<String> = []
	@ObservationIgnored private let directory: URL

	init(directory: URL) {
		self.directory = directory
		try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
	}

	static func key(account: String, mailbox: String? = nil) -> String { mailbox.map { "\(account)/\($0)" } ?? "account/\(account)" }

	/// Starts loading once per launch for `key`; the cached picture appears immediately.
	func load(key: String, account: Account, mailboxID: String?, email: String) {
		guard requested.insert(key).inserted else { return }
		let file = directory.appendingPathComponent(key.replacingOccurrences(of: "/", with: "_") + ".img")
		// A picture chosen on this Mac is never replaced by the server's.
		if let image = NSImage(contentsOf: localFile(key)) { images[key] = image; return }
		if let data = try? Data(contentsOf: file), let image = NSImage(data: data) { images[key] = image }
		Task {
			guard let result = await Self.fetch(account: account, mailboxID: mailboxID, email: email) else { return }
			switch result {
			case .none:
				try? FileManager.default.removeItem(at: file)
				images[key] = nil
			case .some(let data):
				guard let image = NSImage(data: data) else { return }
				try? data.write(to: file, options: .atomic)
				images[key] = image
			}
		}
	}

	private func localFile(_ key: String) -> URL {
		directory.appendingPathComponent(key.replacingOccurrences(of: "/", with: "_") + ".local")
	}

	func hasLocal(_ key: String) -> Bool { FileManager.default.fileExists(atPath: localFile(key).path) }

	/// Uses a picture chosen on this Mac, shrunk to 256 px.
	func setLocal(key: String, from source: URL) -> Bool {
		guard let original = NSImage(contentsOf: source), original.size.width > 0, original.size.height > 0 else { return false }
		let side: CGFloat = 256, scale = max(side / original.size.width, side / original.size.height)
		let size = NSSize(width: original.size.width * scale, height: original.size.height * scale)
		let shrunk = NSImage(size: NSSize(width: side, height: side))
		shrunk.lockFocus()
		original.draw(in: NSRect(x: (side - size.width) / 2, y: (side - size.height) / 2, width: size.width, height: size.height))
		shrunk.unlockFocus()
		guard let tiff = shrunk.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]),
			  (try? png.write(to: localFile(key), options: .atomic)) != nil else { return false }
		images[key] = shrunk
		return true
	}

	/// Drops the chosen picture; the server's (or Gravatar's) comes back at the next launch.
	func removeLocal(key: String) {
		try? FileManager.default.removeItem(at: localFile(key))
		images[key] = nil
		requested.remove(key)
	}

	func forget(account id: String) {
		images = images.filter { !$0.key.contains(id) }
		requested = requested.filter { !$0.contains(id) }
	}

	/// `.some(data)` is a picture, `.none` means the server has none, nil means try again later.
	private static func fetch(account: Account, mailboxID: String?, email: String) async -> Data??  {
		var web = URLComponents(string: account.serverUrl.contains("://") ? account.serverUrl : "https://\(account.serverUrl)")
		guard let host = web?.host, !host.isEmpty, ["http", "https"].contains(web?.scheme ?? "") else {
			return await gravatar(email)
		}
		guard let secret = KeychainCredentialStore().load(accountId: account.id) else { return nil }
		web?.path = "/api/mobile/avatar"; web?.fragment = nil
		web?.queryItems = mailboxID.map { [URLQueryItem(name: "mailbox", value: $0)] }
		guard let url = web?.url else { return nil }
		var request = URLRequest(url: url)
		request.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
		guard let (data, response) = try? await URLSession.shared.data(for: request), let http = response as? HTTPURLResponse else { return nil }
		// Nothing on the server: the address's Gravatar, then (in the view) a colored initial.
		if http.statusCode == 404 { return await gravatar(email) }
		return http.statusCode == 200 ? .some(data) : nil
	}

	// MARK: Senders

	static func contactKey(_ email: String) -> String { "contact/" + normalize(email) }

	private static func normalize(_ email: String) -> String { email.trimmingCharacters(in: .whitespaces).lowercased() }

	private static func sha256Hex(_ text: String) -> String {
		SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
	}

	private nonisolated static let foundTTL: TimeInterval = 30 * 86400
	private nonisolated static let missTTL: TimeInterval = 7 * 86400

	/// A sender's Gravatar, once per launch. Both outcomes are remembered on disk: a picture is shown
	/// at once from the file and refreshed after a month, and a miss (a `.miss` marker) is not asked
	/// again for a week, so scrolling a long list does not repeat the lookups.
	func loadContact(email: String) {
		let address = Self.normalize(email)
		guard address.contains("@") else { return }
		let key = Self.contactKey(address)
		guard requested.insert(key).inserted else { return }
		let base = directory.appendingPathComponent("contact_" + Self.sha256Hex(address))
		// "img2"/"miss3": pictures and misses from before the logos were cropped and centered do not count.
		let file = base.appendingPathExtension("img2"), miss = base.appendingPathExtension("miss3")
		// A picture chosen on this Mac is never replaced by Gravatar's.
		if let image = NSImage(contentsOf: localFile(key)) { images[key] = image; return }
		Task {
			let cached = await Task.detached(priority: .utility) {
				for old in ["img", "miss", "miss2"] { try? FileManager.default.removeItem(at: base.appendingPathExtension(old)) }
				return Self.readContact(file: file, miss: miss)
			}.value
			if hasLocal(key) { return }
			if let data = cached.data, let image = NSImage(data: data) { images[key] = image }
			if cached.isFresh { return }
			guard let gravatar = await Self.gravatar(address, size: 96), !hasLocal(key) else { return }
			// No Gravatar: the logo of the sender's company, from its domain.
			let result: Data? = if let gravatar { gravatar } else { await domainLogo(for: address) }
			guard !hasLocal(key) else { return }
			switch result {
			case .none:
				try? FileManager.default.removeItem(at: file)
				try? Data().write(to: miss, options: .atomic)
				images[key] = nil
			case .some(let data):
				guard let image = NSImage(data: data) else { return }
				try? data.write(to: file, options: .atomic)
				try? FileManager.default.removeItem(at: miss)
				images[key] = image
			}
		}
	}

	// MARK: Domain logos

	/// Mailboxes anyone can sign up for: their logo says nothing about the sender.
	private static let freeMail: Set<String> = [
		"gmail.com", "googlemail.com", "outlook.com", "hotmail.com", "live.com", "msn.com", "icloud.com", "me.com", "mac.com",
		"yahoo.com", "aol.com", "gmx.com", "gmx.net", "gmx.de", "proton.me", "protonmail.com", "yandex.com", "yandex.ru",
		"mail.ru", "fastmail.com", "zoho.com", "wp.pl", "o2.pl", "onet.pl", "op.pl", "onet.eu", "vp.pl", "interia.pl",
		"interia.eu", "poczta.fm", "int.pl", "gazeta.pl", "tlen.pl", "autograf.pl", "buziaczek.pl", "go2.pl", "poczta.onet.pl",
	]

	/// One lookup per domain per launch, shared by all its senders.
	@ObservationIgnored private var domainLogos: [String: Task<Data?, Never>] = [:]

	private func domainLogo(for address: String) async -> Data? {
		guard let domain = address.split(separator: "@").last.map(String.init), !domain.isEmpty,
			  !Self.freeMail.contains(domain) else { return nil }
		if let task = domainLogos[domain] { return await task.value }
		let task = Task { await Self.fetchLogo(domain) }
		domainLogos[domain] = task
		return await task.value
	}

	/// Keeps the sharpest icon seen so far; "good enough" once it is large.
	private struct LogoPicker {
		var best: NSImage?
		var pixels = 0

		mutating func take(_ image: NSImage?) -> Bool {
			guard let image else { return false }
			let size = AvatarCache.pixelSize(image)
			if size > pixels { best = image; pixels = size }
			return pixels >= 96
		}
	}

	/// Tries, from sharpest to roughest: the site's touch icon, the icons its home page declares,
	/// Google's and DuckDuckGo's favicon copies. A subdomain such as news.ikea.com falls back to ikea.com.
	/// The winner is cropped, centered and given a background (see `prepareLogo`).
	private static func fetchLogo(_ domain: String) async -> Data? {
		let labels = domain.split(separator: ".")
		let secondLevel = labels.count > 2 && ["com", "co", "org", "net", "gov", "edu", "biz", "info"].contains(String(labels[labels.count - 2]))
		let root = labels.suffix(secondLevel ? 3 : 2).joined(separator: ".")
		let hosts = root == domain ? [domain] : [domain, root]
		var picker = LogoPicker()
		for host in hosts {
			let bare = host == root
			var touch = ["https://\(host)/apple-touch-icon.png"]
			if bare { touch.append("https://www.\(host)/apple-touch-icon.png") }
			for address in touch where picker.take(await image(at: address)) { return prepareLogo(picker.best!) }
			for address in await pageIcons(host, tryWWW: bare) where picker.take(await image(at: address)) { return prepareLogo(picker.best!) }
			if picker.take(await image(at: "https://www.google.com/s2/favicons?domain=\(host)&sz=128")) { return prepareLogo(picker.best!) }
			if picker.take(await image(at: "https://icons.duckduckgo.com/ip3/\(host).ico")) { return prepareLogo(picker.best!) }
		}
		return picker.best.flatMap(prepareLogo)
	}

	private static let browserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 15_0) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

	/// The icons a site's home page lists in its <link rel="…icon…"> tags, largest first.
	private static func pageIcons(_ host: String, tryWWW: Bool) async -> [URL] {
		for page in (tryWWW ? ["https://www.\(host)/", "https://\(host)/"] : ["https://\(host)/"]) {
			guard let url = URL(string: page) else { continue }
			var request = URLRequest(url: url, timeoutInterval: 6)
			request.setValue(browserAgent, forHTTPHeaderField: "User-Agent")
			guard let (data, response) = try? await URLSession.shared.data(for: request),
				  let http = response as? HTTPURLResponse, http.statusCode == 200 else { continue }
			let html = String(decoding: data.prefix(400_000), as: UTF8.self)
			let base = http.url ?? url
			var found: [(url: URL, score: Int)] = []
			for tag in matches(#"<link\b[^>]*>"#, in: html) {
				guard let rel = attribute("rel", in: tag)?.lowercased(), rel.contains("icon"), !rel.contains("mask"),
					  let href = attribute("href", in: tag)?.replacingOccurrences(of: "&amp;", with: "&"),
					  !href.hasPrefix("data:"), let link = URL(string: href, relativeTo: base)?.absoluteURL else { continue }
				let sizes = attribute("sizes", in: tag)?.lowercased() ?? ""
				var score = Int(sizes.split(separator: "x").first ?? "") ?? (sizes == "any" || href.lowercased().hasSuffix(".svg") ? 256 : 32)
				if rel.contains("apple-touch") { score += 1000 }
				found.append((link, score))
			}
			return Array(found.sorted { $0.score > $1.score }.map(\.url).prefix(4))
		}
		return []
	}

	private static func matches(_ pattern: String, in text: String) -> [String] {
		guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
		let range = NSRange(text.startIndex..., in: text)
		return regex.matches(in: text, range: range).compactMap { Range($0.range, in: text).map { String(text[$0]) } }
	}

	private static func attribute(_ name: String, in tag: String) -> String? {
		guard let regex = try? NSRegularExpression(pattern: #"\b"# + name + #"\s*=\s*["']([^"']*)["']"#, options: [.caseInsensitive]),
			  let match = regex.firstMatch(in: tag, range: NSRange(tag.startIndex..., in: tag)),
			  let range = Range(match.range(at: 1), in: tag) else { return nil }
		return String(tag[range])
	}

	private static func image(at address: String) async -> NSImage? {
		guard let url = URL(string: address) else { return nil }
		return await image(at: url)
	}

	private static func image(at url: URL) async -> NSImage? {
		var request = URLRequest(url: url, timeoutInterval: 6)
		request.setValue("image/*", forHTTPHeaderField: "Accept")
		request.setValue(browserAgent, forHTTPHeaderField: "User-Agent")
		guard let (data, response) = try? await URLSession.shared.data(for: request),
			  let http = response as? HTTPURLResponse, http.statusCode == 200,
			  !(http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased().hasPrefix("text"),
			  let image = NSImage(data: data), image.size.width >= 1, pixelSize(image) >= 16 else { return nil }
		return image
	}

	/// The largest bitmap in the file (an .ico holds several); vector images count as large.
	fileprivate nonisolated static func pixelSize(_ image: NSImage) -> Int {
		let bitmap = image.representations.map { min($0.pixelsWide, $0.pixelsHigh) }.max() ?? 0
		return bitmap > 0 ? bitmap : 256
	}

	/// Makes a logo fit the round avatar: trims the empty margin around the mark, centers it with
	/// room to spare inside the circle, and fills the rest with the logo's own background color
	/// (or white, or dark grey for a white mark on a transparent background).
	private static func prepareLogo(_ image: NSImage) -> Data? {
		let largest = image.representations.max { $0.pixelsWide < $1.pixelsWide }
		var sourceSize = CGSize(width: largest?.pixelsWide ?? 0, height: largest?.pixelsHigh ?? 0)
		if sourceSize.width <= 0 || sourceSize.height <= 0 {
			let aspect = image.size.height > 0 ? image.size.width / image.size.height : 1
			sourceSize = aspect >= 1 ? CGSize(width: 256, height: 256 / aspect) : CGSize(width: 256 * aspect, height: 256)
		}
		let scale = min(1, 256 / max(sourceSize.width, sourceSize.height))
		let w = max(1, Int(sourceSize.width * scale)), h = max(1, Int(sourceSize.height * scale))
		var proposed = CGRect(x: 0, y: 0, width: w, height: h)
		guard let source = image.cgImage(forProposedRect: &proposed, context: nil, hints: nil) else { return nil }

		// Read the pixels (rows top to bottom, RGBA premultiplied).
		let space = CGColorSpace(name: CGColorSpace.sRGB)!
		guard let reader = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
									 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
		reader.interpolationQuality = .high
		reader.draw(source, in: CGRect(x: 0, y: 0, width: w, height: h))
		guard let raster = reader.makeImage(), let buffer = reader.data else { return nil }
		let px = buffer.bindMemory(to: UInt8.self, capacity: w * h * 4)
		func pixel(_ x: Int, _ y: Int) -> (r: Int, g: Int, b: Int, a: Int) {
			let i = (y * w + x) * 4
			return (Int(px[i]), Int(px[i + 1]), Int(px[i + 2]), Int(px[i + 3]))
		}

		// Opaque corners of one color: that is the logo's background.
		let corners = [pixel(0, 0), pixel(w - 1, 0), pixel(0, h - 1), pixel(w - 1, h - 1)]
		let opaque = corners.allSatisfy { $0.a > 240 }
			&& corners.allSatisfy { c in abs(c.r - corners[0].r) + abs(c.g - corners[0].g) + abs(c.b - corners[0].b) < 40 }
		let bg = opaque ? (r: corners.map(\.r).reduce(0, +) / 4, g: corners.map(\.g).reduce(0, +) / 4, b: corners.map(\.b).reduce(0, +) / 4) : (r: 255, g: 255, b: 255)

		var minX = w, minY = h, maxX = -1, maxY = -1
		var lightness = 0, counted = 0
		for y in 0..<h {
			for x in 0..<w {
				let p = pixel(x, y)
				guard p.a > 28 else { continue }
				if opaque && abs(p.r - bg.r) + abs(p.g - bg.g) + abs(p.b - bg.b) < 48 { continue }
				minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
				if !opaque { lightness += (p.r + p.g + p.b) * 255 / max(p.a, 1); counted += 1 }
			}
		}
		var crop = CGRect(x: 0, y: 0, width: w, height: h)
		if maxX >= minX && maxY >= minY {
			crop = CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
		}
		// A white mark on a transparent background would vanish on white.
		var fill = bg
		if !opaque && counted > 0 && lightness / counted > 3 * 235 { fill = (r: 52, g: 52, b: 56) }
		guard let mark = raster.cropping(to: crop) else { return nil }

		let side: CGFloat = 128
		guard let canvas = CGContext(data: nil, width: Int(side), height: Int(side), bitsPerComponent: 8, bytesPerRow: Int(side) * 4,
									 space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
		canvas.setFillColor(CGColor(srgbRed: CGFloat(fill.r) / 255, green: CGFloat(fill.g) / 255, blue: CGFloat(fill.b) / 255, alpha: 1))
		canvas.fill(CGRect(x: 0, y: 0, width: side, height: side))
		// The mark's corners stay inside the circle, with a margin.
		let cw = crop.width, ch = crop.height
		let fit = min(0.66 * side / max(cw, ch), 0.84 * side / (cw * cw + ch * ch).squareRoot())
		let dw = cw * fit, dh = ch * fit
		canvas.interpolationQuality = .high
		canvas.draw(mark, in: CGRect(x: (side - dw) / 2, y: (side - dh) / 2, width: dw, height: dh))
		guard let result = canvas.makeImage() else { return nil }
		return NSBitmapImageRep(cgImage: result).representation(using: .png, properties: [:])
	}

	private nonisolated static func readContact(file: URL, miss: URL) -> (data: Data?, isFresh: Bool) {
		func age(_ url: URL) -> TimeInterval? {
			guard let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate else { return nil }
			return Date().timeIntervalSince(date)
		}
		if let age = age(file), let data = try? Data(contentsOf: file) { return (data, age < foundTTL) }
		if let age = age(miss) { return (nil, age < missTTL) }
		return (nil, false)
	}

	private static func gravatar(_ email: String, size: Int = 256) async -> Data?? {
		let normalized = normalize(email)
		guard !normalized.isEmpty else { return nil }
		let hash = sha256Hex(normalized)
		guard let url = URL(string: "https://gravatar.com/avatar/\(hash)?s=\(size)&d=404"),
			  let (data, response) = try? await URLSession.shared.data(from: url), let http = response as? HTTPURLResponse else { return nil }
		if http.statusCode == 404 { return .some(nil) }
		return http.statusCode == 200 ? .some(data) : nil
	}
}

/// The look every avatar falls back to when there is no picture: the initial in dark text on one of
/// ten pastel colors picked from a hash of the address or key (the web app's palette and hash).
enum AvatarStyle {
	private static let palette: [UInt32] = [
		0xFFCDD2, 0xF8BBD0, 0xE1BEE7, 0xC5CAE9, 0xBBDEFB, 0xB2DFDB, 0xC8E6C9, 0xFFE0B2, 0xD7CCC8, 0xCFD8DC,
	]

	static let text = Color(red: 0.125, green: 0.129, blue: 0.141)

	static func background(for identity: String) -> Color {
		var hash: Int32 = 0
		for unit in identity.trimmingCharacters(in: .whitespaces).lowercased().utf16 { hash = hash &* 31 &+ Int32(unit) }
		let rgb = palette[Int(UInt32(bitPattern: hash) % UInt32(palette.count))]
		return Color(red: Double((rgb >> 16) & 0xFF) / 255, green: Double((rgb >> 8) & 0xFF) / 255, blue: Double(rgb & 0xFF) / 255)
	}
}
