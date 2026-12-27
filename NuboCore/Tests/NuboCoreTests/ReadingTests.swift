import XCTest
@testable import NuboCore

final class ReadingTests: XCTestCase {
	private func message(_ text: String) -> MIMEMessage { MIMEMessage(Array(text.replacingOccurrences(of: "\n", with: "\r\n").utf8)) }

	func testSummary() {
		let raw = "From: Ann Example <ann@example.com>\r\nTo: bob@example.com, Cy <cy@example.com>\r\nSubject: Quarterly numbers\r\nDate: Thu, 02 Jan 2026 03:04:05 +0000\r\nMessage-ID: <m1@example.com>\r\nContent-Type: text/plain\r\n\r\nHello   Bob,\r\nthe numbers are in.\r\n"
		let row = MailSync.summary("m/INBOX", FetchedMessage(uid: 7, flags: ["\\seen"], size: 120, body: Array(raw.utf8))).summary
		XCTAssertEqual(row.id, "m/INBOX:7")
		XCTAssertEqual([row.fromName, row.fromEmail, row.subject, row.preview, row.toDisplay, row.threadId],
					   ["Ann Example", "ann@example.com", "Quarterly numbers", "Hello Bob, the numbers are in.", "bob, Cy", "t/m1@example.com"])
		XCTAssertEqual(row.receivedAt, 1_767_323_045)
		XCTAssertTrue(row.seen && !row.flagged && !row.hasAttachment)
	}

	func testHeaderCompleteness() {
		XCTAssertFalse(MailSync.headersComplete(Array("A: b\r\nC: d\r\n".utf8)))
		XCTAssertTrue(MailSync.headersComplete(Array("A: b\r\n\r\nx".utf8)))
		XCTAssertTrue(MailSync.headersComplete(Array("A: b\n\nx".utf8)))
	}

	func testEncodedWords() {
		XCTAssertEqual(EncodedWords.decode("=?UTF-8?Q?Za=C5=BC=C3=B3=C5=82=C4=87_g=C4=99=C5=9Bl=C4=85?= jaźń"), "Zażółć gęślą jaźń")
		// A character split between two words, as many senders do.
		XCTAssertEqual(EncodedWords.decode("=?utf-8?B?xYI=?=\r\n =?utf-8?B?xA==?= =?utf-8?B?hQ==?="), "łą")
		XCTAssertEqual(EncodedWords.decode("=?iso-8859-2?Q?=B3=F3d=BC?= =?windows-1250?Q?=B3=F3d=9F?="), "łódźłódź")
		XCTAssertEqual(EncodedWords.decode("a =?utf-8?q?b?= c =?broken"), "a b c =?broken")
		XCTAssertEqual(EncodedWords.decode("=?iso-8859-1?Q?Fr\u{F6}sche_=F6?="), "Frösche ö")
	}

	func testAddresses() {
		func parse(_ text: String) -> [String] { AddressParser.parse(text).map { "\($0.name ?? "-")|\($0.email)" } }
		XCTAssertEqual(parse("Ann <a@b.pl>, c@d.pl"), ["Ann|a@b.pl", "-|c@d.pl"])
		XCTAssertEqual(parse("\"Kowalski, Jan \\\"J\\\"\" <jan@b.pl>, e@f.pl (Ewa)"), ["Kowalski, Jan \"J\"|jan@b.pl", "Ewa|e@f.pl"])
		XCTAssertEqual(parse("Team: a@b.pl, B <b@b.pl>;, undisclosed-recipients:;"), ["-|a@b.pl", "B|b@b.pl"])
		XCTAssertEqual(parse("=?utf-8?Q?=C5=81ukasz=2C_Nowak?= <l@b.pl>"), ["Łukasz, Nowak|l@b.pl"])
	}

	func testDates() {
		let expected: Int64 = 1_767_323_045
		for text in ["Fri, 02 Jan 2026 04:04:05 +0100", "2 Jan 2026 03:04:05 GMT (UTC)", "02-Jan-2026 03:04:05 +0000", " 2-Jan-2026 03:04:05 +0000", "Thu, 1 Jan 26 22:04:05 EST", "01 Jan 2026 22:04:05 -0500"] {
			XCTAssertEqual(MailDateParser.parse(text), expected, text)
		}
		XCTAssertNil(MailDateParser.parse("yesterday"))
	}

