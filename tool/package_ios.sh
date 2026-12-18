#!/usr/bin/env bash
# Wraps the unsigned iPhone build in an .ipa for sideloading.
# Sideloading tools (Sideloadly, AltStore) sign it with the person's own
# free Apple ID; an app signed that way opens for 7 days, then needs
# installing again from the Mac.
set -euo pipefail
OUT="${1:-Sahra-iOS.ipa}"
APP=build/ios/iphoneos/Runner.app
[[ -d "$APP" ]] || { echo "missing $APP (run flutter build ios --no-codesign first)" >&2; exit 1; }
# Must be a device build, not the simulator.
file "$APP/Runner" | grep -q arm64 || { echo "Runner is not an arm64 device binary" >&2; exit 1; }
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
mkdir -p "$STAGE/Payload"
ditto "$APP" "$STAGE/Payload/Runner.app"
( cd "$STAGE" && zip -qry "$OLDPWD/$OUT" Payload )
/usr/libexec/PlistBuddy -c "Print :CFBundleDisplayName" "$APP/Info.plist"
/usr/libexec/PlistBuddy -c "Print :NSAppTransportSecurity:NSAllowsArbitraryLoads" "$APP/Info.plist"
ls -lh "$OUT"
