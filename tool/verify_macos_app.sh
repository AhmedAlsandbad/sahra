#!/usr/bin/env bash
# Checks a built Sahra.app: signature validity, Gatekeeper status (logged
# only — builds are ad-hoc signed, not notarized), entitlements and the
# architectures of the app binary and every bundled framework/dylib.
# Without a second argument the app must contain arm64 (x86_64 only warns,
# for the universal PR-check build). With one (arm64 or x86_64) every
# binary must be exactly that single architecture — release artifacts are
# per-arch, and a fat binary sneaking in would silently bloat/mislabel it.
set -uo pipefail
APP="${1:?usage: verify_macos_app.sh path/to/Sahra.app [expected-arch]}"
EXPECTED="${2:-}"
fail=0
echo "== $APP"
codesign --verify --deep --strict --verbose=2 "$APP" || { echo "::error::codesign --verify failed"; fail=1; }
spctl -a -vv "$APP" 2>&1 || echo "spctl: rejected (expected for an ad-hoc signed, unnotarized build)"
codesign -dv "$APP" 2>&1 | grep -E "Signature|TeamIdentifier|Identifier=" || true
echo "== entitlements"
codesign -d --entitlements :- "$APP" 2>/dev/null > /tmp/sahra-ent.plist || true
cat /tmp/sahra-ent.plist
grep -q "get-task-allow" /tmp/sahra-ent.plist && echo "::warning::get-task-allow present in release entitlements"
grep -q "com.apple.security.network.client" /tmp/sahra-ent.plist || { echo "::error::network.client entitlement missing"; fail=1; }
echo "== architectures"
check() {
  local bin="$1" label="$2" archs
  archs=$(lipo -archs "$bin" 2>/dev/null) || { echo "$label: (not Mach-O, skipped)"; return; }
  echo "$label: $archs"
  if [[ -n "$EXPECTED" ]]; then
    [[ "$archs" == "$EXPECTED" ]] || { echo "::error::$label is '$archs', expected single-arch $EXPECTED"; fail=1; }
  else
    [[ "$archs" == *arm64* ]] || { echo "::error::$label lacks arm64"; fail=1; }
    [[ "$archs" == *x86_64* ]] || echo "::warning::$label lacks x86_64"
  fi
}
exe=$(defaults read "$APP/Contents/Info" CFBundleExecutable)
check "$APP/Contents/MacOS/$exe" "$exe"
shopt -s nullglob
for fw in "$APP"/Contents/Frameworks/*.framework; do
  name=$(defaults read "$fw/Resources/Info" CFBundleExecutable 2>/dev/null || basename "$fw" .framework)
  check "$fw/$name" "$(basename "$fw")"
done
for lib in "$APP"/Contents/Frameworks/*.dylib; do check "$lib" "$(basename "$lib")"; done
exit $fail
