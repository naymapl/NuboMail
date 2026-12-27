import SQLite3
import XCTest
@testable import NuboCore

/// Opens a copy of a real database and compares what the engine makes of it with what an earlier
/// release stored. Prints only counts. Runs only when asked: `NUBO_DB=<copy> swift test --filter DatabaseTests`.
final class DatabaseTests: XCTestCase {
	func testRealDatabase() throws {
		guard let source = ProcessInfo.processInfo.environment["NUBO_DB"] else { throw XCTSkip("No database given") }
		let copy = FileManager.default.temporaryDirectory.appending(path: "nubo-\(UUID()).sqlite").path
		try FileManager.default.copyItem(atPath: source, toPath: copy)
		defer { for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: copy + suffix) } }

		// Before the update: the bodies as the earlier engine cleaned them.
		let old = try Database(path: copy)
		let bodies = try old.query("SELECT html FROM bodies") { $0.text(0) }
		let count = try old.first("SELECT count(*) FROM messages") { $0.int(0) } ?? 0
		let withAttachments = try old.first("SELECT count(*) FROM bodies WHERE attachments_json != '[]'") { $0.int(0) } ?? 0

		let start = Date()
		let store = try Store(path: copy)
		print("DB opened and updated in \(Int(-start.timeIntervalSinceNow * 1000)) ms; \(count) messages, \(bodies.count) bodies, \(withAttachments) with attachments")
		var total = 0
		for account in try store.accounts() {
			let config = try store.connection(account.id)
			XCTAssertTrue(config.config.receives && config.config.sends)
			for box in try store.mailboxes(account.id) {
				let folder = Folder.mailbox(id: box.id), stored = try store.count(account.id, folder: folder)
				total += Int(stored)
				XCTAssertEqual(try store.messages(account.id, folder: folder, limit: 100_000).count, Int(stored))
				if let first = try store.messages(account.id, folder: folder, limit: 1).first, let word = first.subject.split(separator: " ").first(where: { $0.allSatisfy(\.isLetter) }) {
					XCTAssertTrue(try store.search(account.id, query: String(word), limit: 5000).contains { $0.id == first.id }, "A subject is not found")
				}
			}
			XCTAssertFalse(try store.identities(account.id).isEmpty)
			_ = try store.messages(account.id, folder: .starred, limit: 10)
			_ = try store.pendingActions(account.id)
		}
		XCTAssertEqual(total, Int(count))
		print("DB bodies left: \(try old.first("SELECT count(*) FROM bodies") { $0.int(0) } ?? 0)")

		var same = 0, sameText = 0, remote = 0, slowest = 0.0
		for html in bodies {
			let began = Date(), clean = HTML.sanitize(html)
			slowest = max(slowest, -began.timeIntervalSinceNow)
			func bare(_ html: String) -> String { html.replacingOccurrences(of: " rel=\"noopener noreferrer\"", with: "") }
			if bare(clean) == bare(html) { same += 1 }
			if HTML.text(from: clean) == HTML.text(from: html) { sameText += 1 }
			if HTML.hasRemoteContent(html) == HTML.hasRemoteContent(clean) { remote += 1 }
		}
		print("DB cleaned again: \(same) identical, \(sameText) same text, \(remote) same remote verdict of \(bodies.count); slowest \(Int(slowest * 1000)) ms")
		XCTAssertEqual(sameText, bodies.count)
	}
}
