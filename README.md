# Veil: encrypted Slack channels on macOS

Veil is a menu bar app for macOS. In the Slack channels you choose, messages are posted as ciphertext. On a Mac that has Veil and the channel's key, Veil draws the decrypted text on top of the ciphertext in the Slack window.

Slack's servers, search, exports, integrations and admins only ever see ciphertext. So does anyone using Slack on the web or on a phone, and anyone without the key.

```
You type in Veil ──encrypt──► Slack stores  ⟦SV1|c43d99f8|ZGVm…⟧ ──► Veil on a teammate's Mac
                                                                     draws "hi I am Mahil" over it
```

## How it works

| Piece | How |
|---|---|
| Read the ciphertext | macOS Accessibility API. Setting `AXManualAccessibility` makes Slack's Electron app expose its message list. Each text node's `AXValue` is the exact text, so there's no OCR. |
| Show the plaintext | A transparent, click-through `NSPanel` over the Slack window, with one opaque card per encrypted message. Cards follow scrolling at about 30 fps and step aside when a Slack popup covers a message. |
| Keep it off screen shares | Overlay windows use `sharingType = .none`. Screenshots and screen sharing capture the ciphertext underneath. |
| Send | Press **⌥⌘E** to open Veil's own "Secure message" box. Veil encrypts the text, pastes the ciphertext into Slack's message box and presses Return. Plaintext is never typed into Slack, because Slack syncs unsent drafts to its servers. |
| Keystroke privacy | Secure Event Input is on while the Veil box has focus, so other apps can't log the keystrokes. |
| Crypto | AES-256-GCM (CryptoKit), one key per channel, kept in the Keychain. See [docs/PROTOCOL.md](docs/PROTOCOL.md). |
| Sharing a key | The creator copies an **invite code** and gives it to teammates privately (never through Slack). Teammates paste it in **Add Channel › Join**. |

## Layout

```
Sources/VeilCore/      crypto, wire format, invite codes, Slack title parsing (unit-tested)
Sources/Veil/
  App/                 main, AppDelegate (menu bar, hot keys, wiring), ChannelStore, AppModel
  Slack/               SlackApp (process/window), MessageScanner (AX tree walk),
                       SlackMonitor (scan + refresh loops), AXDump (diagnostics)
  Overlay/             OverlayController (transparent panel), CardView
  Composer/            Secure message panel, SlackSender (paste + send)
  Settings/            SwiftUI settings: channels, invites, permission, status
  Support/             AX helpers, Keychain, Carbon hot keys
Tests/VeilCoreTests/   round trip, tamper, wrong key, parsing, Python cross-check vectors
tools/veil_ref.py      independent reference implementation
```

## Build and run

You need macOS 14 or later and Xcode 15.4 or later. Command Line Tools alone don't include XCTest.

```bash
swift test                      # core crypto and parsing tests
scripts/build-app.sh            # creates build/Veil.app
open build/Veil.app
```

**Keep the Accessibility permission across rebuilds.** An ad-hoc signed app counts as a new app on every build, so macOS forgets the permission each time. To avoid that, create a self-signed certificate once:

1. Open Keychain Access › Certificate Assistant › Create a Certificate.
2. Name it `Veil Dev`, choose Self Signed Root and type Code Signing.
3. Build with it:

```bash
SIGN_IDENTITY="Veil Dev" scripts/build-app.sh
```

You can also open `Package.swift` in Xcode to edit and debug (scheme **Veil**).

## First run

1. Veil asks for **Accessibility** access. Turn it on in System Settings › Privacy & Security › Accessibility.
2. Under **Channels**, add a channel:
   - **Create a new key**, then share the invite code privately; or
   - **Join with invite code** from a teammate.
   The workspace and channel names must match the Slack window title, for example `finance-core (Channel) - Acme - Slack`.
3. In Slack, open the channel and press **⌥⌘E**, type, and press Return.

| Shortcut | Action |
|---|---|
| ⌥⌘E | Write a secure message |
| ⌥⌘P | Pause or resume the overlay |

## Spike checklist (needs a real Mac and Slack)

These parts depend on how Slack's UI behaves, so they must be checked by hand:

- [ ] Cards line up with the encrypted messages (Retina and non-Retina, external displays).
- [ ] Scrolling: cards follow without visible lag.
- [ ] Window move, resize and full screen.
- [ ] Another app's window partly over Slack covers the cards correctly. This relies on `order(.above, relativeTo: slackWindowNumber)`.
- [ ] Emoji picker, message hover menu and profile cards over a message hide that card.
- [ ] Threads pane: messages in threads are decrypted.
- [ ] Channel detection from the window title matches your Slack version's format.
- [ ] Sending: paste lands in Slack's box and Return sends it, including with the "⌘Return to send" Slack setting.
- [ ] Screen share or screenshot shows ciphertext, not the cards.
- [ ] CPU use while idle and while scrolling.

If something is off, use **Settings › General › Save Slack Structure Report…**. It saves the shape of Slack's accessibility tree with all message text redacted. The window title is kept because it shows the channel name. That file is what's needed to tune the scanner.

## Known limitations

- **Readers need Veil on a Mac with the Slack desktop app.** Web and mobile show ciphertext.
- **Slack features that read message text don't work** for encrypted messages: search, link previews, @mentions and notifications previews.
- **Text only for now.** Files and images aren't encrypted.
- **Revoking access means rotating the key.** Create a new key and re-invite the people who should keep access. Old messages stay readable only to holders of the old key.
- **A brief flash of ciphertext** can appear when a message first scrolls into view, before the next scan (about 350 ms).
- **No protection from a compromised Mac.** Anyone with Veil, the key and access to the Mac can read messages.
