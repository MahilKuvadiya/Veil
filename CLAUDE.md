# Veil: context for Claude sessions

Veil is a macOS menu bar app. For Slack channels the user picks, messages are posted as AES-GCM ciphertext (`⟦SV1|<keyID>|<base64>⟧`). On Macs with Veil and the channel key, decrypted text is drawn over the ciphertext in the Slack desktop window. The goal is to stop data leaks from sensitive channels. Read `README.md` (architecture, build, spike checklist) and `docs/PROTOCOL.md` (wire format) first.

## Decisions already made (do not re-litigate without the user)
- **Reading:** macOS Accessibility API on Slack's Electron app, with `AXManualAccessibility = true`. Not OCR, and not injecting into or patching Slack.
- **Overlay:** a transparent, click-through `NSPanel` with one opaque card per message and `sharingType = .none`.
- **Sending:** Veil's own composer (⌥⌘E), which encrypts, pastes into Slack's box and presses Return. Plaintext is never typed into Slack, because Slack syncs drafts to its servers.
- **Keys:** one shared random 256-bit key per channel, in the Keychain (this device only). Distributed through `veil1.` invite codes shared out-of-band. Revocation means making a new key.
- **Defaults chosen while the user had not answered:** text only (no files), Mac Slack desktop only, separate composer, self-install.
- **Stack:** Swift 5.9 tools mode, SwiftPM, AppKit + SwiftUI, CryptoKit, Carbon hot keys, no third-party dependencies, macOS 14+. Distributed outside the App Store (sandboxed apps can't use AX on other apps).

## Status
- All code was written in a Linux cloud session with **no Swift toolchain**, so it has **never been compiled or run**. A static review found no definite compile errors.
- The crypto format is cross-checked against `tools/veil_ref.py`, an independent Python implementation. Its vectors are in `Tests/VeilCoreTests/ReferenceVectorTests.swift`.
- CI (`.github/workflows/ci.yml`) builds and tests on a macOS runner.

## Next steps
1. Run `swift test` and `scripts/build-app.sh`, then fix any compile errors.
2. Run `open build/Veil.app`, grant Accessibility, add a channel, and walk through the spike checklist in the README with real Slack.
3. Tune heuristics using **Settings › General › Save Slack Structure Report…**. The likely spots:
   - Window-title parsing: `Sources/VeilCore/SlackLocation.swift`
   - Composer detection: `SlackApp.composerElement`
   - Text-run joining: `MessageScanner`
   - Popup occlusion hit test: `SlackMonitor.isOccluded`
4. Later phases: Touch ID auto-lock, key rotation UI, threads polish, exact token bounds via `AXBoundsForRange`, Sparkle updates, Developer ID notarization and MDM packaging.

## Conventions
- Never log or persist plaintext. Message text in diagnostics must stay redacted.
- Git pushes use the gh account `MahilKuvadiya` explicitly. Do not switch the active gh account.
