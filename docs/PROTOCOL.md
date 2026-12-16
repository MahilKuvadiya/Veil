# Veil message format (version SV1)

## Token

```
⟦SV1|<keyID>|<payload>⟧
```

| Part | Meaning |
|---|---|
| `⟦` (U+27E6) `SV1|` | Start marker and format version |
| `keyID` | 8 lowercase hex chars: `hex(SHA-256("veil-key-id-v1" ‖ key)[0..4])` |
| `payload` | Standard base64 (with `=` padding) of `nonce(12) ‖ ciphertext ‖ tag(16)` |
| `⟧` (U+27E7) | End marker |

The characters were picked so that Slack never changes a token:
- No `:` anywhere, so Slack never reads part of it as an `:emoji:` shortcode.
- No `*`, `_`, `~` or backtick, so Slack markdown never formats it.
- The `⟦` `⟧` brackets are not emoji, so Slack never swaps them for images.

Readers ignore whitespace and zero-width characters inside the payload.

## Encryption

- **Cipher:** AES-256-GCM. Each message gets a random 96-bit nonce.
- **Associated data:** the UTF-8 bytes of `SV1|<keyID>`.
- **Plaintext frame:**
  ```
  version (1 byte, 0x01) ‖ length (4 bytes, big endian) ‖ UTF-8 text ‖ zero padding
  ```
  The frame is padded to a multiple of 32 bytes, so a token reveals only a coarse size bucket, not the exact message length.
- **Maximum text:** 2800 UTF-8 bytes. Slack turns very long pastes into snippets, and this keeps tokens under about 3.8k characters.

## Keys and invite codes

- **Key:** a random 256-bit key, shared by everyone who should read messages written with it. Keys aren't tied to Slack channels.
- **Invite code:**
  ```
  veil1.<base64url(key)>.<base64url(name)>
  ```
  Older codes carried `workspace "\n" channel` as the label. Readers still accept them and use the channel as the name.
  Base64url here has no padding.
- **Storage:** keys live in the macOS Keychain, are available after first unlock, stay on this device only, and never sync to iCloud.

## Reference implementation

`tools/veil_ref.py` is an independent Python implementation. The Swift tests in `Tests/VeilCoreTests/ReferenceVectorTests.swift` check that Swift produces exactly the same bytes.

```bash
python3 tools/veil_ref.py selftest
python3 tools/veil_ref.py seal "<invite code>" "hello"
python3 tools/veil_ref.py open "<invite code>" "⟦SV1|…⟧"
```
