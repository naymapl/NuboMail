<img src="docs/icon.png" alt="Mailflare" width="128" height="128">

# Mailflare for macOS — wersja PL

> **To jest zmodyfikowana wersja** aplikacji [Mailflare for macOS](https://github.com/hieunc229/mailflare-macos) autorstwa Hieu Nguyena, udostępniona na tej samej licencji AGPL-3.0.
>
> **Zmiany względem oryginału:**
> - Interfejs po polsku, z przełącznikiem języka Polski / English w Ustawieniach.
> - Usunięte: funkcje AI (asystent, AI Writer, podsumowania), dane logowania MCP, automatyczne aktualizacje i licencja Pro.
> - Podpisy w HTML (z podglądem) obok zwykłych tekstowych.
> - Załączniki nad treścią wiadomości, z ikonami typów plików, Quick Look (spacja), „Zapisz załącznik” i „Zapisz wszystkie”.
> - Awatary nadawców: Gravatar, a potem logo domeny.
> - ⌘R sprawdza pocztę, ⌘⌫ przenosi do kosza, „Przenieś do skrzynki odbiorczej” w koszu, spamie i archiwum.
> - Wątki Gmail bez zdublowanych wiadomości, nowa niebieska ikona, drobne poprawki wyglądu.
>
> Rdzeń pocztowy [`mailflare-core`](https://github.com/hieunc229/mailflare-core) jest używany bez zmian. Poniżej oryginalny opis projektu (funkcje AI i aktualizacje zostały usunięte).

A fast Mac mail app for your Mailflare server, Gmail, Outlook, iCloud and more.

![](docs/demo.png)

This is the Mac app for [Mailflare](https://github.com/hieunc229/mailflare), the self-hosted mail platform that runs on Cloudflare. Your mail is saved on your Mac, so it opens fast and works offline.

## Features

- **Made for Mailflare.** Sign in with your password, an app password or a QR code.
- **Other accounts.** Easy setup for Gmail, Outlook, iCloud, Yahoo, Fastmail and more, or enter your own server.
- **Many accounts.** Switch accounts from the sidebar. See one inbox per address, or all together.
- **Works offline.** Read mail without internet. Your actions are sent when you reconnect.
- **Writing.** Rich text, Cc and Bcc, drafts, reply, forward, undo and redo, and templates. Quick reply from under the message.
- **Attachments.** Drop or paste files and screenshots. Preview an image and crop it, add text and arrows, or hide private details before you send.
- **Organize.** Archive, delete, mark as junk, flag, move to folders, and unsubscribe from newsletters.
- **Search.** Search from the title bar across senders, subjects and the text of every message kept on your Mac, and on the server for older mail. Filter by unread or flagged.
- **Fast.** The next message is read ahead before you open it, IMAP accounts get new mail the moment it arrives, and Settings → Storage sets how much of each folder stays on your Mac.
- **Safe reading.** Block remote images, and view the original message.
- **Notifications.** New-mail alerts and an unread count on the Dock icon.
- **Mac style.** Light and dark mode and keyboard shortcuts.

### Keyboard shortcuts

| Shortcut | Action |
| --- | --- |
| `⌘N` | New message |
| `⌘,` | Settings |
| `⌘R` / `⇧⌘R` | Reply / Reply all |
| `⇧⌘F` | Forward |
| `⌘⌥F` | Search |
| `⌘⌫` | Delete |
| `⌘↩` | Send |
| `⎋` | Back to inbox (from Settings) |

## Changelog

Release notes for every version are in [`changelog/`](changelog). Latest: [1.7](changelog/1.7.md).

## Requirements

macOS 15.3 or later.

## Build from source

Install Xcode 16 or later, open `Mailflare.xcodeproj` and run the **Mailflare** scheme. Clone [`mailflare-core`](../mailflare-core) next to this project first.

## Outlook sign-in (OAuth)

Outlook and Microsoft 365 sign in through the system browser (authorization code + PKCE), because Outlook.com no longer accepts passwords over IMAP. Register an app in Microsoft Entra with platform "Mobile and desktop applications", redirect `msauth.xyz.hieunguyen.Mailflare://auth`, supported accounts "personal and organizational", and delegated permissions `IMAP.AccessAsUser.All`, `SMTP.Send` and `offline_access`. Then set the build setting `MAILFLARE_OAUTH_MICROSOFT_CLIENT_ID` to its application (client) id. `MAILFLARE_OAUTH_MICROSOFT_REDIRECT_SCHEME` is optional and defaults to `msauth.<bundle id>`. Debug builds also read both from the environment. Without a client id, Outlook shows the password form. Microsoft 365 tenants may need admin consent and SMTP AUTH enabled for the mailbox.

## Privacy

- Passwords and keys stay in the macOS Keychain.
- Your mail is saved on your Mac. **Settings → About** shows where.
- The app connects to your mail servers and, for sender pictures, to Gravatar and to senders’ websites and favicon services (Google, DuckDuckGo). Sender pictures can be turned off in Settings.

## Help

Found a bug or have an idea? [Create an issue on GitHub](https://github.com/hieunc229/mailflare-macos/issues). It is also in **Settings → Support**.

## Related projects

- [`mailflare`](https://github.com/hieunc229/mailflare): the server
- [`mailflare-core`](../mailflare-core): the shared engine for Mailflare apps

## License

[GNU AGPL v3](LICENSE)
