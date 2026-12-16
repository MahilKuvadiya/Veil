#!/usr/bin/env bash
# Builds a release and (with --publish) creates a GitHub Release, which the
# one-line installer downloads from:
#
#   install.sh                       on the repo's main branch (raw.githubusercontent.com)
#   release v<X.Y.Z> assets:         Veil.zip, SHA256SUMS, VERSION
#   …/releases/latest/download/…     always the newest release
#
#   scripts/release.sh 0.2.0             build and check into dist/
#   scripts/release.sh 0.2.0 --publish   also create the GitHub Release
#
# Publishing uses the gh account MahilKuvadiya explicitly; the active gh
# account is not switched. See docs/RELEASING.md.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${1:?usage: scripts/release.sh <version> [--publish]}"
PUBLISH="${2:-}"
REPO="${VEIL_REPO:-MahilKuvadiya/Veil}"
GH_USER="${VEIL_GH_USER:-MahilKuvadiya}"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Version must look like 1.2.3" >&2; exit 1; }
security find-certificate -c "Veil Dev" >/dev/null 2>&1 \
  || { echo "The 'Veil Dev' signing certificate isn't in your Keychain. See docs/RELEASING.md." >&2; exit 1; }

swift test
UNIVERSAL=1 VERSION="$VERSION" SIGN_IDENTITY="Veil Dev" scripts/build-app.sh

ARCHS="$(lipo -archs build/Veil.app/Contents/MacOS/Veil)"
[[ "$ARCHS" == *arm64* && "$ARCHS" == *x86_64* ]] || { echo "Expected a universal binary, got: $ARCHS" >&2; exit 1; }
CERT_SHA1="$(sed -n 's/^CERT_SHA1="\(.*\)"/\1/p' install.sh)"
codesign --verify --strict -R="certificate leaf = H\"$CERT_SHA1\"" build/Veil.app \
  || { echo "build/Veil.app isn't signed with the certificate install.sh expects ($CERT_SHA1)." >&2; exit 1; }

rm -rf dist && mkdir -p dist
ditto -c -k --keepParent build/Veil.app dist/Veil.zip
(cd dist && shasum -a 256 Veil.zip > SHA256SUMS)
printf '%s' "$VERSION" > dist/VERSION
echo
echo "dist/Veil.zip  ($ARCHS, $(du -h dist/Veil.zip | cut -f1))"
cat dist/SHA256SUMS

if [[ "$PUBLISH" != "--publish" ]]; then
  echo "Not published. Test it:  bash install.sh --zip dist/Veil.zip"
  echo "Then publish:            scripts/release.sh $VERSION --publish"
  exit 0
fi

export GH_TOKEN
GH_TOKEN="$(gh auth token --user "$GH_USER")"

# The installer is served from main, so main must have this install.sh.
REMOTE_INSTALLER="$(curl -fsSL "https://raw.githubusercontent.com/$REPO/main/install.sh" 2>/dev/null || true)"
if [[ "$REMOTE_INSTALLER" != "$(cat install.sh)" ]]; then
  echo "install.sh on $REPO main differs from this one. Push main first, then publish." >&2
  exit 1
fi

PUBLISHED="$(curl -fsSL "https://github.com/$REPO/releases/latest/download/VERSION" 2>/dev/null || true)"
if [[ -n "$PUBLISHED" ]] && [[ "$PUBLISHED" == "$VERSION" || "$(printf '%s\n%s\n' "$PUBLISHED" "$VERSION" | sort -V | tail -1)" != "$VERSION" ]]; then
  echo "Version $VERSION isn't newer than the published $PUBLISHED." >&2
  exit 1
fi

gh release create "v$VERSION" dist/Veil.zip dist/SHA256SUMS dist/VERSION \
  --repo "$REPO" --title "Veil $VERSION" --latest \
  --notes "Install or update:

\`\`\`bash
curl -fsSL https://raw.githubusercontent.com/$REPO/main/install.sh | bash
\`\`\`"

echo
echo "Published $VERSION. Check:"
echo "  curl -fsSL https://github.com/$REPO/releases/latest/download/VERSION"
