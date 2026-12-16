#!/usr/bin/env bash
# Builds a release and (with --publish) uploads it to the public bucket that
# the one-line installer reads:
#
#   gs://$BUCKET/install.sh            the installer   (curl … | bash)
#   gs://$BUCKET/VERSION               the latest version number
#   gs://$BUCKET/latest/Veil.zip       the latest build
#   gs://$BUCKET/latest/SHA256SUMS
#   gs://$BUCKET/v<X.Y.Z>/…            every version, kept for rollback
#
#   scripts/release.sh 0.2.0             build and check into dist/
#   scripts/release.sh 0.2.0 --publish   also upload (needs gcloud with write access)
#
# Veil.app is universal (Apple Silicon + Intel) and signed with the "Veil Dev"
# certificate pinned in install.sh. See docs/RELEASING.md.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${1:?usage: scripts/release.sh <version> [--publish]}"
PUBLISH="${2:-}"
BUCKET="${VEIL_BUCKET:-veil-dist}"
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

PUBLISHED="$(curl -fsS "https://storage.googleapis.com/$BUCKET/VERSION" 2>/dev/null || true)"
if [[ -n "$PUBLISHED" && "$(printf '%s\n%s\n' "$PUBLISHED" "$VERSION" | sort -V | tail -1)" != "$VERSION" || "$PUBLISHED" == "$VERSION" ]]; then
  echo "Version $VERSION isn't newer than the published $PUBLISHED." >&2
  exit 1
fi

SHORT="public, max-age=60"
gcloud storage cp dist/Veil.zip dist/SHA256SUMS "gs://$BUCKET/v$VERSION/"
gcloud storage cp dist/Veil.zip dist/SHA256SUMS "gs://$BUCKET/latest/" --cache-control="$SHORT"
gcloud storage cp install.sh "gs://$BUCKET/install.sh" --cache-control="$SHORT"
gcloud storage cp dist/VERSION "gs://$BUCKET/VERSION" --cache-control="$SHORT"

echo
echo "Published $VERSION. Check:"
echo "  curl -s https://storage.googleapis.com/$BUCKET/VERSION"
echo "  curl -fsSL https://storage.googleapis.com/$BUCKET/install.sh | bash"
