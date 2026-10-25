#!/usr/bin/env bash
# Applies Sahra-specific settings to the platform folders that
# `flutter create` generates on CI.
set -euo pipefail

rm -rf test

# ---------- macOS / iOS ----------
if [[ "$(uname)" == "Darwin" ]]; then
  PB=/usr/libexec/PlistBuddy

  for f in macos/Runner/DebugProfile.entitlements macos/Runner/Release.entitlements; do
    [[ -f "$f" ]] || continue
    $PB -c "Delete :com.apple.security.network.client" "$f" 2>/dev/null || true
    $PB -c "Add :com.apple.security.network.client bool true" "$f"
  done

  # IPTV panels and poster hosts are frequently plain http.
  for f in macos/Runner/Info.plist ios/Runner/Info.plist; do
    [[ -f "$f" ]] || continue
    $PB -c "Delete :NSAppTransportSecurity" "$f" 2>/dev/null || true
    $PB -c "Add :NSAppTransportSecurity dict" "$f"
    $PB -c "Add :NSAppTransportSecurity:NSAllowsArbitraryLoads bool true" "$f"
    $PB -c "Set :CFBundleDisplayName Sahra" "$f" 2>/dev/null || \
      $PB -c "Add :CFBundleDisplayName string Sahra" "$f"
  done

  if [[ -f macos/Runner/Configs/AppInfo.xcconfig ]]; then
    sed -i '' 's/^PRODUCT_NAME = .*/PRODUCT_NAME = Sahra/' macos/Runner/Configs/AppInfo.xcconfig
  fi
fi

# ---------- Windows ----------
if [[ -f windows/runner/main.cpp ]]; then
  sed -i.bak 's/L"sahra"/L"Sahra"/' windows/runner/main.cpp && rm -f windows/runner/main.cpp.bak
  sed -i.bak 's/Win32Window::Size size(1280, 720);/Win32Window::Size size(1440, 900);/' windows/runner/main.cpp && rm -f windows/runner/main.cpp.bak
fi

echo "platform patches applied"
