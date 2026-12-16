#!/usr/bin/env bash
# Veil installer, served from the public GitHub repo:
#
#   curl -fsSL https://raw.githubusercontent.com/MahilKuvadiya/Veil/main/install.sh | bash
#
# Install and add a key in one go (the line `veil create` prints):
#
#   curl -fsSL https://raw.githubusercontent.com/MahilKuvadiya/Veil/main/install.sh | bash -s -- --join veil1.…
#
# Downloads Veil.zip from the repo's GitHub Releases, checks its SHA-256 and
# its signing certificate, installs
# Veil.app and the `veil` command. Contains no secrets.
#
# Options (after `bash -s --`):
#   --join <code>    add the key from this invite code (no prompt)
#   --update         update in place: keep settings, don't ask for an invite code
#   --skip-join      don't ask for an invite code
#   --no-autostart   don't start Veil at login
#   --zip <path>     install from a local Veil.zip instead of downloading
# Environment: VEIL_REPO (owner/repo with the releases), VEIL_VERSION (latest or vX.Y.Z).
set -euo pipefail

REPO="${VEIL_REPO:-MahilKuvadiya/Veil}"
VERSION_SEL="${VEIL_VERSION:-latest}"
if [[ "$VERSION_SEL" == "latest" ]]; then
  DOWNLOADS="https://github.com/$REPO/releases/latest/download"
else
  DOWNLOADS="https://github.com/$REPO/releases/download/$VERSION_SEL"
fi
# Releases are signed with this certificate. A Veil.app signed by anything
# else is refused, so a tampered download can't be installed.
CERT_SHA1="c1f31d05a56be030e8e11c8ebed44d7afaa521ad"

UPDATE=0 SKIP_JOIN=0 AUTOSTART=1 LOCAL_ZIP="" JOIN_CODE=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --join) JOIN_CODE="${2:?--join needs an invite code}"; shift ;;
    --update) UPDATE=1 ;;
    --skip-join) SKIP_JOIN=1 ;;
    --no-autostart) AUTOSTART=0 ;;
    --zip) LOCAL_ZIP="${2:?--zip needs a path}"; shift ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
  shift
done

bold=$'\033[1m' dim=$'\033[2m' green=$'\033[32m' red=$'\033[31m' reset=$'\033[0m'
step() { printf '\n%s==>%s %s\n' "$bold" "$reset" "$*"; }
ok()   { printf '  %s✓%s %s\n' "$green" "$reset" "$*"; }
fail() { printf '  %s✗ %s%s\n' "$red" "$*" "$reset" >&2; exit 1; }
# Prompts read from the terminal, since this script itself arrives on stdin.
have_tty() { [[ -r /dev/tty && -w /dev/tty ]] && { : </dev/tty; } 2>/dev/null; }

# ---------------------------------------------------------------- checks
[[ "$(uname -s)" == "Darwin" ]] || fail "Veil runs on macOS only."
MACOS_MAJOR="$(sw_vers -productVersion | cut -d. -f1)"
(( MACOS_MAJOR >= 14 )) || fail "Veil needs macOS 14 or later (this Mac has $(sw_vers -productVersion))."

printf '%sVeil%s: encrypted Slack messages for macOS\n' "$bold" "$reset"

# ---------------------------------------------------------------- download
step "Downloading Veil"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
if [[ -n "$LOCAL_ZIP" ]]; then
  cp "$LOCAL_ZIP" "$WORK/Veil.zip"
  ok "Using $LOCAL_ZIP"
else
  curl -fsSL --retry 3 -o "$WORK/Veil.zip" "$DOWNLOADS/Veil.zip" \
    || fail "Couldn't download $DOWNLOADS/Veil.zip"
  curl -fsSL --retry 3 -o "$WORK/SHA256SUMS" "$DOWNLOADS/SHA256SUMS" \
    || fail "Couldn't download the checksum file"
  # Check the checksum before doing anything with the file.
  expected="$(awk '$2 == "Veil.zip" || $2 == "*Veil.zip" {print $1}' "$WORK/SHA256SUMS" | head -n1)"
  actual="$(shasum -a 256 "$WORK/Veil.zip" | awk '{print $1}')"
  [[ -n "$expected" && "$actual" == "$expected" ]] || fail "Checksum mismatch. Not installing."
  ok "Downloaded ($VERSION_SEL), checksum verified"
fi
ditto -x -k "$WORK/Veil.zip" "$WORK/unzipped"
NEW_APP="$WORK/unzipped/Veil.app"
[[ -d "$NEW_APP" ]] || fail "The download doesn't contain Veil.app."

# Verify against our own requirement (not the one the app carries), so only
# an app signed by the release certificate passes.
codesign --verify --strict -R="certificate leaf = H\"$CERT_SHA1\"" "$NEW_APP" 2>/dev/null \
  || fail "Veil.app isn't signed by the Veil release certificate, or was modified. Not installing it."
ok "Signature verified"

# ---------------------------------------------------------------- install the app
step "Installing Veil.app"
if [[ -w /Applications ]]; then APP_DIR="/Applications"; else APP_DIR="$HOME/Applications"; mkdir -p "$APP_DIR"; fi
APP="$APP_DIR/Veil.app"

