#!/bin/bash
# Signs the Flutter Mac app for distribution outside the App Store: every framework and library
# inside, then the app, with the Developer ID certificate, hardened runtime and a secure timestamp,
# and puts in the Developer ID provisioning profile the iCloud Keychain entitlement needs.
#
#   scripts/sign-mac-app.sh "path/DBA Companion.app" path/profile.provisionprofile ["identity"]
set -euo pipefail
APP="$1"
PROFILE="$2"
IDENTITY="${3:-Developer ID Application}"
TEAM=6F55LRL35K
BUNDLE=ch.wilsmann.dbaResearch
HERE="$(cd "$(dirname "$0")" && pwd)"

ENT="$(mktemp -t dba-entitlements).plist"
sed "s/\$(AppIdentifierPrefix)/$TEAM./" "$HERE/../flutter_app/macos/Runner/Release.entitlements" > "$ENT"
/usr/libexec/PlistBuddy -c "Add :com.apple.application-identifier string $TEAM.$BUNDLE" "$ENT"
/usr/libexec/PlistBuddy -c "Add :com.apple.developer.team-identifier string $TEAM" "$ENT"

cp "$PROFILE" "$APP/Contents/embedded.provisionprofile"

sign() { codesign --force --timestamp --options runtime --sign "$IDENTITY" "$@"; }
# inside out: libraries and frameworks first, the app last
find "$APP/Contents/Frameworks" -name "*.dylib" -type f | while read -r f; do sign "$f"; done
find "$APP/Contents/Frameworks" -maxdepth 1 -name "*.framework" | while read -r f; do sign "$f"; done
sign --entitlements "$ENT" "$APP"
rm -f "$ENT"

codesign --verify --deep --strict --verbose=2 "$APP"
echo "Signed $APP as $IDENTITY"
