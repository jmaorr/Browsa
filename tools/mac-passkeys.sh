#!/bin/zsh
# Adds passkeys for websites to a built Browsa.app: the managed entitlement
# com.apple.developer.web-browser.public-key-credential on every app executable, and the Developer ID
# provisioning profile that provisions it, embedded as Contents/embedded.provisionprofile.
#
#   tools/mac-passkeys.sh <Browsa.app> <profile.provisionprofile> [signing identity]
#
# Release path only: tools/release-mac.sh runs this when BROWSA_PASSKEYS=1 (docs/mac-releases.md,
# "Passkeys for websites"). The entitlement is what lets WKWebView run WebAuthn for any site; without
# it sites fall back to passwords and codes, and with it but no provisioning profile macOS refuses to
# launch the app, so nothing here is on by default and mac-check-release.sh refuses a release where
# the two disagree. The app must be archived with BROWSA_PASSKEYS=YES as well, so its Info.plist says
# BrowsaHasBrowserEntitlement and the engine reports the capability (WebKitEngine.swift).
#
# The profile is the one Apple issues after granting the entitlement request (Account Holder role,
# developer.apple.com/contact/request/macos-browsers-passkeys/): create a Developer ID Application
# profile for the app's bundle ID with the capability, download it, and hand it to this script. It is
# checked before anything is signed: it must be readable, from the same team as the app's signature,
# cover the app's bundle ID, and name the entitlement.
#
# Run before tools/mac-bundle-webkit.sh (or on an app that never bundles WebKit): that script copies
# the app's entitlements onto every executable it creates, so they carry the entitlement too. The
# Developer ID export re-signs everything again afterwards and keeps both.
set -euo pipefail

app="${1:?usage: mac-passkeys.sh <Browsa.app> <profile.provisionprofile> [signing identity]}"
profile="${2:?usage: mac-passkeys.sh <Browsa.app> <profile.provisionprofile> [signing identity]}"
identity="${3:-}"
app="${app:A}"; profile="${profile:A}"
[[ -d "$app/Contents/MacOS" ]] || { echo "$app isn't an app bundle" >&2; exit 1; }
[[ -f "$profile" ]] || { echo "no provisioning profile at $profile" >&2; exit 1; }

entitlement="com.apple.developer.web-browser.public-key-credential"

# What the app was signed with, before anything is changed.
exe_name=$(defaults read "$app/Contents/Info.plist" CFBundleExecutable)
exe="$app/Contents/MacOS/$exe_name"
[[ -f "$exe" ]] || { echo "no executable $exe" >&2; exit 1; }
[[ -n "$identity" ]] || identity=$(codesign -dvv "$exe" 2>&1 | sed -n 's/^Authority=//p' | head -1)
[[ -n "$identity" ]] || { echo "can't tell how $app was signed; pass an identity" >&2; exit 1; }
team=$(codesign -dvv "$exe" 2>&1 | sed -n 's/^TeamIdentifier=//p' | head -1)
[[ "$team" == "not set" ]] && team=""  # ad-hoc: no team; Apple-signed builds always have one
bundle_id=$(defaults read "$app/Contents/Info.plist" CFBundleIdentifier)
[[ "$(defaults read "$app/Contents/Info.plist" BrowsaHasBrowserEntitlement 2>/dev/null)" == "YES" ]] \
  || { echo "$app was built without BROWSA_PASSKEYS=YES: its Info.plist doesn't say BrowsaHasBrowserEntitlement" >&2; exit 1; }

# The profile, decoded and checked before anything is signed. security cms -D prints the plist inside;
# plutil reads it (TeamIdentifier is an array, the app ID sits inside Entitlements).
decoded=$(mktemp); trap 'rm -f "$decoded"' EXIT
security cms -D -i "$profile" > "$decoded" 2>/dev/null || { echo "$profile isn't a readable provisioning profile" >&2; exit 1; }
profile_team=$(plutil -extract TeamIdentifier.0 raw -o - -- "$decoded" 2>/dev/null || true)
[[ "$profile_team" == "$team" ]] || { echo "$profile is for team ${profile_team:-unknown}, the app is signed by ${team:-no team}" >&2; exit 1; }
# The entitlement key contains dots, which plutil's key paths can't spell; read the whole
# Entitlements dict as JSON ({"key":true}) and look for the key there.
(( $(plutil -extract Entitlements json -o - -- "$decoded" 2>/dev/null | grep -c "\"$entitlement\":true" || true) )) \
  || { echo "$profile doesn't provision $entitlement (create it with the capability, not a plain Developer ID profile)" >&2; exit 1; }
app_id=$(plutil -extract Entitlements.application-identifier raw -o - -- "$decoded" 2>/dev/null || true)
[[ -n "$app_id" ]] || app_id=$(plutil -extract application-identifier.0 raw -o - -- "$decoded" 2>/dev/null || true)
[[ "$app_id" == "$team.$bundle_id" || "$app_id" == "$team.*" ]] \
  || { echo "$profile covers ${app_id:-no app ID}, not $bundle_id" >&2; exit 1; }

# The entitlements the app was built with, plus the passkey entitlement.
ents=$(mktemp -d); trap 'rm -rf "$ents" "$decoded"' EXIT
codesign -d --entitlements - --xml "$exe" > "$ents/app.plist" 2>/dev/null
[[ -s "$ents/app.plist" ]] || { echo "can't read $exe's entitlements" >&2; exit 1; }
# The entitlement key contains dots, which plutil's key paths can't spell; PlistBuddy splits on
# colons instead, so it can read and add the key.
if /usr/libexec/PlistBuddy -c "Print :$entitlement" "$ents/app.plist" >/dev/null 2>&1; then
  echo "==> $entitlement already present"
else
  /usr/libexec/PlistBuddy -c "Add :$entitlement bool true" "$ents/app.plist"
fi

# The profile goes in before the bundle is sealed by its own signature.
cp "$profile" "$app/Contents/embedded.provisionprofile"

# Sign every executable (the app as built, and the launcher copies tools/mac-bundle-webkit.sh makes),
# then the app. The WebKit UI process is the executable that runs pages, so the entitlement has to be
# on each of them, not only on the bundle's signature.
ts=(--timestamp); [[ "$identity" == "Apple Development"* || "$identity" == "-" ]] && ts=(--timestamp=none)
sign() { codesign --force --options runtime $ts --sign "$identity" --identifier "$bundle_id" --entitlements "$ents/app.plist" "$@"; }
for e in "$app"/Contents/MacOS/*(N); do
  if [[ -f "$e" && -x "$e" ]]; then sign "$e"; fi
done
sign "$app"
codesign --verify --deep --strict "$app" || { echo "re-signing failed to verify" >&2; exit 1; }

echo "==> Passkeys on: $entitlement in every executable, $(basename "$profile") embedded"
echo "    $app: $(du -sh "$app" | cut -f1)"
