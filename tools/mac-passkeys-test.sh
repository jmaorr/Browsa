#!/bin/zsh
# Exercises tools/mac-passkeys.sh and the passkey checks in tools/mac-check-release.sh against a
# throwaway app: a tiny ad-hoc-signed executable (the one build machine may have no signing
# identity; ad-hoc carries no team, which the scripts treat as "no team") and a hand-crafted CMS
# provisioning profile of the same shape Apple issues (Entitlements dict, TeamIdentifier array).
# Nothing here touches the real bundle ID, the real app or the real team; everything lands in
# .build/passkeys-test/.
#
#   tools/mac-passkeys-test.sh    # prints one ok/FAIL line per case
set -euo pipefail
repo="${0:A:h}"
out="$repo/../.build/passkeys-test"
run="$out/run-$$"
mkdir -p "$run"

entitlement="com.apple.developer.web-browser.public-key-credential"
bundle_id="com.orriginal.browsa.fixture"

# --- A profile plist in Apple's shape, CMS-signed into a .provisionprofile ---
make_profile() {  # <app id> <entitlement present: yes/no> <team: none or FX01> <output>
  local app_id="$1" with_ent="$2" team="$3" output="$4" pk_line="" team_line=""
  [[ "$with_ent" == yes ]] && pk_line="<key>$entitlement</key><true/>"
  [[ -n "$team" ]] && team_line="<key>TeamIdentifier</key><array><string>$team</string></array>"
  cat > "$run/profile-$$.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>AppIDName</key><string>Browsa Fixture</string>
  <key>ApplicationIdentifierPrefix</key><array><string>FX01</string></array>
  <key>Entitlements</key><dict>
    <key>application-identifier</key><string>$team.$app_id</string>
    $pk_line
  </dict>
  <key>Name</key><string>Browsa Fixture</string>
  $team_line
  <key>TeamName</key><string>Browsa Fixture</string>
  <key>TimeToLive</key><integer>2</integer>
  <key>UUID</key><string>11111111-2222-3333-4444-555555555555</string>
  <key>Version</key><string>1</string>
</dict></plist>
PLIST
  openssl req -x509 -newkey rsa:2048 -keyout "$run/p.key" -out "$run/p.pem" -days 1 -nodes \
    -subj "/CN=Profile Fixture/O=Browsa Fixture" 2>/dev/null
  openssl smime -sign -in "$run/profile-$$.plist" -out "$output" \
    -signer "$run/p.pem" -inkey "$run/p.key" -outform DER -nodetach 2>/dev/null
}

# --- The app: one executable, signed the way a release is (Hardened Runtime, entitlements, ad hoc here) ---
make_app() {  # <path> <BrowsaHasBrowserEntitlement: YES or NO, a string like the real build's Info.plist>
  local app="$1" flag="$2"
  mkdir -p "$app/Contents/MacOS"
  printf 'int main(void) { return 0; }\n' > "$run/main.c"
  clang -arch arm64 -o "$app/Contents/MacOS/Fixture" "$run/main.c" 2>/dev/null
  cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>$bundle_id</string>
  <key>CFBundleExecutable</key><string>Fixture</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>BrowsaHasBrowserEntitlement</key><string>$flag</string>
</dict></plist>
PLIST
  codesign --force --options runtime --sign - --identifier "$bundle_id" \
    --entitlements "$run/base-ents.plist" "$app/Contents/MacOS/Fixture"
  # Signing the bundle re-signs the main executable, so pass the entitlements here too, the way
  # Xcode archives and tools/mac-bundle-webkit.sh do: the executable keeps its entitlements blob.
  codesign --force --options runtime --sign - --entitlements "$run/base-ents.plist" "$app"
}

pass=0; fail=0
expect() {  # <want: ok/fail> <label> -- command...
  local want="$1" label="$2"; shift 2
  if "$@" >"$run/last.out" 2>&1; then got=ok; else got=fail; fi
  if [[ "$got" == "$want" ]]; then pass=$((pass + 1)); echo "ok   $label"
  else fail=$((fail + 1)); echo "FAIL $label (wanted $want, got $got)"; sed 's/^/       /' "$run/last.out" | head -6; fi
}
ents_has() { codesign -d --entitlements - --xml "$1" 2>/dev/null | grep -q "$entitlement"; }

