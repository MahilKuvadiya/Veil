# Veil: encrypted Slack messages on macOS

Veil lets a group of people talk in Slack without Slack being able to read what they say.

Messages you write with Veil are posted **encrypted**. On a Mac with Veil and the right **key**, Veil draws the real text on top of the encrypted text, right inside the Slack app. Everyone and everything else sees only gibberish:
- Slack's servers, search, exports and admins;
- integrations and bots;
- Slack on the web or on phones;
- anyone without the key.

A key isn't tied to a channel. Post encrypted messages in any channel, DM or thread: whoever holds the key reads them there. Each message carries the ID of the key it was written with, so Veil always knows which of your keys opens it.

```
You press ⌥⌘E and type "hi I am Mahil"
        │ Veil encrypts it on your Mac
        ▼
Slack stores   ⟦SV1|c43d99f8|ZGVmZ2hpamtsbW5v…⟧
        │
        ▼
A teammate's Mac with Veil and the key sees   🔒 hi I am Mahil
```

Veil has **no windows and no menu bar icon**. You set it up with one install command and manage it with the `veil` command.

---

## Install

You need macOS 14 or later (Apple Silicon or Intel) and the Slack desktop app. Paste this into Terminal:

```bash
curl -fsSL https://raw.githubusercontent.com/MahilKuvadiya/Veil/main/install.sh | bash
```

The installer:
1. downloads Veil and checks its signature;
2. installs it to `/Applications`;
3. adds the `veil` command;
4. sets Veil to start at login and starts it now;
5. opens **System Settings › Privacy & Security › Accessibility**. Turn on **Veil** there; the installer waits until you do. Veil needs this to read the encrypted text in Slack's window and to type into Slack;
6. asks for an **invite code**. Paste the one a teammate gave you, or press Return to skip.

When it finishes, `veil doctor` checks that everything works.

---

## Setting up a key

**Create a key** (one person does this), and give it a name for the group:

```bash
veil create finance-team
```

It prints two ready-to-send lines. Send **one** of them to each person who should read the messages.

**People new to Veil:** this one command installs Veil and adds the key.

```bash
curl -fsSL https://raw.githubusercontent.com/MahilKuvadiya/Veil/main/install.sh | bash -s -- --join veil1.XXXX
```

**People who already have Veil:**

```bash
veil join veil1.XXXX
```

Need the lines again later, e.g. for a new teammate? Run `veil invite finance-team`.

> ⚠️ **The `veil1.…` code is the key.** Anyone who has it can read every message written with it. Share it **in person, through a password manager or through an end-to-end encrypted messenger**, never in Slack, email or a ticket. Commands you run are saved in your shell history. To keep the code out of it, run plain `veil join` and paste the code at the hidden prompt instead.

You can hold as many keys as you like, e.g. one per team or project. `veil list` shows them.

---

## Daily use

| Shortcut | What it does |
|---|---|
| **⌥⌘E** | Opens a small box. Type your message and press Return. Veil encrypts it with the chosen key and posts it in the Slack conversation you have open. |
| **⌥⌘O** (hold) | Shows the original encrypted text instead of Veil's cards, while you hold it. |
| **⌥⌘P** | Pauses or resumes Veil. |

All three shortcuts can be changed, for example:

```bash
veil config set compose-hotkey cmd+shift+e
veil config set peek-hotkey ctrl+option+space
veil config set peek-mode toggle      # press once to show the original text, again to hide it
veil config set pause-hotkey off
```

Other settings:

```bash
veil config                           # show every setting and its default
veil config set theme dark            # card colours: system, light or dark
veil config set autostart off         # don't start at login
veil config reset                     # back to the defaults
```

Changes apply immediately; there's no need to restart.

**Writing messages:**
- **Always use ⌥⌘E for anything sensitive.** If you type in Slack's own message box, Slack receives and saves your text, including drafts, before you send.
- Return sends; Shift-Return starts a new line; Esc closes the box.
- The box shows which key it will use. It remembers your last choice, and you switch with the menu in the box.

