<p align="center">
  <img src="docs/icon.png" width="128" alt="Ikona NuboMail">
</p>

<h1 align="center">NuboMail</h1>

<p align="center">
  <b>Szybki, natywny klient poczty dla macOS – po polsku.</b><br>
  Gmail, Outlook, iCloud i dowolny serwer IMAP w jednym oknie. Bez AI, bez abonamentu i bez zbędnego balastu.
</p>

<p align="center">
  <a href="https://github.com/naymapl/NuboMail/releases/latest"><img src="https://img.shields.io/github/v/release/naymapl/NuboMail?label=wersja&color=1a84ff" alt="Najnowsza wersja"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-000000?logo=apple&logoColor=white" alt="macOS 14+">
  <img src="https://img.shields.io/badge/Apple%20Silicon-M1%2B-555555" alt="Apple Silicon">
  <img src="https://img.shields.io/badge/Swift-SwiftUI-F05138?logo=swift&logoColor=white" alt="Swift i SwiftUI">
  <img src="https://img.shields.io/badge/j%C4%99zyk-PL%20%7C%20EN-38bdf8" alt="Polski i angielski">
  <img src="https://img.shields.io/badge/licencja-AGPL--3.0-blue" alt="Licencja AGPL-3.0">
</p>

<p align="center">
  <a href="https://github.com/naymapl/NuboMail/releases/latest"><b>⬇︎ Pobierz NuboMail dla macOS</b></a>
  &nbsp;·&nbsp;
  <a href="#instalacja">Instalacja</a>
  &nbsp;·&nbsp;
  <a href="#skróty-klawiszowe">Skróty</a>
  &nbsp;·&nbsp;
  <a href="#english">English</a>
</p>

<br>

![NuboMail – wspólna skrzynka dwóch kont i otwarta wiadomość z załącznikami](docs/screenshot.png)

## Dlaczego NuboMail?

