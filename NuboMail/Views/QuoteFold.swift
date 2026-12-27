import WebKit

/// Folds the quoted earlier message at the end of a reply ("On … wrote:" and what follows) behind a
/// "•••" button, as Gmail and Apple Mail do in threads, where that message is shown on its own already.
/// The page's own JavaScript stays off: the script runs in the app's world, and the button is a link
/// whose navigation the web view's delegate turns into a toggle.
enum QuoteFold {
	static let scheme = "nubomail-fold"
	/// The message the script sends after a toggle, so the web view is measured again.
	static let handlerName = "nuboFold"

	static let style = """
	html.nubo-folded .nubo-q{display:none}
	a.nubo-fold{display:inline-block;margin:10px 0 2px;padding:1px 11px;border-radius:7px;background:rgba(128,128,128,.24);border:1px solid rgba(128,128,128,.3);\
	color:inherit!important;text-decoration:none;font:700 12px/17px -apple-system,system-ui;letter-spacing:1px;opacity:.8}
	a.nubo-fold:hover{opacity:1}
	"""

	static let toggleScript = "document.documentElement.classList.toggle('nubo-folded')"

	static let userScript = WKUserScript(source: script, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient)

	/// The first top-level quote is folded with everything after it, unless the reply's own text goes
	/// on after it (answers written between the quoted lines) or there is nothing before it (a forward).
	private static let script = #"""
	(() => {
		const root = document.documentElement;
		if (root.dataset.fold !== '1') return;
		const c = document.getElementById('c');
		if (!c) return;
		const sel = '.gmail_quote, .gmail_quote_container, .nubomail-quote, .mailflare-quote, blockquote[type="cite"], .yahoo_quoted, .protonmail_quote, #divRplyFwdMsg, #appendonsend, #mail-editor-reference-message-container, .moz-cite-prefix';
		const q = Array.from(c.querySelectorAll(sel)).find(e => !e.parentElement || !e.parentElement.closest(sel));
		if (!q) return;
		const text = (start, end) => {
			const r = document.createRange();
			if (start) r.setStartAfter(start); else r.setStart(c, 0);
			if (end) r.setEndBefore(end); else r.setEnd(c, c.childNodes.length);
			return r.toString().replace(/\s+/g, '');
		};
		if (!text(null, q)) return;
		// The quote's following siblings go with it; the reply's text after its parent means an inline answer.
		if (q.parentNode !== c && text(q.parentNode, null)) return;
		const wrap = document.createElement('div');
		wrap.className = 'nubo-q';
		q.parentNode.insertBefore(wrap, q);
		let n = q;
		while (n) { const next = n.nextSibling; wrap.appendChild(n); n = next; }
		const a = document.createElement('a');
		a.href = 'nubomail-fold:toggle';
		a.className = 'nubo-fold';
		a.textContent = '•••';
		a.addEventListener('click', e => {
			e.preventDefault();
			root.classList.toggle('nubo-folded');
			window.webkit.messageHandlers.nuboFold.postMessage(1);
		});
		wrap.parentNode.insertBefore(a, wrap);
		root.classList.add('nubo-folded');
	})();
	"""#
}
