# `veil` command reference

The installer puts the `veil` command on your PATH. It's a small script that runs the command built into `Veil.app`, so the command and the background app share the same settings and Keychain.

- Exit codes: `0` success, `1` failure, `2` wrong usage or an invalid value.
- `list`, `status`, `config` and `doctor` never read channel keys, so they never cause a Keychain prompt.

## Channels

### `veil join [<invite code> | -]`

Adds a protected channel from an invite code.

- `veil join veil1.XXXX`: the one-line form that `veil create` prints. The code is then saved in your shell history.
- `veil join` on its own asks for the code at a hidden prompt, which keeps it out of the history.
- `veil join -` reads the code from standard input.

```bash
veil join
```

```console
Paste the invite code (hidden) and press Return:
✓ Joined #finance-core · Acme. Its encrypted messages now show as text in Slack.
```

The invite code includes the channel and workspace names, so there's nothing else to enter. Joining a channel you already have replaces its key.

### `veil create <channel> [--workspace <name>]`

Makes a new random 256-bit key for a channel and prints what to send teammates:

```text
New to Veil (installs and joins):
  curl -fsSL https://storage.googleapis.com/veil-dist/install.sh | bash -s -- --join veil1.XXXX

Already has Veil:
  veil join veil1.XXXX
```

Notes:

- The names must match Slack's window title, e.g. `finance-core (Channel) - Acme - Slack` means channel `finance-core`, workspace `Acme`.
- Without `--workspace`, the channel matches in any workspace.
- If the channel is already protected, it gets the new key. Everyone else then needs the new invite code.

```bash
veil create finance-core --workspace Acme
```

### `veil invite <channel> [--raw]`

Prints the two lines to send a teammate again: the install-and-join command and the `veil join` command. With `--raw`, it prints only the code. **Share it privately, never in Slack.**

### `veil list`

```console
#finance-core  (Acme, key c43d99f8)
#board-room  (any workspace, key 72018193)
```

The key ID is a short fingerprint. Every encrypted message carries it, so people can compare key IDs to check they have the same key.

### `veil remove <channel>`

Removes the channel and deletes its key from this Mac. Encrypted messages in it then show an orange "you don't have key …" card.

## Settings

### `veil config` (or `veil config list`)

Shows every setting, its current value and its default.

### `veil config get <name>`

Prints one value, for scripts.

### `veil config set <name> <value>`

| Name | Default | Values |
|---|---|---|
| `compose-hotkey` | `cmd+option+e` | a shortcut, or `off` |
| `peek-hotkey` | `cmd+option+o` | a shortcut, or `off` |
| `peek-mode` | `hold` | `hold`: the original text shows while the shortcut is held · `toggle`: press once to show it, again to hide it |
| `pause-hotkey` | `cmd+option+p` | a shortcut, or `off` |
| `theme` | `system` | `system`, `light`, `dark` |
| `autostart` | `on` | `on`, `off` (start Veil at login) |

**How shortcuts are written:** modifiers and one key, joined with `+`, in any order and any case.

- **Modifiers:** `cmd`/`command`, `option`/`opt`/`alt`, `ctrl`/`control`, `shift`.
- **Keys:**
  - letters, digits, `` ` - = [ ] \ ; ' , . / ``
  - `space`, `return`, `tab`, `escape`, `delete`, `up`, `down`, `left`, `right`
  - `f1` to `f20`
- **Rules:**
  - A shortcut needs `cmd`, `option` or `ctrl`, so it can't fire while you type. F-keys can be used alone.
  - Keys are physical positions on a US keyboard layout.
  - Two Veil shortcuts can't be the same.

If Veil is running, `config set` shows whether the new shortcut works. If another app already uses that combination, it says so.

```bash
veil config set compose-hotkey ctrl+shift+e
```

```console
✓ compose-hotkey = ctrl+shift+e
  Active now: ⌃⇧E
```

### `veil config reset [<name>]`

Resets one setting, or all of them, to the default.

## The background app

| Command | What it does |
|---|---|
| `veil start` | Starts Veil (no window appears) |
| `veil stop` | Quits Veil. Encrypted messages show as ciphertext. |
| `veil restart` | Stop, then start |
| `veil pause` / `veil resume` | Stop or restart decrypting without quitting. The pause shortcut does the same. |

## Health

### `veil status`

A quick overview: version, running or paused, Accessibility, channels, shortcuts and start-at-login.

### `veil doctor`

Checks:
- the macOS version;
- that Veil is running and not paused;
- Accessibility access;
- that the Slack desktop app is installed;
- that there are channels and every key is stored;
- that every shortcut works.

For each problem it prints the command that fixes it. It exits with `1` if anything is wrong.

### `veil permissions [--wait]`

Opens System Settings at **Privacy & Security › Accessibility**, where you turn on Veil. macOS only lets you, not a script, grant this. With `--wait`, it waits until access is on.

### `veil diagnose [<file>]`

Asks the running app to save the structure of Slack's window, for fixing Veil after a Slack update.
- **Message text is never included:** only its length, and whether it holds an encrypted message.
- The window title is included, which names the open channel.
- The default file is `~/Desktop/veil-diagnose-<date>.txt`.

## Install, update, uninstall

```bash
# install or reinstall
curl -fsSL https://storage.googleapis.com/veil-dist/install.sh | bash
```

```bash
# install and join a channel in one go
curl -fsSL https://storage.googleapis.com/veil-dist/install.sh | bash -s -- --join veil1.XXXX
```

```bash
# other installer options: --skip-join, --no-autostart; pin a version with VEIL_VERSION=v0.2.0
curl -fsSL https://storage.googleapis.com/veil-dist/install.sh | bash -s -- --skip-join --no-autostart
```

```bash
# update to the latest release (keeps settings and keys)
veil update
```

```bash
# remove the app, command, settings and login item; keys stay in the Keychain
veil uninstall
```

```bash
# also delete every channel key; --yes skips the confirmation
veil uninstall --delete-keys
```

The installer:
- checks the download's SHA-256 against `SHA256SUMS`, and refuses any `Veil.app` that isn't signed by the Veil release certificate;
- installs to `/Applications`, or `~/Applications` if `/Applications` isn't writable;
- puts `veil` in `/usr/local/bin` or `/opt/homebrew/bin` if writable, otherwise in `~/.local/bin` (added to your PATH in `~/.zprofile`).

## Where things are stored

| What | Where |
|---|---|
| App | `/Applications/Veil.app` |
| Command | `/usr/local/bin/veil` (or as above) |
| Channel keys | Login Keychain, service "Veil channel keys". This device only; never synced to iCloud. |
| Channels and settings | `defaults read app.veil.mac` |
| Start at login | `~/Library/LaunchAgents/app.veil.mac.plist` |
