#!/usr/bin/env bash
# Builds build/Veil.app from the Swift package.
#
#   scripts/build-app.sh                 # release build, ad-hoc signed
#   SIGN_IDENTITY="Veil Dev" scripts/build-app.sh
#   SIGN_IDENTITY="Developer ID Application: …" scripts/build-app.sh
#
# Tip: with ad-hoc signing ("-") macOS treats every rebuild as a new app and
# forgets the Accessibility permission. Sign with a stable identity (even a
# self-signed one, see README) to keep it across rebuilds.
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${CONFIG:-release}"
BUNDLE_ID="${BUNDLE_ID:-app.veil.mac}"
VERSION="${VERSION:-0.1.0}"
BUILD="${BUILD:-$(date +%Y%m%d%H%M)}"
# Default to the local "Veil Dev" certificate when it exists, so macOS keeps the
# Accessibility permission across rebuilds; otherwise sign ad-hoc.
if [[ -z "${SIGN_IDENTITY:-}" ]]; then
    if security find-certificate -c "Veil Dev" >/dev/null 2>&1; then SIGN_IDENTITY="Veil Dev"; else SIGN_IDENTITY="-"; fi
fi

swift build -c "$CONFIG"
BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"

APP="build/Veil.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/Veil" "$APP/Contents/MacOS/Veil"
sed -e "s/__BUNDLE_ID__/$BUNDLE_ID/" -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD/" \
    Resources/Info.plist > "$APP/Contents/Info.plist"

SIGN_ARGS=(--force --sign "$SIGN_IDENTITY")
# Hardened runtime and a secure timestamp are what notarization needs; they
# only apply to a real Developer ID certificate.
if [[ "$SIGN_IDENTITY" == Developer\ ID* ]]; then
    SIGN_ARGS+=(--options runtime --timestamp)
fi
codesign "${SIGN_ARGS[@]}" "$APP"
codesign --verify --verbose=2 "$APP"

echo
echo "Built $APP (bundle id $BUNDLE_ID, signed with '$SIGN_IDENTITY')"
echo "Run it with: open $APP"
