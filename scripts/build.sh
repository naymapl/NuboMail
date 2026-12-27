#!/usr/bin/env bash
# Builds NuboMail from source; Xcode is all it needs. The mail engine is the Swift package in NuboCore.
# The Release build carries no debug symbols: Xcode strips them into a separate .dSYM, which stays in
# build/DerivedData for reading crash reports.
# The finished app lands in build/NuboMail.app, signed with the "NuboMail Signing" certificate when the
# Keychain has it (ad-hoc otherwise). Releases need that certificate: the updater accepts no other.
#
# --local builds for this Mac only, into build/lokalna/, signed with the Apple Development certificate
# from Xcode. macOS then lets every later version read the stored passwords without asking. Never publish
# that one: its signature holds the e-mail address of the Apple account.
set -euo pipefail
cd "$(dirname "$0")/.."

# Without this variable the client id set in the project is used.
OAUTH=()
if [ -n "${MAILFLARE_OAUTH_MICROSOFT_CLIENT_ID:-}" ]; then
	OAUTH=("MAILFLARE_OAUTH_MICROSOFT_CLIENT_ID=$MAILFLARE_OAUTH_MICROSOFT_CLIENT_ID")
fi

xcodebuild -project Mailflare.xcodeproj -scheme Mailflare -configuration Release \
	-derivedDataPath build/DerivedData CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= CODE_SIGN_STYLE=Manual \
	ARCHS="$(uname -m)" ${OAUTH[@]+"${OAUTH[@]}"} build

if [ "${1:-}" = "--local" ]; then
	APP=build/lokalna/NuboMail.app
	IDENTITY=$(security find-identity -v -p codesigning | awk '/"Apple Development: /{print $2; exit}')
	if [ -z "$IDENTITY" ]; then echo "Brak ważnego certyfikatu Apple Development (Xcode → Settings → Accounts → Manage Certificates)."; exit 1; fi
else
	APP=build/NuboMail.app
	IDENTITY="NuboMail Signing"
	security find-certificate -c "$IDENTITY" >/dev/null 2>&1 || IDENTITY="-"
fi
rm -rf "$APP"
mkdir -p "$(dirname "$APP")"
ditto build/DerivedData/Build/Products/Release/NuboMail.app "$APP"
codesign --force --deep -s "$IDENTITY" "$APP"
codesign --verify --deep --strict "$APP"
echo "Gotowe: $APP ($(du -sh "$APP" | cut -f1 | tr -d ' '))"