	func testAlternativeWithAttachments() {
		let parsed = message("""
			Subject: x
			Content-Type: multipart/mixed; boundary="outer"

			preamble
			--outer
			Content-Type: multipart/alternative; boundary=inner

			--inner
			Content-Type: text/plain; charset=utf-8
			Content-Transfer-Encoding: quoted-printable

			Cze=C5=9B=C4=87 =
			tam
			--inner
			Content-Type: multipart/related; boundary=rel

			--rel
			Content-Type: text/html; charset=utf-8

			<p>Hi <img src="cid:pic@1"></p>
			--rel
			Content-Type: image/png; name=pic.png
			Content-ID: <pic@1>
			Content-Transfer-Encoding: base64

			AQID
			--rel--
			--inner--
			--outer
			Content-Type: application/pdf
			Content-Disposition: attachment; filename*0*=UTF-8''Umowa%20na; filename*1*=%20%C5%82%C3%B3d%C5%BA.pdf
			Content-Transfer-Encoding: base64

			QUJD
			--outer
			Content-Type: text/plain
			Content-Disposition: attachment; filename="=?utf-8?B?xYJhZG5l?=.txt"

			notes
			--outer--
			epilogue
			""")
		XCTAssertEqual(parsed.plainText, "Cześć tam")
		XCTAssertEqual(parsed.htmlBody.count, 1)
		XCTAssertEqual(parsed.attachments.map(parsed.fileName), ["pic.png", "Umowa na łódź.pdf", "ładne.txt"])
		let body = MailSync.body("m/INBOX:1", parsed.raw)
		XCTAssertTrue(body.html.contains("data:image/png;base64,AQID"), body.html)
		// The picture is in the text already; the others keep their places.
		XCTAssertEqual(body.attachments.map(\.blobId), ["m/INBOX:1#1", "m/INBOX:1#2"])
		XCTAssertEqual(body.attachments.map(\.size), [3, 5])
	}

	func testMixedTextPartsAreJoined() {
		let parsed = message("""
			Content-Type: multipart/mixed; boundary=b

			--b
			Content-Type: text/html

			<p>One</p>
			--b
			Content-Type: image/jpeg

			xx
			--b
			Content-Type: text/plain

			Two <3
			--b--
			""")
		XCTAssertTrue(parsed.html.contains("<p>One</p>") && parsed.html.contains("Two &lt;3"), parsed.html)
		XCTAssertEqual(parsed.attachments.count, 1)
	}

	func testForwardedMessageIsAnAttachment() {
		let parsed = message("""
			Content-Type: multipart/mixed; boundary=b

			--b

			See below
			--b
			Content-Type: message/rfc822

			Subject: Old news
			Content-Type: text/plain

			inner
			--b--
			""")
		XCTAssertEqual(parsed.plainText, "See below")
		XCTAssertEqual(parsed.attachments.map(parsed.fileName), ["Old news.eml"])
	}

	func testBrokenMessages() {
		XCTAssertEqual(message("just text").plainText, "just text")
		XCTAssertEqual(message("Content-Type: multipart/mixed; boundary=nope\n\nstill readable").plainText, "still readable")
		// Cut off in the middle, as every message in a list is.
		XCTAssertEqual(message("Content-Type: multipart/mixed; boundary=b\n\n--b\nContent-Type: text/plain\n\nthe sta").plainText, "the sta")
		_ = MIMEMessage([])
		_ = MIMEMessage([0x0D])
		var deep = ""
		for level in 0..<200 { deep += "Content-Type: multipart/mixed; boundary=b\(level)\n\n--b\(level)\n" }
		_ = message(deep)
		var random = SystemRandomNumberGenerator()
		let pieces = ["--b\r\n", "--b--", "Content-Type: multipart/alternative; boundary=b\r\n", "\r\n\r\n", "=?utf-8?b?", "<a href='", "\"", "=C5", ";", "<!--", "</", "&#x", "(", "a", "\\", "<style>", "name*0*="]
		for _ in 0..<3000 {
			let junk = (0..<Int.random(in: 1...40, using: &random)).map { _ in pieces.randomElement(using: &random)! }.joined()
			let parsed = MIMEMessage(Array(junk.utf8))
			_ = MailSync.body("m/x:1", parsed.raw)
			_ = AddressParser.parse(junk)
			_ = IMAPParser.parse(Array(junk.utf8)[...], [])
		}
	}

