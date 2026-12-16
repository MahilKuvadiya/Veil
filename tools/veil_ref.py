#!/usr/bin/env python3
"""Independent reference implementation of the Veil wire format (docs/PROTOCOL.md).

Used to produce the test vectors in Tests/VeilCoreTests, so the Swift code is
checked against a second implementation rather than only against itself.

    python3 tools/veil_ref.py selftest
    python3 tools/veil_ref.py vectors
    python3 tools/veil_ref.py seal  <invite-code> "message"
    python3 tools/veil_ref.py open  <invite-code> "⟦SV1|...⟧"
"""
import base64, hashlib, json, os, re, struct, sys
from cryptography.hazmat.primitives.ciphers.aead import AESGCM

PREFIX, SUFFIX, PAD = "⟦SV1|", "⟧", 32
TOKEN_RE = re.compile(r"⟦SV1\|([0-9a-fA-F]{8})\|([A-Za-z0-9+/=\s​⁠﻿]+)⟧")

def key_id(key: bytes) -> str:
    return hashlib.sha256(b"veil-key-id-v1" + key).digest()[:4].hex()

def aad(kid: str) -> bytes:
    return f"SV1|{kid}".encode()

def seal(text: str, key: bytes, nonce: bytes = None) -> str:
    body = text.encode()
    frame = bytes([1]) + struct.pack(">I", len(body)) + body
    if len(frame) % PAD:
        frame += b"\0" * (PAD - len(frame) % PAD)
    nonce = nonce or os.urandom(12)
    kid = key_id(key)
    ct = AESGCM(key).encrypt(nonce, frame, aad(kid))
    return PREFIX + kid + "|" + base64.b64encode(nonce + ct).decode() + SUFFIX

def open_token(token: str, key: bytes) -> str:
    m = TOKEN_RE.search(token)
    if not m:
        raise ValueError("no token")
    kid = m.group(1).lower()
    payload = base64.b64decode(re.sub(r"[\s​⁠﻿]", "", m.group(2)))
    frame = AESGCM(key).decrypt(payload[:12], payload[12:], aad(kid))
    assert frame[0] == 1
    (n,) = struct.unpack(">I", frame[1:5])
    return frame[5:5 + n].decode()

def b64url(b: bytes) -> str:
    return base64.urlsafe_b64encode(b).decode().rstrip("=")

def unb64url(s: str) -> bytes:
    return base64.urlsafe_b64decode(s + "=" * (-len(s) % 4))

def invite(key: bytes, workspace: str, channel: str) -> str:
    return "veil1." + b64url(key) + "." + b64url(f"{workspace}\n{channel}".encode())

def parse_invite(code: str):
    tag, k, label = code.strip().split(".")
    assert tag == "veil1"
    ws, ch = unb64url(label).decode().split("\n", 1)
    return unb64url(k), ws, ch

def vectors():
    key = bytes(range(32))
    nonce = bytes(range(100, 112))
    cases = ["hi I am Mahil", "", "héllo 👋 — ünïcode", "x" * 31, "line one\nline two"]
    return {
        "key_hex": key.hex(),
        "key_id": key_id(key),
        "nonce_hex": nonce.hex(),
        "invite": invite(key, "Acme", "finance-core"),
        "cases": [{"plaintext": c, "token": seal(c, key, nonce)} for c in cases],
    }

def selftest():
    key = os.urandom(32)
    for msg in ["hi I am Mahil", "", "🔒" * 100]:
        t = seal(msg, key)
        assert open_token("prefix text " + t + " suffix", key) == msg
        broken = t[:-6] + ("A" if t[-6] != "A" else "B") + t[-5:]
        try:
            open_token(broken, key); raise SystemExit("tamper not detected")
        except Exception:
            pass
    k, ws, ch = parse_invite(invite(key, "Acme", "finance-core"))
    assert (k, ws, ch) == (key, "Acme", "finance-core")
    print("selftest ok")

if __name__ == "__main__":
    cmd = sys.argv[1] if len(sys.argv) > 1 else "selftest"
    if cmd == "selftest":
        selftest()
    elif cmd == "vectors":
        print(json.dumps(vectors(), ensure_ascii=False, indent=2))
    elif cmd == "seal":
        print(seal(sys.argv[3], parse_invite(sys.argv[2])[0]))
    elif cmd == "open":
        print(open_token(sys.argv[3], parse_invite(sys.argv[2])[0]))
    else:
        raise SystemExit(__doc__)
