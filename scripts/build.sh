#!/usr/bin/env bash
# Builds NuboMail from source: first the Rust mail engine in ../mailflare-core, then the app.
# The finished, locally (ad-hoc) signed app lands in build/NuboMail.app.
set -euo pipefail
cd "$(dirname "$0")/.."

CORE=../mailflare-core
if [ ! -d "$CORE" ]; then
	echo "Brak ../mailflare-core. Sklonuj https://github.com/hieunc229/mailflare-core obok tego folderu." >&2
	exit 1
fi
(cd "$CORE" && scripts/build-ios.sh --macos)

xcodebuild -project Mailflare.xcodeproj -scheme Mailflare -configuration Release \
	-derivedDataPath build/DerivedData CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= CODE_SIGN_STYLE=Manual \
	MAILFLARE_OAUTH_MICROSOFT_CLIENT_ID="${MAILFLARE_OAUTH_MICROSOFT_CLIENT_ID:-}" build

rm -rf build/NuboMail.app
ditto build/DerivedData/Build/Products/Release/NuboMail.app build/NuboMail.app
codesign --force --deep -s - build/NuboMail.app
echo "Gotowe: build/NuboMail.app"