	func testUndeclaredPolishText() {
		XCTAssertEqual(Charset.decode([0xB3, 0xF3, 0x64, 0x9F], label: nil), "łódź")
		XCTAssertEqual(Charset.decode(Array("łódź".utf8), label: nil), "łódź")
		XCTAssertEqual(Charset.decode([0x80], label: "iso-8859-1"), "€")
		XCTAssertEqual(Charset.decode([0xB1], label: "ISO-8859-2"), "ą")
		XCTAssertEqual(Charset.decode([0x1B, 0x24, 0x42, 0x24, 0x22, 0x1B, 0x28, 0x42], label: "iso-2022-jp"), "あ")
	}

	// MARK: HTML

	func testSanitizer() {
		let cases = [
			("<div onclick=\"x()\" style=\"color:red\">Hi<script>alert(1)</script></div>", "<div style=\"color:red\">Hi</div>"),
			("<html><head><title>T</title></head><body><p>Hi</p></body></html>", "<p>Hi</p>"),
			("<style>p{color:red}</style><p>x</p>", "<style>p{color:red}</style><p>x</p>"),
			("<a href=\"javascript:alert(1)\">x</a>", "<a rel=\"noopener noreferrer\">x</a>"),
			("<a href=\" java\nscript&colon;alert(1)\">x</a>", "<a rel=\"noopener noreferrer\">x</a>"),
			("<a href=\"data:text/html,x\">x</a>", "<a rel=\"noopener noreferrer\">x</a>"),
			("<a href='https://a.pl/?q=\"1\"'>x</a>", "<a href=\"https://a.pl/?q=&quot;1&quot;\" rel=\"noopener noreferrer\">x</a>"),
			("<img src=x onerror=alert(1)>", "<img src=\"x\">"),
			("<svg/onload=alert(1)>", ""), ("<iframe src=x><b>y</b></iframe>z", "z"),
			("<!-- <b>no</b> -->yes<!-->ok", "yesok"), ("a < b && c > d", "a &lt; b && c &gt; d"),
			("<form action=x><input value=y>text</form>", "text"), ("<b>open", "<b>open</b>"), ("stray</div></table>", "stray"),
			("<table><tr><td><b>x</div></td><td>y</td></tr></table>", "<table><tr><td><b>x</td><td>y</td></tr></table></b>"),
			("<noscript><p title=\"</noscript><img src=x onerror=alert(1)>\">", "<p title=\"&lt;/noscript&gt;&lt;img src=x onerror=alert(1)&gt;\">"),
			("<style></style\n><img src=q onerror=1></style>", "<style></style><img src=\"q\">"), ("x</br>y<br/>z", "x<br>y<br>z"),
		]
		for (input, expected) in cases { XCTAssertEqual(HTML.sanitize(input), expected, input) }
	}

	func testSanitizingTwiceChangesNothing() {
		for input in ["<b>open", "<table><tr><td><b>x</td></tr></table>", "a < b", "<p>one<p>two", "<a href='https://a.pl?a=1&b=2'>x</a>"] {
			let once = HTML.sanitize(input)
			XCTAssertEqual(HTML.sanitize(once).replacingOccurrences(of: " rel=\"noopener noreferrer\"", with: ""), once.replacingOccurrences(of: " rel=\"noopener noreferrer\"", with: ""), input)
		}
	}

	func testRemoteContent() {
		for html in ["<img src=\"https://t.example/p.gif\">", "<img src='//t.example/p'>", "<td background=http://a.pl/x>", "<p style=\"background:url('https://a.pl/x')\">", "<style>@import 'x'</style>"] {
			XCTAssertTrue(HTML.hasRemoteContent(HTML.sanitize(html)), html)
		}
		XCTAssertFalse(HTML.hasRemoteContent(HTML.sanitize("<p>plain</p><img src=\"cid:x\"><a href=\"https://a.pl\">x</a>")))
	}

	func testTextFromHTML() {
		XCTAssertEqual(HTML.text(from: "<style>x{}</style><p>Cze&sacute;&cacute;&nbsp;&#x142;&#243;d&#378;</p>\n\n\n<ul><li>a<li>b</ul><script>no</script>&amp;lt; &unknown; & x"),
					   "Cześć łódź\n\n• a\n• b\n&lt; &unknown; & x")
	}

	// MARK: Building

