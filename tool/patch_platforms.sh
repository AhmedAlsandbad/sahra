#!/usr/bin/env bash
# Applies Sahra-specific settings to the platform folders that
# `flutter create` generates on CI.
set -euo pipefail


# ---------- macOS / iOS ----------
if [[ "$(uname)" == "Darwin" ]]; then
  PB=/usr/libexec/PlistBuddy

  for f in macos/Runner/DebugProfile.entitlements macos/Runner/Release.entitlements; do
    [[ -f "$f" ]] || continue
    $PB -c "Delete :com.apple.security.network.client" "$f" 2>/dev/null || true
    $PB -c "Add :com.apple.security.network.client bool true" "$f"
    # "Add by QR" pairing listens on the LAN for the phone form
    # (lib/data/qr_pairing.dart); without this the sandbox refuses bind.
    $PB -c "Delete :com.apple.security.network.server" "$f" 2>/dev/null || true
    $PB -c "Add :com.apple.security.network.server bool true" "$f"
    # Backup / restore: save and open a file the person picks themselves.
    $PB -c "Delete :com.apple.security.files.user-selected.read-write" "$f" 2>/dev/null || true
    $PB -c "Add :com.apple.security.files.user-selected.read-write bool true" "$f"
  done

  # Passwords (flutter_secure_storage): no keychain-access-groups entitlement
  # on purpose. Release builds are ad-hoc signed without a team/provisioning
  # profile, and a restricted entitlement there can stop the app launching.
  # If the keychain refuses, Sahra asks before going on without saving the
  # password; it never writes it to the app database.

  # IPTV panels and poster hosts are frequently plain http.
  for f in macos/Runner/Info.plist ios/Runner/Info.plist; do
    [[ -f "$f" ]] || continue
    $PB -c "Delete :NSAppTransportSecurity" "$f" 2>/dev/null || true
    $PB -c "Add :NSAppTransportSecurity dict" "$f"
    $PB -c "Add :NSAppTransportSecurity:NSAllowsArbitraryLoads bool true" "$f"
    $PB -c "Set :CFBundleDisplayName Sahra" "$f" 2>/dev/null || \
      $PB -c "Add :CFBundleDisplayName string Sahra" "$f"
  done

  # iPhone: a playlist server on the home network (e.g. http://192.168.x.x)
  # needs iOS's local network permission, and iOS shows this reason.
  if [[ -f ios/Runner/Info.plist ]]; then
    $PB -c "Delete :NSLocalNetworkUsageDescription" ios/Runner/Info.plist 2>/dev/null || true
    $PB -c "Add :NSLocalNetworkUsageDescription string Sahra needs this only to play a playlist from a server on your home network." ios/Runner/Info.plist
  fi

  # Mac: list Sahra under Entertainment (Launchpad, Finder "Applications" groups).
  if [[ -f macos/Runner/Info.plist ]]; then
    $PB -c "Set :LSApplicationCategoryType public.app-category.entertainment" macos/Runner/Info.plist 2>/dev/null || \
      $PB -c "Add :LSApplicationCategoryType string public.app-category.entertainment" macos/Runner/Info.plist
  fi

  # Release builds: don't let Xcode inject com.apple.security.get-task-allow
  # (a debugging entitlement) into the ad-hoc signature.
  if [[ -f macos/Runner/Configs/Release.xcconfig ]] && ! grep -q CODE_SIGN_INJECT_BASE_ENTITLEMENTS macos/Runner/Configs/Release.xcconfig; then
    echo 'CODE_SIGN_INJECT_BASE_ENTITLEMENTS = NO' >> macos/Runner/Configs/Release.xcconfig
  fi

  if [[ -f macos/Runner/Configs/AppInfo.xcconfig ]]; then
    sed -i '' 's/^PRODUCT_NAME = .*/PRODUCT_NAME = Sahra/' macos/Runner/Configs/AppInfo.xcconfig
  fi
fi

# ---------- macOS native bridge ----------
# Now Playing + media keys, keep-awake during playback and the blended title
# bar (Dart side: lib/platform/mac_bridge.dart). Our file is the generated
# template plus the bridge, so stop if Flutter's template ever changes shape.
MFW=macos/Runner/MainFlutterWindow.swift
if [[ -f "$MFW" ]]; then
  if ! grep -q 'RegisterGeneratedPlugins(registry: flutterViewController)' "$MFW"; then
    echo "MainFlutterWindow.swift template changed; update tool/mac_native/MainFlutterWindow.swift" >&2
    exit 1
  fi
  cp tool/mac_native/MainFlutterWindow.swift "$MFW"
fi

# ---------- iPhone ----------
# Play sound even with the ring/silent switch on silent, like other video
# apps: media_kit leaves the audio session at its default, which follows
# the switch.
AD=ios/Runner/AppDelegate.swift
if [[ -f "$AD" ]] && ! grep -q AVAudioSession "$AD"; then
  if ! grep -q 'import UIKit' "$AD" || ! grep -q ') -> Bool {' "$AD"; then
    echo "AppDelegate.swift template changed; update the audio session patch" >&2
    exit 1
  fi
  perl -0pi -e 's/import UIKit\n/import UIKit\nimport AVFoundation\n/; s/(\) -> Bool \{\n)/$1    try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)\n/' "$AD"
  grep -q 'setCategory(.playback' "$AD"
fi

# ---------- icons ----------
ICON_SET=macos/Runner/Assets.xcassets/AppIcon.appiconset
if [[ -d "$ICON_SET" ]]; then
  for n in 16 32 64 128 256 512 1024; do
    # Mac set: 824 px body on a 1024 canvas with a soft shadow, like other macOS icons.
    cp "tool/icons/mac/app_icon_${n}.png" "$ICON_SET/app_icon_${n}.png"
  done
fi
if [[ -f windows/runner/resources/app_icon.ico ]]; then
  cp tool/icons/app_icon.ico windows/runner/resources/app_icon.ico
fi

# ---------- Windows ----------
if [[ -f windows/runner/main.cpp ]]; then
  sed -i.bak 's/L"sahra"/L"Sahra"/' windows/runner/main.cpp && rm -f windows/runner/main.cpp.bak
  sed -i.bak 's/Win32Window::Size size(1280, 720);/Win32Window::Size size(1440, 900);/' windows/runner/main.cpp && rm -f windows/runner/main.cpp.bak
fi

if [[ -f windows/runner/Runner.rc ]]; then
  sed -i.bak -E \
    -e 's/VALUE "CompanyName", "[^"]*"/VALUE "CompanyName", "Sahra"/' \
    -e 's/VALUE "FileDescription", "[^"]*"/VALUE "FileDescription", "Sahra - TV, movies \& series"/' \
    -e 's/VALUE "ProductName", "[^"]*"/VALUE "ProductName", "Sahra"/' \
    -e 's/VALUE "LegalCopyright", "[^"]*"/VALUE "LegalCopyright", "Ahmed Gamal"/' \
    windows/runner/Runner.rc && rm -f windows/runner/Runner.rc.bak
fi

echo "platform patches applied"