# Quit a running copy first (it's replaced below). Match the app by its path,
# so a `veil` command that is running this installer isn't caught too.
APP_PROCESS='/Veil\.app/Contents/MacOS/Veil$'
if pgrep -f "$APP_PROCESS" >/dev/null; then
  pkill -TERM -f "$APP_PROCESS" 2>/dev/null || true
  for _ in $(seq 1 30); do pgrep -f "$APP_PROCESS" >/dev/null || break; sleep 0.2; done
  if pgrep -f "$APP_PROCESS" >/dev/null; then pkill -KILL -f "$APP_PROCESS" 2>/dev/null || true; fi
fi
rm -rf "$APP"
ditto "$NEW_APP" "$APP"
xattr -dr com.apple.quarantine "$APP" 2>/dev/null || true
VERSION="$(defaults read "$APP/Contents/Info" CFBundleShortVersionString 2>/dev/null || echo "?")"
ok "Veil $VERSION installed in $APP_DIR"

# ---------------------------------------------------------------- the `veil` command
step "Installing the veil command"
BIN_DIR=""
for dir in /usr/local/bin /opt/homebrew/bin; do
  if [[ -d "$dir" && -w "$dir" ]]; then BIN_DIR="$dir"; break; fi
done
if [[ -z "$BIN_DIR" ]]; then
  BIN_DIR="$HOME/.local/bin"
  mkdir -p "$BIN_DIR"
  case ":$PATH:" in
    *":$BIN_DIR:"*) ;;
    *)
      for rc in "$HOME/.zprofile" "$HOME/.bash_profile"; do
        if [[ "$rc" == *zprofile || -f "$rc" ]] && ! grep -qs '.local/bin' "$rc"; then
          printf '\n# Added by the Veil installer\nexport PATH="$HOME/.local/bin:$PATH"\n' >> "$rc"
        fi
      done
      NEW_PATH_NOTE=1
      ;;
  esac
fi
# A small script rather than a symlink: the binary must run from inside
# Veil.app so it shares the app's settings and Keychain access.
cat > "$BIN_DIR/veil" <<EOF
#!/bin/sh
# Installed by Veil. Runs the command built into Veil.app.
exec "$APP/Contents/MacOS/Veil" "\$@"
EOF
chmod +x "$BIN_DIR/veil"
VEIL="$BIN_DIR/veil"
ok "veil is in $BIN_DIR"

# ---------------------------------------------------------------- start at login, start now
if [[ "$UPDATE" == 1 ]]; then
  # Keep the user's choice; rewrite the login item so it points at this copy.
  if [[ "$("$VEIL" config get autostart)" == "on" ]]; then "$VEIL" config set autostart on >/dev/null; fi
elif [[ "$AUTOSTART" == 1 ]]; then
  "$VEIL" config set autostart on >/dev/null
  ok "Veil will start when you log in"
else
  "$VEIL" config set autostart off >/dev/null
fi

step "Starting Veil"
# Forget the last run's permission status; the new app reports it afresh.
defaults delete app.veil.mac status.accessibilityGranted >/dev/null 2>&1 || true
"$VEIL" start >/dev/null
ok "Running in the background (no window, no menu bar icon)"

# ---------------------------------------------------------------- Accessibility permission
accessibility_on() { [[ "$(defaults read app.veil.mac status.accessibilityGranted 2>/dev/null)" == "1" ]]; }
# The app reports its permission within a second or two of starting; give it
# up to 8 s before asking, so an update doesn't ask for access that's already on.
for _ in $(seq 1 40); do
  accessibility_on && break
  sleep 0.2
done
if ! accessibility_on; then
  step "Allow Veil to read Slack"
  "$VEIL" permissions >/dev/null
  echo "  System Settings is open at Privacy & Security › Accessibility."
  echo "  Turn on ${bold}Veil${reset}. (Not listed? Click + and choose $APP)"
  if have_tty; then
    echo "  ${dim}Waiting for it… press Return to skip and do it later.${reset}"
    while ! accessibility_on; do
      if read -r -s -t 1 _ </dev/tty 2>/dev/null; then echo "  Skipped. Later, run: veil permissions"; break; fi
    done
    accessibility_on && ok "Accessibility access is on"
  fi
else
  ok "Accessibility access is on"
fi

# ---------------------------------------------------------------- add a key
if [[ -n "$JOIN_CODE" ]]; then
  step "Adding the key"
  printf '%s' "$JOIN_CODE" | "$VEIL" join - | sed 's/^/  /' || echo "  Try again later with: veil join"
  unset JOIN_CODE
elif [[ "$UPDATE" == 0 && "$SKIP_JOIN" == 0 ]] && have_tty; then
  step "Add a key"
  echo "  Paste the invite code a teammate gave you (it starts with veil1.)."
  printf '  Invite code (hidden, Return to skip): '
  read -r -s CODE </dev/tty || CODE=""
  echo
  if [[ -n "$CODE" ]]; then
    printf '%s' "$CODE" | "$VEIL" join - | sed 's/^/  /' || echo "  Try again later with: veil join"
  else
    echo "  Skipped. Later, run: veil join   (or make your own key: veil create <name>)"
  fi
  unset CODE
fi

# ---------------------------------------------------------------- done
COMPOSE="$("$VEIL" config get compose-hotkey)"
PEEK="$("$VEIL" config get peek-hotkey)"
step "Done"
echo "  Write an encrypted message in Slack:   $COMPOSE"
echo "  Hold to see the original text:         $PEEK"
echo "  Check that everything works:           veil doctor"
echo "  All commands:                          veil help"
if [[ "${NEW_PATH_NOTE:-0}" == 1 ]]; then
  echo
  echo "  Open a new Terminal window (or run: export PATH=\"\$HOME/.local/bin:\$PATH\") to use veil."
fi
