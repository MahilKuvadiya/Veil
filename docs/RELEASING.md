# Releasing Veil

The installer downloads `Veil.zip` from the latest GitHub release of `MahilKuvadiya/Veil`. It refuses any `Veil.app` that isn't signed by the **Veil Dev** certificate.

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

1. Bump nothing by hand: the version comes from the release command.
2. Build and check:

```bash
scripts/release.sh 0.3.0
```

This runs the tests, then builds a universal (Apple Silicon + Intel) app signed with Veil Dev into `build/Veil.zip`.

3. Try it locally:

```bash
bash install.sh --zip build/Veil.zip --update
```

```bash
veil doctor
```

4. Push `main` (the installer is served from `main`), then publish:

```bash
scripts/release.sh 0.3.0 --publish
```

Publishing uses the gh account `MahilKuvadiya` explicitly (`gh auth token --user MahilKuvadiya`) and doesn't switch the active gh account.

Users get the release with `veil update`, or by running the install command again.
