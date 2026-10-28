#!/usr/bin/env python3
"""Apply the Android settings needed by the existing IPTV providers."""
from pathlib import Path

manifest = Path("android/app/src/main/AndroidManifest.xml")
text = manifest.read_text(encoding="utf-8")
permission = '<uses-permission android:name="android.permission.INTERNET" />'
if permission not in text:
    text = text.replace("<application", permission + "\n    <application", 1)
if "android:usesCleartextTraffic=" not in text:
    text = text.replace("<application", '<application android:usesCleartextTraffic="true"', 1)
text = text.replace('android:label="sahra"', 'android:label="Sahra"')
manifest.write_text(text, encoding="utf-8")