**What you'll see:**
- Each encrypted message gets a card on top of it: green **🔒 text** when Veil can decrypt it, orange when you don't have that key, red when the message was damaged or altered.
- While you scroll, the cards hide and come back as soon as Slack has settled.
- Screenshots, screen recordings and screen sharing show the encrypted text, not the cards.

---

## Commands

| Command | What it does |
|---|---|
| `veil create <name>` | Make a new key and print the lines to send teammates |
| `veil join [<code>] [--as <name>]` | Add a key from an invite code (asked for, hidden, if you leave it out) |
| `veil invite <name>` | Print the lines to send a teammate again |
| `veil list` | List your keys and their IDs |
| `veil rename <name> <new name>` | Rename a key in your list |
| `veil remove <name>` | Delete a key from this Mac |
| `veil config` / `config set` / `config reset` | Show or change settings |
| `veil start` / `stop` / `restart` | Run or quit the background app |
| `veil pause` / `resume` | Stop or restart decrypting on screen |
| `veil status` | Quick overview |
| `veil doctor` | Check everything and explain how to fix problems |
| `veil permissions` | Open the Accessibility settings page |
| `veil diagnose` | Save Slack's window structure (no message text) to send to the maintainers |
| `veil update` | Install the latest version |
| `veil uninstall [--delete-keys]` | Remove Veil |

Details and examples: [docs/CLI.md](docs/CLI.md).

---

## Removing someone's access

There's no way to take a key back from someone who already has it. To remove someone:

1. `veil remove finance-team`, then `veil create finance-team` to make a new key.
2. Send the new invite code to everyone who should keep access. They run `veil join`.

Messages sent with the old key stay readable only to people who still have the old key. New messages use the new one.

---

## Troubleshooting

Start with:

```bash
veil doctor
```

| Problem | Fix |
|---|---|
| Cards don't appear | `veil doctor`. Usually Accessibility is off (`veil permissions`) or Veil is paused (`veil resume`). |
| Orange "you don't have key …" | The message was written with a key you don't have, or with a key that was replaced. Ask for the current invite code and run `veil join`. `veil list` shows your key IDs to compare. |
| A shortcut does nothing | Another app uses that combination. `veil doctor` shows which shortcut failed; pick another with `veil config set …`. |
| `veil: command not found` | Open a new Terminal window. If it still fails, add `export PATH="$HOME/.local/bin:$PATH"` to `~/.zprofile`. |
| After a Slack update cards stopped working | Run `veil diagnose` and send the file it saves (it contains no message text). |

---

## Uninstall

```bash
veil uninstall                # keeps your keys, in case you reinstall
veil uninstall --delete-keys  # also deletes every key from this Mac
```

---

## Limits

- Readers need **Veil on a Mac** with the **Slack desktop app**. Slack on the web, Windows or phones shows only the encrypted text.
- Slack can't search, preview links in, or notify with the content of encrypted messages. Notifications show the encrypted text.
- **Text only:** files and images aren't encrypted.
- Veil can't protect a Mac that's already compromised: anyone who controls the Mac, and has the key, can read the messages.

---

## For developers

- [docs/PROTOCOL.md](docs/PROTOCOL.md): the message format and cryptography (AES-256-GCM, CryptoKit).
- [docs/RELEASING.md](docs/RELEASING.md): building, signing and publishing a release.

Build and run from source. Requires Xcode 15.4 or later.

```bash
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test
```

```bash
scripts/build-app.sh && open build/Veil.app
```

The build is a Swift package with two targets:
- `Sources/VeilCore`: crypto, message format, invite codes, settings and shortcut parsing. Unit-tested, and cross-checked against `tools/veil_ref.py`, an independent Python implementation.
- `Sources/Veil`: the background app and the `veil` command, which are one binary.
