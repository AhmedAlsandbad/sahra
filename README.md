# Sahra (سهرة)

Personal, fast Xtream IPTV player — Netflix-style UI for macOS, Windows (and iOS next).

## Features (v0.1)
- Xtream login; full catalog cached locally (SQLite) and refreshed in the background every 12h
- Instant global search (FTS5, Arabic-aware) — `Ctrl/⌘ + K` from anywhere
- Home: HD billboard, Continue watching, favorites, recently added, top rated
- Movie & series details, seasons, episode list with progress, mark watched
- Player (libmpv via media_kit): resume, saves every 10s + on pause/close, auto next episode
- Skip intro (learned per show), Up-next button in the last 45s
- Trakt: device-code login + automatic scrobbling
- TMDB (optional key): HD backdrops, title logos, cast photos, "More like this" from your own library
- Arabic (RTL) + English

## Build
CI (`.github/workflows/build.yml`) generates platform folders, patches them
(`tool/patch_platforms.sh`) and uploads `Sahra-Windows.zip` / `Sahra-macOS.zip` as artifacts.

Local:
```bash
flutter create --platforms=macos,windows,ios --org app.sahra --project-name sahra .
bash tool/patch_platforms.sh
flutter run -d macos   # or windows
```