**NuboMail** to program pocztowy bazujący na aplikacji [Mailflare for macOS](https://github.com/hieunc229/mailflare-macos) autorstwa Hieu Nguyena. Został przetłumaczony na polski, rozbudowany o nowe funkcje i odchudzony z dodatków, których nie potrzebujesz. Udostępniamy go na tej samej licencji AGPL-3.0.

- **Natywny i szybki.** Interfejs w SwiftUI, a pod spodem własny silnik pocztowy napisany w Swifcie. Cała aplikacja zajmuje około 5 MB. Poczta jest zapisywana na Twoim Macu, więc otwiera się od razu i działa też bez internetu.
- **Po polsku.** Cały interfejs jest przetłumaczony, z poprawną odmianą liczebników. Język (polski albo angielski) zmienisz w ustawieniach.
- **Bez AI i bez śledzenia.** NuboMail nie ma asystenta AI, telemetrii ani licencji Pro. Łączy się tylko z Twoimi serwerami poczty, z GitHubem raz dziennie po informację o nowej wersji i, jeśli chcesz, z usługami zdjęć nadawców.
- **Wiele kont w jednym miejscu.** Gmail, Outlook, iCloud, Yahoo i dowolne IMAP/SMTP, osobno albo we wspólnej skrzynce.

## Funkcje

### 📬 Konta i skrzynki

- Gotowa konfiguracja dla **Gmaila, Outlooka, iCloud i Yahoo** albo dowolny inny serwer IMAP/SMTP.
- **Wspólna skrzynka** dla wszystkich kont albo osobna skrzynka dla każdego adresu.
- Skrzynka odbiorcza, wersje robocze, wysłane, oznaczone gwiazdką, archiwum, spam, kosz i własne foldery lub etykiety Gmaila.
- **Nowa poczta od razu** (IMAP IDLE) albo sprawdzanie w wybranym odstępie czasu. <kbd>⌘</kbd> <kbd>R</kbd> sprawdza pocztę na żądanie.
- **Praca offline:** czytasz pocztę bez internetu, a Twoje działania zostaną wysłane po połączeniu.

### 📎 Załączniki

- Załączniki wyświetlane **nad treścią wiadomości**, z ikonami typów plików.
- Działają jak w Finderze: kliknięcie zaznacza plik, **spacja** otwiera **Quick Look**, dwuklik otwiera plik.
- **„Zapisz załącznik”** i **„Zapisz wszystkie”** jednym kliknięciem.
- Przy pisaniu: przeciągnij lub wklej pliki i zrzuty ekranu. Obrazek przytniesz, dodasz na nim tekst i strzałki albo zamażesz prywatne dane.

### ✍️ Pisanie

- Tekst sformatowany, DW i UDW, wersje robocze, odpowiedz, odpowiedz wszystkim, przekaż dalej, cofnij i ponów.
- **Szybka odpowiedź** prosto spod wiadomości.
- **Podpisy w HTML** z podglądem na żywo, obok zwykłych podpisów tekstowych. Osobny podpis dla każdego konta.

### 🗂️ Porządkowanie i szukanie

- Archiwizuj, usuwaj (<kbd>⌘</kbd> <kbd>⌫</kbd>), oznaczaj jako spam, flaguj i przenoś do folderów.
- **Przeciągnij i upuść:** przeciągnij wiadomość (albo kilka zaznaczonych) z listy na Skrzynkę odbiorczą, Archiwum, Spam, Kosz lub własny folder na pasku bocznym.
- **Dźwięk usuwania** jak w Finderze – do wyboru dźwięk kosza Findera lub Docka, albo wyłączony.
- **„Przenieś do skrzynki odbiorczej”** w koszu, spamie i archiwum.
- **Wypisz się** z newslettera jednym kliknięciem.
- **Wyszukiwanie** po nadawcach, tematach i treści wiadomości zapisanych na Macu, a starszej poczty także na serwerze. Filtr nieprzeczytanych i oznaczonych.
- Wątki Gmaila bez zdublowanych wiadomości.

### 🎨 Wygląd

- **Wątki jako drzewko:** wszystkie wiadomości rozmowy od razu rozwinięte, odpowiedzi wcięte pod wiadomością, na którą odpowiadają. Twoje odpowiedzi wyróżnione niebieskim paskiem, a powtórzony cytat schowany pod „•••”.
- Wiadomości jako białe karty na szarym tle.
- **Awatary nadawców:** Gravatar, a jeśli go nie ma – logo firmy z jej strony internetowej.
- Tryb jasny i **ciemny**, z dopasowaniem kolorów wiadomości, które nie mają własnego ciemnego stylu.
- Bezpieczne czytanie: blokada obrazków z internetu i podgląd oryginalnej wiadomości.
- **Powiadomienia** o nowej poczcie i licznik nieprzeczytanych na ikonie w Docku.

![Ustawienia NuboMail – wybór języka, motyw i opcje wiadomości](docs/screenshot-ustawienia.png)

## Skróty klawiszowe

| Skrót | Akcja | | Skrót | Akcja |
|---|---|---|---|---|
| <kbd>⌘</kbd> <kbd>N</kbd> | Nowa wiadomość | | <kbd>⌘</kbd> <kbd>⌫</kbd> | Przenieś do kosza |
| <kbd>⌘</kbd> <kbd>R</kbd> | Sprawdź pocztę | | <kbd>⌃</kbd> <kbd>⌘</kbd> <kbd>A</kbd> | Archiwizuj |
| <kbd>⌥</kbd> <kbd>⌘</kbd> <kbd>R</kbd> | Odpowiedz | | <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>J</kbd> | Przenieś do spamu |
| <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>R</kbd> | Odpowiedz wszystkim | | <kbd>⌥</kbd> <kbd>⌘</kbd> <kbd>F</kbd> | Szukaj |
| <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>F</kbd> | Przekaż dalej | | <kbd>⌃</kbd> <kbd>⌘</kbd> <kbd>S</kbd> | Pokaż / ukryj pasek boczny |
| <kbd>⌘</kbd> <kbd>↩</kbd> | Wyślij | | <kbd>⌘</kbd> <kbd>,</kbd> | Ustawienia |
| <kbd>Spacja</kbd> | Quick Look załącznika | | <kbd>⎋</kbd> | Wróć do skrzynki (z ustawień) |
| <kbd>⌘</kbd> <kbd>A</kbd> | Zaznacz wszystkie wiadomości | | | |

## Instalacja

1. Pobierz **`NuboMail.zip`** z [najnowszego wydania](https://github.com/naymapl/NuboMail/releases/latest) i rozpakuj go.
2. Przenieś **`NuboMail.app`** do folderu **Aplikacje**.
3. Uruchom NuboMail. Aplikacja nie jest notaryzowana przez Apple, więc przy pierwszym uruchomieniu macOS ją zablokuje. Otwórz wtedy **Ustawienia systemowe → Prywatność i ochrona** i kliknij **Otwórz mimo to**.

Możesz też zdjąć blokadę jednym poleceniem w Terminalu:

```bash
xattr -dr com.apple.quarantine /Applications/NuboMail.app
```

**Kolejne wersje** NuboMail zainstaluje sam: gdy pojawi się nowa, na pasku bocznym zobaczysz „Dostępna wersja…” z przyciskiem **Zainstaluj**. Program zamknie się, podmieni i uruchomi ponownie – bez okienka „Otwórz mimo to”.

**Wymagania:** macOS 14 Sonoma lub nowszy, Mac z procesorem Apple (M1 lub nowszy).

## Prywatność i bezpieczeństwo

- Hasła i tokeny kont są przechowywane wyłącznie w **Pęku kluczy macOS**.
- Poczta jest zapisana lokalnie w `~/Library/Application Support/NuboMail`. **Ustawienia → Wersja** pokazują dokładne miejsce.
- Podpisy HTML i zdjęcia kont zostają na Twoim Macu.
- Aplikacja łączy się z Twoimi serwerami poczty. Dla zdjęć nadawców pyta też Gravatar oraz strony nadawców i usługi ikon – możesz wyłączyć awatary w **Ustawieniach → Preferencje**.
- Brak AI, telemetrii i statystyk.
- **Aktualizacje:** raz dziennie NuboMail pyta GitHub (anonimowo) o najnowsze wydanie tego repozytorium. Nowa wersja instaluje się dopiero po Twojej zgodzie i tylko wtedy, gdy ma ten sam podpis co zainstalowana. Sprawdzanie wyłączysz w **Ustawieniach → Wersja**.

## Najczęstsze pytania

**Skąd się wziął NuboMail?**
NuboMail to osobny program, który bazuje na aplikacji [Mailflare for macOS](https://github.com/hieunc229/mailflare-macos) autorstwa Hieu Nguyena i jest udostępniony na tej samej licencji AGPL-3.0. W porównaniu z Mailflare dodaje polski interfejs, podpisy HTML, nowy pasek załączników, awatary nadawców i własną ikonę oraz własny silnik pocztowy w Swifcie zamiast `mailflare-core`. Usuwa funkcje AI, dane logowania MCP i licencję Pro, a aktualizacje pobiera wyłącznie z tego repozytorium na GitHubie, po Twojej zgodzie. Pełna lista zmian jest w [historii commitów](https://github.com/naymapl/NuboMail/commits/main).

**Używałem wcześniej Mailflare PL. Czy muszę dodawać konta od nowa?**
Nie. Przy pierwszym uruchomieniu NuboMail przejmuje ustawienia i pocztę z Mailflare PL. macOS zapyta raz o dostęp do zapisanych haseł – wpisz hasło do Maca i kliknij **Zawsze pozwalaj**.

**Jak dodać konto Gmail?**
Gmail wymaga **hasła do aplikacji** zamiast zwykłego hasła. Utworzysz je na [myaccount.google.com/apppasswords](https://myaccount.google.com/apppasswords) (konto musi mieć włączoną weryfikację dwuetapową).

**Czy NuboMail działa na Macach z procesorem Intel?**
Gotowe wydanie jest przygotowane dla procesorów Apple. Na Macu z Intelem możesz zbudować aplikację ze źródeł.

**Gdzie zgłosić błąd?**
W [zgłoszeniach na GitHubie](https://github.com/naymapl/NuboMail/issues). Link jest też w **Ustawieniach → Pomoc**.

## Budowanie ze źródeł

Wymaga tylko Xcode 16 lub nowszego. Silnik pocztowy jest w tym repozytorium, w folderze `NuboCore/`, i nie korzysta z żadnych zewnętrznych bibliotek.

```bash
git clone https://github.com/naymapl/NuboMail.git
cd NuboMail
./scripts/build.sh
open build/NuboMail.app
```

Skrypt buduje aplikację w wersji release bez symboli debugowania, podpisuje ją lokalnie i zapisuje gotowe `NuboMail.app` w folderze `build/`.

Logowanie do Outlooka przez przeglądarkę (OAuth) korzysta z identyfikatora aplikacji Microsoft zapisanego w projekcie. Własny identyfikator podasz w zmiennej `MAILFLARE_OAUTH_MICROSOFT_CLIENT_ID`.

### Struktura projektu

Kod źródłowy zachował nazwy folderów z oryginalnego projektu (`Mailflare/`, `Mailflare.xcodeproj`).

```
Mailflare/
├── Store/      # stan aplikacji, konta, podpisy, awatary
├── Views/      # interfejs w SwiftUI (lista, czytnik, edytor, ustawienia)
├── Models/     # modele wiadomości i skrzynek
├── Support/    # język, ustawienia, pęk kluczy, OAuth
└── Theme/      # kolory i style
NuboCore/       # silnik poczty: IMAP, SMTP, OAuth, odczyt wiadomości, baza SQLite
```

Testy silnika uruchomisz poleceniem `swift test` w folderze `NuboCore/`. Korzystają z małego serwera testowego w Pythonie i nie łączą się z prawdziwymi kontami.

## Licencja

[GNU AGPL v3](LICENSE), tak jak oryginalny projekt. Oparte na [Mailflare for macOS](https://github.com/hieunc229/mailflare-macos) © Hieu Nguyen.

---

## English

**NuboMail** is a fast, native mail client for macOS on Apple Silicon. It is a separate app built on [Mailflare for macOS](https://github.com/hieunc229/mailflare-macos) by Hieu Nguyen. It supports Gmail, Outlook, iCloud, Yahoo and any other IMAP/SMTP server, with a unified inbox, offline reading, instant new mail, search across everything stored on your Mac, and notifications.

Compared with the original, NuboMail adds a **Polish interface** (switchable to English in Settings), **HTML signatures** with a live preview, an **attachment bar** above the message (Quick Look with Space, Save / Save All), **sender avatars** from Gravatar or the company logo, **threads as an expanded tree** of message cards (quoted text folded under “•••”), **Move to Inbox** from Trash, Junk and Archive, its own icon and its own mail engine written in Swift (the whole app is about 5 MB). It **removes** the AI features, MCP credentials and the Pro license. It checks this repository's GitHub releases once a day and **updates itself only after you agree**, installing a new version only if it carries the same signature; otherwise the app only talks to your mail servers.

[Download the latest release](https://github.com/naymapl/NuboMail/releases/latest). The app is not notarized: on first launch open **System Settings → Privacy & Security → Open Anyway**, or run `xattr -dr com.apple.quarantine /Applications/NuboMail.app`. Requires macOS 14 or later on Apple Silicon. Licensed under the [GNU AGPL v3](LICENSE).
