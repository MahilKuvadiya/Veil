# Releasing Veil

Veil is distributed like claudex, from a public Google Cloud Storage bucket (default `veil-dist`):

| Object | Purpose |
|---|---|
| `install.sh` | The installer: `curl -fsSL https://storage.googleapis.com/veil-dist/install.sh \| bash` |
| `VERSION` | The latest version number. `veil update` and `veil version` read it. |
| `latest/Veil.zip`, `latest/SHA256SUMS` | What the installer downloads |
| `v<X.Y.Z>/Veil.zip`, `v<X.Y.Z>/SHA256SUMS` | Every version, kept so you can roll back |

The installer checks the zip against `SHA256SUMS`, and refuses any `Veil.app` that isn't signed by the **Veil Dev** certificate.

## One-time: the bucket

With `gcloud` signed in to an account that can create buckets in your project:

```bash
gcloud storage buckets create gs://veil-dist --location=asia-south1 --uniform-bucket-level-access
```

```bash
gcloud storage buckets add-iam-policy-binding gs://veil-dist --member=allUsers --role=roles/storage.objectViewer
```

The bucket only ever holds the signed app and the installer. Keys and invite codes never go there.

To use another bucket name, set `VEIL_BUCKET` for `release.sh`. Also change `DIST_BASE` in `install.sh` and `distBase` in `Sources/Veil/App/CLI.swift`.

## The signing certificate

- **Veil Dev** is a self-signed code-signing certificate in the release maintainer's login Keychain.
- Its SHA-1 is pinned in `install.sh` (`CERT_SHA1`).
- Signing every build with it keeps macOS's Accessibility permission, and Keychain access, valid across updates.

**Back it up.** Without it, no future release can be installed over existing copies without users re-granting permissions:
1. Open Keychain Access and select the **Veil Dev** certificate and its private key.
2. Choose File › Export Items and save a `.p12` with a strong password.
3. Store the file in your password manager.

**To sign on another Mac**, import the `.p12` there with:

```bash
security import Veil-Dev.p12 -k ~/Library/Keychains/login.keychain-db -T /usr/bin/codesign
```

**If you ever replace the certificate:** update `CERT_SHA1` in `install.sh`. Users then need to re-grant Accessibility once after updating.

### Moving to an Apple Developer ID (optional)

With a paid Apple Developer account:
1. Sign with `SIGN_IDENTITY="Developer ID Application: …"`. `build-app.sh` then adds the hardened runtime and a timestamp.
2. Notarize with `xcrun notarytool submit build/Veil.zip --wait`.
3. Update `CERT_SHA1` in `install.sh`.

## Making a release

1. Build and check (runs the tests, builds the universal signed app into `dist/`):

```bash
scripts/release.sh 0.3.0
```

2. Try it locally, exactly as users will:

```bash
bash install.sh --zip dist/Veil.zip --update && veil doctor
```

3. Publish. This uploads `v0.3.0/`, then `latest/`, `install.sh` and `VERSION` (cached for 60 s). It refuses a version that isn't newer than the published one.

```bash
scripts/release.sh 0.3.0 --publish
```

4. Check:

```bash
curl -s https://storage.googleapis.com/veil-dist/VERSION
```

Users get it with `veil update`, or by running the install command again.

## Rolling back

Point `latest/` and `VERSION` back at an earlier version:

```bash
PREV=0.2.0
```

```bash
gcloud storage cp "gs://veil-dist/v$PREV/*" gs://veil-dist/latest/ --cache-control="public, max-age=60"
```

```bash
printf '%s' "$PREV" | gcloud storage cp - gs://veil-dist/VERSION --cache-control="public, max-age=60"
```
