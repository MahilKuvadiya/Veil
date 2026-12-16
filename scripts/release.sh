#!/usr/bin/env bash
# Builds a release: universal (Apple Silicon + Intel) Veil.app signed with the
# "Veil Dev" certificate, zipped as build/Veil.zip, which install.sh downloads.
#
#   scripts/release.sh 0.2.0             build and check only
#   scripts/release.sh 0.2.0 --publish   also create GitHub release v0.2.0
#
# Publishing uses the gh account MahilKuvadiya explicitly; the active gh
# account is not switched. See docs/RELEASING.md.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${1:?usage: scripts/release.sh <version> [--publish]}"
PUBLISH="${2:-}"
REPO="MahilKuvadiya/Veil"
GH_USER="MahilKuvadiya"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

security find-certificate -c "Veil Dev" >/dev/null 2>&1 \
  || { echo "The 'Veil Dev' signing certificate isn't in your Keychain. See docs/RELEASING.md." >&2; exit 1; }

swift test
UNIVERSAL=1 VERSION="$VERSION" SIGN_IDENTITY="Veil Dev" scripts/build-app.sh

ARCHS="$(lipo -archs build/Veil.app/Contents/MacOS/Veil)"
[[ "$ARCHS" == *arm64* && "$ARCHS" == *x86_64* ]] || { echo "Expected a universal binary, got: $ARCHS" >&2; exit 1; }

CERT_SHA1="$(sed -n 's/^CERT_SHA1="\(.*\)"/\1/p' install.sh)"
codesign --verify --strict -R="certificate leaf = H\"$CERT_SHA1\"" build/Veil.app \
  || { echo "build/Veil.app isn't signed with the certificate install.sh expects ($CERT_SHA1)." >&2; exit 1; }

rm -f build/Veil.zip
ditto -c -k --keepParent build/Veil.app build/Veil.zip
echo
echo "build/Veil.zip  ($ARCHS, $(du -h build/Veil.zip | cut -f1))"
shasum -a 256 build/Veil.zip

if [[ "$PUBLISH" == "--publish" ]]; then
  GH_TOKEN="$(gh auth token --user "$GH_USER")" gh release create "v$VERSION" build/Veil.zip \
    --repo "$REPO" --title "Veil $VERSION" \
    --notes "Install or update: \`curl -fsSL https://raw.githubusercontent.com/$REPO/main/install.sh | bash\`"
  echo "Published v$VERSION."
else
  echo "Not published. To publish: scripts/release.sh $VERSION --publish"
fi
