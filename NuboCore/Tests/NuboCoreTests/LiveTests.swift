import XCTest
@testable import NuboCore

/// Encryption against real servers, without signing in. Runs only when asked: `NUBO_LIVE=1 swift test --filter LiveTests`.
final class LiveTests: XCTestCase {
	override func setUpWithError() throws { try XCTSkipUnless(ProcessInfo.processInfo.environment["NUBO_LIVE"] != nil) }

	func testTLSAndSTARTTLS() async throws {
		let servers: [(String, UInt16, TransportSecurity, Connection.Dialect)] = [
			("imap.gmail.com", 993, .tls, .imap), ("imap.mail.me.com", 993, .tls, .imap), ("outlook.office365.com", 993, .tls, .imap), ("imap.mail.yahoo.com", 993, .tls, .imap),
			("smtp.gmail.com", 465, .tls, .smtp), ("smtp.gmail.com", 587, .startTls, .smtp), ("smtp.mail.me.com", 587, .startTls, .smtp),
			("smtp.office365.com", 587, .startTls, .smtp), ("outlook.office365.com", 143, .startTls, .imap),
		]
		for (host, port, security, dialect) in servers {
			do {
				let connection = try await Connection.open(MailEndpoint(host: host, port: port, security: security), dialect: dialect)
				if security == .tls { _ = try await connection.readLine() }
				try await connection.write(dialect == .imap ? "A1 CAPABILITY\r\n" : "EHLO [127.0.0.1]\r\n")
				let line = String(utf8: try await connection.readLine())
				XCTAssertTrue(line.hasPrefix(dialect == .imap ? "* CAPABILITY" : "250"), "\(host):\(port) \(line)")
				print("LIVE ok \(host):\(port) \(security)")
				connection.close()
			} catch { XCTFail("\(host):\(port) \(error)") }
		}
	}

	func testCertificatesAreChecked() async throws {
		do {
			_ = try await Connection.open(MailEndpoint(host: "self-signed.badssl.com", port: 443, security: .tls), dialect: .imap)
			XCTFail("A self-signed certificate was accepted")
		} catch CoreError.Network(let message) { print("LIVE refused: \(message)") }
	}
}
