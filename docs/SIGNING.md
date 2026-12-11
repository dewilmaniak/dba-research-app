# Signing and notarizing the Mac app

The GitHub build signs the app with your **Developer ID** and has Apple **notarize** it when the
secrets below exist. Recipients can then open the .dmg without any security warning.
Without the secrets the build still works, just unsigned.

## 1. Create a "Developer ID Application" certificate (once)

Only the Account Holder of the Apple Developer team can create this certificate.

**With Xcode (easiest):** Xcode → Settings → Accounts → select your Apple ID and team →
*Manage Certificates…* → **+** → *Developer ID Application*.

**Without Xcode:** Keychain Access → menu *Keychain Access → Certificate Assistant → Request a
Certificate From a Certificate Authority…* → your e-mail, *Saved to disk*. Then on
developer.apple.com → Certificates → **+** → *Developer ID Application* → upload the request →
download the certificate and double-click it.

## 2. Export it as a .p12 file

Keychain Access → *login* → *My Certificates* → right-click
**Developer ID Application: Your Name (TEAMID)** → *Export…* → format *Personal Information
Exchange (.p12)* → save as `DeveloperID.p12` on the Desktop → choose a password.

Copy the file as text (Terminal):

```bash
base64 -i ~/Desktop/DeveloperID.p12 | pbcopy
```

## 3. Create an App Store Connect API key (for notarization)

appstoreconnect.apple.com → *Users and Access* → *Integrations* → *App Store Connect API* →
*Team Keys* → **+** → name `Notarization`, access *Developer* → *Generate*.
Note the **Key ID** and the **Issuer ID** shown above the list, and download the `.p8` file
(possible only once).

## 4. Add the GitHub secrets

GitHub → repository → *Settings* → *Secrets and variables* → *Actions* → *New repository secret*:

| Name | Value |
|---|---|
| `MACOS_CERT_P12` | paste from step 2 (Cmd+V) |
| `MACOS_CERT_PASSWORD` | the .p12 password |
| `ASC_KEY_ID` | Key ID from step 3 |
| `ASC_ISSUER_ID` | Issuer ID from step 3 |
| `ASC_KEY_P8` | open the .p8 file in TextEdit, copy everything, paste |

Alternative to the API key: `APPLE_ID`, `APPLE_APP_PASSWORD` (an app-specific password from
appleid.apple.com) and `APPLE_TEAM_ID`.

Afterwards delete `DeveloperID.p12` from the Desktop. The next push builds a signed,
notarized `DBA-Research.dmg` (see the *Notarize and staple* step in the Actions log).