	func testBuiltMessageReadsBack() throws {
		let identity = Identity(id: "imap", name: "Łukasz", email: "l@example.com")
		var message = OutgoingMessage(identityId: "imap", to: [EmailAddress(name: "Kowalski, Jan", email: "jan@example.com"), EmailAddress(name: "Żaneta", email: "z@example.com")],
									  cc: [], bcc: [EmailAddress(name: nil, email: "secret@example.com")],
									  subject: "Zażółć gęślą jaźń — bardzo długi temat, który nie zmieści się w jednym zakodowanym słowie 🙂",
									  html: "<p>Cześć = \(String(repeating: "ą", count: 200))</p><script>x</script>\n.\n.kropka", inReplyTo: "<parent@x>", references: ["a@x", "parent@x"],
									  attachments: [], replacesDraftId: nil)
		let file = MessageBuilder.File(name: "łódź \"1\".pdf", mimeType: "application/pdf", bytes: Array(0...255) + Array(0...255))
		let raw = try MessageBuilder.build(from: identity, message, files: [file])
		XCTAssertTrue(raw.allSatisfy { $0 < 0x80 })
		let text = String(utf8: raw)
		XCTAssertTrue(text.components(separatedBy: "\r\n").allSatisfy { $0.count <= 78 && !$0.contains("\n") })
		XCTAssertFalse(text.contains("secret@"))
		let parsed = MIMEMessage(raw), body = MailSync.body("m/a:1", raw)
		XCTAssertEqual(parsed.headers.subject, message.subject)
		XCTAssertEqual(parsed.headers.addresses("from"), [EmailAddress(name: "Łukasz", email: "l@example.com")])
		XCTAssertEqual(parsed.headers.addresses("to"), message.to)
		XCTAssertEqual(parsed.headers.ids("references"), ["a@x", "parent@x"])
		XCTAssertEqual(body.html.replacingOccurrences(of: "\r\n", with: "\n"), HTML.sanitize(message.html))
		XCTAssertEqual(parsed.attachments.map(parsed.fileName), ["łódź _1_.pdf"])
		XCTAssertEqual(parsed.bytes(parsed.attachments[0]), file.bytes)
		XCTAssertEqual(try XCTUnwrap(parsed.headers.date), unixNow(), accuracy: 5)

		message.to[0].email = "jan@example.com>\r\nRCPT TO:<evil@example.com"
		XCTAssertThrowsError(try MessageBuilder.build(from: identity, message, files: []))
		message.to.removeFirst()
		message.subject = "a\r\nBcc: evil@example.com"
		XCTAssertNil(MIMEMessage(try MessageBuilder.build(from: identity, message, files: [])).headers["bcc"])
		XCTAssertEqual(MIMEMessage(try MessageBuilder.build(from: identity, message, files: [], isDraft: true)).headers.addresses("bcc").map(\.email), ["secret@example.com"])
	}

	func testDotStuffing() {
		XCTAssertEqual(String(utf8: SMTPClient.stuffed(Array(".a\r\n..b\r\nc".utf8))), "..a\r\n...b\r\nc\r\n.\r\n")
	}

	func testReplies() {
		func detail(from: String, to: [String], cc: [String] = [], replyTo: [String] = []) -> MessageDetail {
			func list(_ emails: [String]) -> [EmailAddress] { emails.map { EmailAddress(name: nil, email: $0) } }
			let summary = MessageSummary(id: "1", threadId: "1", mailboxId: "m", fromName: "", fromEmail: from, toDisplay: "", subject: "Plan", preview: "", receivedAt: 0, seen: true, flagged: false, hasAttachment: false)
			return MessageDetail(summary: summary, to: list(to), cc: list(cc), replyTo: list(replyTo), html: "<p>x</p>", hasRemoteContent: false, attachments: [], messageId: "id@x", references: ["root@x"])
		}
		let me = [Identity(id: "imap", name: "", email: "me@x.pl")]
		let all = Compose.template(detail(from: "a@x.pl", to: ["ME@x.pl", "b@x.pl"], cc: ["c@x.pl", "a@x.pl"]), .replyAll, me)
		XCTAssertEqual(all.to.map(\.email), ["a@x.pl", "b@x.pl"])
		XCTAssertEqual(all.cc.map(\.email), ["c@x.pl"])
		XCTAssertEqual(all.references, ["root@x", "id@x"])
		XCTAssertEqual(all.subject, "Re: Plan")
		XCTAssertEqual(Compose.template(detail(from: "me@x.pl", to: ["b@x.pl"]), .reply, me).to.map(\.email), ["b@x.pl"])
		XCTAssertEqual(Compose.template(detail(from: "me@x.pl", to: ["me@x.pl"]), .reply, me).to.map(\.email), ["me@x.pl"])
		XCTAssertEqual(Compose.template(detail(from: "a@x.pl", to: ["me@x.pl"], replyTo: ["list@x.pl"]), .reply, me).to.map(\.email), ["list@x.pl"])
		XCTAssertEqual(Compose.subject("Re:", "RE: x"), "RE: x")
		XCTAssertEqual(Compose.subject("Re:", "Odp: x"), "Odp: x")
	}

