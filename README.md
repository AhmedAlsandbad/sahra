# Sahra | سهرة

**Sahra** is a personal IPTV player for live TV, movies and series, built with Flutter and designed for a comfortable, television-inspired experience on desktop.

**سهرة** مشغّل IPTV شخصي للقنوات المباشرة والأفلام والمسلسلات، بواجهة عربية وإنجليزية مصممة لتجربة مشاهدة مريحة.

Sahra connects to your own Xtream Codes-compatible provider. It does not include channels, subscriptions or media.

## What you can do

- **Live TV:** browse channel folders and favorites, search within a section, view the available program guide and watch multiple channels.
- **Movies and series:** explore the library, open title details, browse seasons and episodes, and resume where you left off.
- **Player:** playback powered by `media_kit` and libmpv, with audio and subtitle controls, playback progress, fullscreen, and picture-in-picture on desktop. Episodes can play the next available episode automatically.
- **Intro skipping:** use saved or available chapter timing when it exists; timing is not available for every episode.
- **Search:** search locally across your provider's channels, movies and series. Use `Ctrl+K` on Windows or `⌘+K` on macOS.
- **Your library:** favorites, recently watched items, local artwork caching and an automatic catalog refresh while the application is open. A scheduled refresh is deferred if a player is already active.
- **Themes and languages:** choose an appearance and switch between Arabic and English.
- **Optional services:** TMDB can enrich available artwork and metadata; Trakt can record supported playback activity when connected.

Provider catalogs, program guides, stream quality, episode availability and artwork vary. Sahra cannot guarantee that every stream or provider will work.

## Platforms

| Platform | Status |
| --- | --- |
| Windows | Desktop builds and installer are available in [Releases](../../releases). |
| macOS | Desktop builds are available in [Releases](../../releases). |
| Android | A phone preview is in development on a separate branch. It is not a finished or Play Store release. |
| iOS | Not currently released or verified. |

## Getting started

1. Download the Windows installer or the macOS archive from [Releases](../../releases).
2. Sign in with the server address, username and password supplied by your IPTV provider.
3. Let the initial catalog load, then browse live TV, movies and series.
4. Open **Settings** to choose a theme and language or configure optional services.

Keep provider credentials private. The application stores account settings and viewing progress locally.

## Trakt and TMDB

**Trakt:** In Settings, provide your Trakt application's Client ID and connect through the browser. For a PKCE development application, register this redirect URI exactly:

```text
http://127.0.0.1:43877/callback
```

The PKCE flow does not require a client secret. Sahra sends playback activity when it can identify the title, imports watched status and resume points from Trakt for titles with matching TMDB IDs, and keeps My List in step with your Trakt watchlist. It preserves newer local viewing progress. Existing locally watched history is not automatically uploaded.

**TMDB:** Add your own API key in Settings to enable supported metadata and artwork features. Availability depends on the provider data, matching and network access.

## Build from source

Prerequisites: Flutter, the platform build tools for your target, and Git. The repository generates platform folders during builds.

```bash
flutter create --platforms=macos,windows,ios --org app.sahra --project-name sahra .
bash tool/patch_platforms.sh
flutter pub get
flutter run -d windows
# On macOS, use: flutter run -d macos
```

The generation command includes iOS project files, but that does not mean iOS has been tested or released. Platform-specific build tools must be installed on the corresponding operating system.

GitHub Actions builds Windows and macOS on pushes to `main` and publishes their release artifacts. Pull requests run Windows analysis, targeted tests and a build. See [the build workflow](.github/workflows/build.yml) and [the verification workflow](.github/workflows/pr-check.yml).

## Privacy and responsibility

Use only services and content you are authorized to access. Some IPTV providers use unencrypted HTTP; an HTTP connection does not protect credentials or stream traffic in transit. Trakt and TMDB are optional third-party services.

## License

Sahra's source code is released under the [MIT License](LICENSE): you may use, copy, change and share it, including in your own projects, as long as the license notice stays with it.

Some bundled files keep their own terms and are not covered by the MIT License:

- **Fonts:** IBM Plex Sans Arabic is under the SIL Open Font License ([assets/fonts/IBMPlex-OFL.txt](assets/fonts/IBMPlex-OFL.txt)); the symbol font's terms are in [assets/fonts/SahraSymbols-LICENSE.txt](assets/fonts/SahraSymbols-LICENSE.txt).
- **Al Ahly crest** (`assets/al_ahly.png`, used by the Al Ahly theme): a trademark of Al Ahly Sporting Club. It is not licensed for reuse; remove or replace it in your own builds.
- **Release builds** bundle libmpv, FFmpeg and other libraries through `media_kit` and the pub packages listed in `pubspec.yaml`; each keeps its own license.

Sahra does not include, sell or point to any channels, subscriptions or media.

