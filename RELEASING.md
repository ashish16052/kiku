# Releasing Kiku: signing and notarization runbook

How to set up Developer ID signing from nothing, and how to ship a release. It also lists the blockers we hit, so the next setup is faster. Placeholders: `<TEAM_ID>`, `<APPLE_ID_EMAIL>`, `<NAME>`.

Never commit keys, `.p12` files, passwords or app-specific passwords. This file holds none.

## What you need
- An Apple Developer Program membership. The Account Holder must create the certificate.
- A Mac with the Xcode Command Line Tools. **Full Xcode is not needed.**
- The GitHub CLI (`gh`), logged in.

## One-time setup

### 1. Developer ID Application certificate
1. Keychain Access must be the front app. In the **menu bar at the top of the screen**, choose Keychain Access → Certificate Assistant → Request a Certificate From a Certificate Authority. Enter your Apple ID email and a name, leave "CA Email" empty, choose **Saved to disk**.
2. At developer.apple.com/account/resources/certificates choose **+ → Developer ID Application**, keep the default profile type, upload the request file, download the `.cer`.
3. Double-click the `.cer`. Keychain Access → My Certificates should show it with a key under it.
4. Check: `security find-identity -v -p codesigning` must list `Developer ID Application: <NAME> (<TEAM_ID>)` as **valid**.

**Blocker: "certificate is not trusted", 0 valid identities.** Without Xcode, Apple's intermediate certificate is missing. Download "Developer ID - G2" from apple.com/certificateauthority (`DeveloperIDG2CA.cer`), confirm it is issued by Apple Root CA, then run `security add-certificates -k ~/Library/Keychains/login.keychain-db DeveloperIDG2CA.cer`. Check again.

**Lifetime:** the certificate lasted about 13 months, not 5 years. Note its expiry date and set a reminder. Builds already shipped stay valid, because `build.sh` signs with a timestamp. Only new builds need a new certificate.

### 2. Back up the key
1. Use the folder `~/Documents/Kiku-signing`. It is outside the repo, so nothing can be committed by accident. Save the request file, the `.cer` and the `.p12` here.
2. Keychain Access → My Certificates → right-click the certificate → Export → save as `~/Documents/Kiku-signing/kiku-developer-id.p12`, with a long random password.
3. Save that password in the macOS **Passwords** app: **+ → New Password**, website `kiku-developer-id.p12`, username `p12 export`. Put the Team ID in its notes.
4. Copy **only** `kiku-developer-id.p12` to a private folder in your **personal** Google Drive (`Kiku-signing/`). Never put the password in that folder, and don't use an employer's Drive.
5. If the key is lost, nothing shipped breaks. Revoke the certificate at developer.apple.com, repeat step 1 and update the secrets below.

### 3. Notary credentials (local)
1. Create an **app-specific password** at account.apple.com → Sign-In and Security. The Apple ID needs two-factor authentication. The normal password does not work. Label it `kiku notary` and save it in the Passwords app.
2. Run in the **Terminal app**, not an assistant session, so the password stays hidden:
   `xcrun notarytool store-credentials notary --apple-id <APPLE_ID_EMAIL> --team-id <TEAM_ID>`
3. Expect "Credentials saved to Keychain".

## Local signed build
```bash
SIGN_ID="Developer ID Application: <NAME> (<TEAM_ID>)" NOTARY_PROFILE=notary ./scripts/build.sh dmg
```
- **First signing:** macOS asks for your Mac login password to let `codesign` use the key. Choose **Always Allow**, or it asks again for every file.
- **Notarization time:** the first submission from a new account can take 30 minutes or more. Wait for **Accepted**. Check later with `xcrun notarytool history --keychain-profile notary`.
- **Verify:** `xcrun stapler validate build/Kiku-<version>.dmg` and `spctl -a -vv build/Kiku.app` (expect "Notarized Developer ID"). Then record a meeting with the signed app to confirm the microphone and system audio work under hardened runtime.

## GitHub Actions release
Secrets (Settings → Secrets and variables → Actions). Values are never readable again, so keep the originals in your backup.

| Secret | Value |
| --- | --- |
| `SIGN_ID` | `Developer ID Application: <NAME> (<TEAM_ID>)` |
| `APPLE_TEAM_ID` | `<TEAM_ID>` |
| `APPLE_ID` | `<APPLE_ID_EMAIL>` |
| `APPLE_APP_PASSWORD` | the app-specific password |
| `DEVELOPER_ID_CERT_PASSWORD` | the `.p12` export password |
| `DEVELOPER_ID_CERT_P12` | the `.p12` file, base64 encoded |

Set the three password-like ones in your own Terminal so the values stay out of chat and shell history:
```bash
gh secret set APPLE_APP_PASSWORD --repo <owner>/kiku
gh secret set DEVELOPER_ID_CERT_PASSWORD --repo <owner>/kiku
base64 -i ~/Documents/Kiku-signing/kiku-developer-id.p12 | gh secret set DEVELOPER_ID_CERT_P12 --repo <owner>/kiku
```

**Test without publishing:** Actions → Release → Run workflow. It builds a DMG artifact and publishes nothing, because the release step needs a tag.

**Publish:** `git tag vX.Y.Z && git push origin vX.Y.Z`. The workflow builds, signs, notarizes and attaches the DMG to a GitHub release.

## Blockers we hit
- **`gh pr merge` fails with "without `workflow` scope".** A PR that adds or edits a workflow file needs it. Run `gh auth refresh -h github.com -s workflow`, or merge in the browser.
- **The macOS runner never starts** ("job was not acquired by Runner of type hosted"). GitHub's Apple Silicon capacity is limited. Retry later, or switch `runs-on` between `macos-14`, `macos-15` and `macos-26`.
- **"Certificate Assistant" is not in the Keychain Access window.** It is in the menu bar at the top of the screen.

## Before the first public release
- Choose the bundle ID (`BUNDLE_ID` in `scripts/build.sh`) on purpose. macOS ties privacy permissions to it, so changing it later makes every user grant them again.
- Renew the Apple Developer membership yearly, and replace the certificate before it expires.