	// MARK: IMAP

	func testIMAPParser() {
		let values = IMAPParser.parse(Array("12 FETCH (UID 7 FLAGS (\\Seen $Junk) BODY[HEADER.FIELDS (DATE)]<0> \0 X NIL Y \"a\\\"b\")".utf8)[...], [[1, 2]])
		let items = values[2].items
		XCTAssertEqual(items[3].items.compactMap(\.text), ["\\Seen", "$Junk"])
		XCTAssertEqual(items[4].text, "BODY[HEADER.FIELDS (DATE)]<0>")
		guard case .string(let bytes) = items[5] else { return XCTFail() }
		XCTAssertEqual(bytes, [1, 2])
		XCTAssertNil(items[7].text)
		XCTAssertEqual(items[9].text, "a\"b")
	}

	func testFolderNames() {
		XCTAssertEqual(FolderName.decode("[Gmail]/Wys&AUI-ane"), "[Gmail]/Wysłane")
		for name in ["Wysłane", "A&B", "日本語", "🙂 x", "zażółć/gęślą"] { XCTAssertEqual(FolderName.decode(FolderName.encode(name)), name) }
		XCTAssertEqual(FolderName.encode("Wysłane"), "Wys&AUI-ane")
		XCTAssertEqual(FolderName.encode("A&B"), "A&-B")
	}

	func testRolesAndRanges() {
		XCTAssertEqual(MailSync.role("INBOX", []), "inbox")
		XCTAssertEqual(MailSync.role("[Gmail]/Wys&AUI-ane", []), "sent")
		XCTAssertEqual(MailSync.role("INBOX.Trash", []), "trash")
		XCTAssertNil(MailSync.role("Projects", []))
		XCTAssertNil(MailSync.newestRange(0, skip: 0, count: 50))
		XCTAssertEqual(MailSync.newestRange(30, skip: 0, count: 50), 1...30)
		XCTAssertEqual(MailSync.newestRange(20000, skip: 50, count: 50), 19901...19950)
		XCTAssertEqual(MailSync.newestRange(60, skip: 50, count: 50), 1...10)
		XCTAssertNil(MailSync.newestRange(50, skip: 50, count: 50))
	}

	func testIDs() {
		let id = MailID.message(MailID.mailbox("INBOX.Work: 2025"), 42)
		XCTAssertEqual(MailID.split(id)?.mailbox, "m/INBOX.Work: 2025")
		XCTAssertEqual(MailID.split(id)?.uid, 42)
		XCTAssertNil(MailID.split("nonsense"))
		XCTAssertEqual(MailCore.safeName("../../etc/passwd"), "_.._etc_passwd")
		XCTAssertEqual(MailCore.safeName(String(repeating: "ą", count: 300) + ".pdf").suffix(5), "ą.pdf")
	}

	func testOAuth() throws {
		XCTAssertEqual(OAuth.challenge("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"), "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
		XCTAssertEqual(try OAuth.code(from: "msauth.x://auth?code=abc&state=s", state: "s"), "abc")
		XCTAssertThrowsError(try OAuth.code(from: "msauth.x://auth?code=abc&state=other", state: "s"))
		XCTAssertThrowsError(try OAuth.code(from: "msauth.x://auth?error=access_denied&state=s", state: "s"))
		// As earlier releases left it in the Keychain.
		let stored = #"{"provider":"Microsoft","client_id":"c","access_token":"a","refresh_token":"r","expires_at":100,"token_url":"https://x"}"#
		let secret = try XCTUnwrap(JSON.decode(OAuthSecret.self, stored))
		XCTAssertFalse(secret.isFresh(at: 0 - 20 + 1))
		XCTAssertTrue(secret.isFresh(at: -21))
	}
}
