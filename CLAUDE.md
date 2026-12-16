# Veil: context for Claude sessions

Veil is a macOS background app. Messages written with Veil are posted to Slack as AES-GCM ciphertext (`⟦SV1|<keyID>|<base64>⟧`). On Macs with Veil and the channel key, decrypted "cards" are drawn over the ciphertext in the Slack desktop window.

Read first: `README.md` (user guide), `docs/CLI.md` (command reference), `docs/PROTOCOL.md` (wire format), `docs/RELEASING.md`.

## Decisions (do not re-litigate without the user)
- **No UI except the cards and the secure message box.** No settings window and no menu bar icon. Everything is set up through the `veil` command, which is the same binary run from inside Veil.app via a wrapper script.
- **Distribution (like claudex, but on GitHub):** `install.sh` is served from the public repo `MahilKuvadiya/Veil` (raw `main`). `Veil.zip`, `SHA256SUMS` and `VERSION` are attached to GitHub Releases, downloaded via `releases/latest/download`. Install with `curl -fsSL https://raw.githubusercontent.com/MahilKuvadiya/Veil/main/install.sh | bash`. Onboarding is one line: `… | bash -s -- --join veil1.…` (printed by `veil create` and `veil invite`), or `veil join veil1.…` with Veil already installed. The installer checks SHA256SUMS, pins the signing certificate's SHA-1, installs the app and the `veil` wrapper, enables autostart and waits for Accessibility. The repo name is a single setting (`VEIL_REPO`) in case releases move to a separate public dist repo.
- **Shortcuts are configurable** (`veil config set …`):
  - compose: ⌥⌘E
  - peek / show original: ⌥⌘O, hold, or toggle via `peek-mode`
  - pause: ⌥⌘P
- **Reading Slack:** Accessibility API with `AXManualAccessibility`. Not OCR, and no injection into Slack.
- **Scrolling:** cards **hide while scrolling** and fade back once Slack's AX positions catch up. Prediction was tried and rejected. Chromium delays AX positions by 50–500 ms with no faster source; see the git history.
- **Layering:** the overlay floats only while Slack is active, and drops to just above Slack's window on any sign of leaving. It never joins all Spaces. `sharingType = .none`.
- **Keys:** named keys (`veil create finance-team`), deliberately **not tied to Slack channels**. Any message decrypts wherever it's posted if you hold its key; the token's keyID selects the key. The compose box remembers the last key used. Keys are stored in the login Keychain (service name "Veil channel keys" kept for compatibility). Invite codes (`veil1.`) are shared out-of-band. Revocation means making a new key. Read-only commands never read keys, so they never prompt.
- **Signing:** a self-signed "Veil Dev" certificate, so Accessibility and Keychain access survive rebuilds. `scripts/build-app.sh` uses it automatically if it is present.
- **Stack:** Swift 5.9 tools mode, SwiftPM, AppKit + SwiftUI, CryptoKit, Carbon hot keys, no dependencies, macOS 14+.
- **Building:** Xcode is needed for tests and universal builds. Use `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`, since `xcode-select` points to the Command Line Tools on the dev Mac.

## Conventions
- Never log or persist plaintext. Diagnostics and traces carry numbers and structure only.
- Don't type, click or switch apps on the user's Mac without asking first.
- Don't trigger Keychain prompts during development; test Keychain paths at the end, with the user.
- Git pushes use the gh account `MahilKuvadiya` explicitly (`gh auth token --user MahilKuvadiya`). Never switch the active gh account. The GitHub repo `MahilKuvadiya/Veil` is **public**; ask before pushing. Releases are made with `scripts/release.sh <ver> --publish` (a GitHub Release, after pushing `main`); ask before publishing.
