# Releasing Veil

Veil is distributed from the public GitHub repo `MahilKuvadiya/Veil`, which needs no server or cloud account:

| What | Where |
|---|---|
| The installer | `install.sh` on the `main` branch, served at `https://raw.githubusercontent.com/MahilKuvadiya/Veil/main/install.sh` |
| The app | `Veil.zip`, `SHA256SUMS` and `VERSION` attached to each GitHub Release `v<X.Y.Z>` |
| The newest version | `https://github.com/MahilKuvadiya/Veil/releases/latest/download/<file>`. The installer, `veil update` and `veil version` use this. |

The installer checks the zip against `SHA256SUMS`, and refuses any `Veil.app` that isn't signed by the **Veil Dev** certificate.

**Notes:**
- The repo must be **public**: GitHub serves raw files and release downloads to `curl` only for public repos.
- To keep the source private, publish from a separate public repo that holds only `install.sh` and the releases. Set `VEIL_REPO=owner/repo` for `release.sh`, and change `REPO` in `install.sh` and `repo` in `Sources/Veil/App/CLI.swift`.
- Keys and invite codes never go into the repo or a release.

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

3. Push `main`. The installer is served from it, and `release.sh` refuses to publish if `main`'s `install.sh` differs from yours.

```bash
git push origin main
```

4. Publish. This creates the GitHub Release `v0.3.0` with `Veil.zip`, `SHA256SUMS` and `VERSION`, marked latest. It uses the gh account `MahilKuvadiya` explicitly, and refuses a version that isn't newer than the published one.

```bash
scripts/release.sh 0.3.0 --publish
```

5. Check:

```bash
curl -fsSL https://github.com/MahilKuvadiya/Veil/releases/latest/download/VERSION
```

Users get it with `veil update`, or by running the install command again.

## Rolling back

Mark an earlier release as the latest again. Its download links then become the "latest" ones:

```bash
GH_TOKEN="$(gh auth token --user MahilKuvadiya)" gh release edit v0.2.0 --repo MahilKuvadiya/Veil --latest
```

Or delete the bad release:

```bash
GH_TOKEN="$(gh auth token --user MahilKuvadiya)" gh release delete v0.3.0 --repo MahilKuvadiya/Veil
```

People can also install a specific version:

```bash
curl -fsSL https://raw.githubusercontent.com/MahilKuvadiya/Veil/main/install.sh | VEIL_VERSION=v0.2.0 bash
```