cat > "$run/base-ents.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>com.apple.security.device.camera</key><true/></dict></plist>
PLIST

echo "==> fixtures"
make_profile "$bundle_id" yes "" "$run/good.provisionprofile"
make_profile "$bundle_id" no "" "$run/no-capability.provisionprofile"
make_profile "com.orriginal.browsa.other" yes "" "$run/other-app.provisionprofile"
make_profile "$bundle_id" yes FX01 "$run/other-team.provisionprofile"
make_app "$run/app-release.app" YES
make_app "$run/app-plain.app" NO

echo "==> tools/mac-passkeys.sh"
expect ok "adds the entitlement and embeds the profile" \
  zsh "$repo/mac-passkeys.sh" "$run/app-release.app" "$run/good.provisionprofile" -
ents_has "$run/app-release.app/Contents/MacOS/Fixture" && echo "ok   the executable carries the entitlement" || { echo "FAIL the executable carries the entitlement"; fail=$((fail + 1)); }
[[ -f "$run/app-release.app/Contents/embedded.provisionprofile" ]] && echo "ok   the profile is embedded" || { echo "FAIL the profile is embedded"; fail=$((fail + 1)); }
expect ok "is idempotent (entitlement already present)" \
  zsh "$repo/mac-passkeys.sh" "$run/app-release.app" "$run/good.provisionprofile" -
expect fail "refuses an app built without BROWSA_PASSKEYS=YES" \
  zsh "$repo/mac-passkeys.sh" "$run/app-plain.app" "$run/good.provisionprofile" -
make_app "$run/fresh1.app" YES
expect fail "refuses a profile without the capability" \
  zsh "$repo/mac-passkeys.sh" "$run/fresh1.app" "$run/no-capability.provisionprofile" -
make_app "$run/fresh2.app" YES
expect fail "refuses a profile for another app ID" \
  zsh "$repo/mac-passkeys.sh" "$run/fresh2.app" "$run/other-app.provisionprofile" -
make_app "$run/fresh3.app" YES
expect fail "refuses a profile from another team" \
  zsh "$repo/mac-passkeys.sh" "$run/fresh3.app" "$run/other-team.provisionprofile" -
make_app "$run/fresh4.app" YES
expect fail "refuses a missing profile" \
  zsh "$repo/mac-passkeys.sh" "$run/fresh4.app" "$run/absent.provisionprofile" -

echo "==> tools/mac-check-release.sh (passkey guards)"
expect ok "passes a consistent app" zsh "$repo/mac-check-release.sh" "$run/app-release.app" --any-identity
make_app "$run/app-noprofile.app" YES
zsh "$repo/mac-passkeys.sh" "$run/app-noprofile.app" "$run/good.provisionprofile" - >/dev/null
mv "$run/app-noprofile.app/Contents/embedded.provisionprofile" "$run/held-profile"
expect fail "fails an entitlement without its profile (macOS would refuse to launch it)" \
  zsh "$repo/mac-check-release.sh" "$run/app-noprofile.app" --any-identity
mv "$run/held-profile" "$run/app-noprofile.app/Contents/embedded.provisionprofile"
expect ok "passes again once the profile is back" \
  zsh "$repo/mac-check-release.sh" "$run/app-noprofile.app" --any-identity
make_app "$run/app-flagonly.app" YES
expect fail "fails an Info.plist flag with no entitlement" \
  zsh "$repo/mac-check-release.sh" "$run/app-flagonly.app" --any-identity
expect ok "passes a plain app (no entitlement, no flag)" \
  zsh "$repo/mac-check-release.sh" "$run/app-plain.app" --any-identity

echo
echo "passkeys checks: $pass passed, $fail failed (details in $run)"
(( fail == 0 ))
