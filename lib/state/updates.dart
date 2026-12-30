import 'dart:async';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:url_launcher/url_launcher.dart';

import '../core/app_version.dart';
import '../core/update_check.dart';
import 'app_state.dart';

/// Checks GitHub for a newer Sahra build and installs it, only ever
/// after the person taps Install.
///
/// Windows downloads the installer inside the app, verifies its
/// SHA-256 against GitHub's, starts it and closes Sahra so the files
/// can be replaced.
///
/// macOS does the same with the release zip when it can: download,
/// verify, unzip with ditto, then a detached script waits for Sahra
/// to exit, swaps the bundle in place, clears quarantine and
/// relaunches. The catch is the App Sandbox (network.client +
/// user-selected files only): a bundle in /Applications is normally
/// not writable from inside the sandbox, and the swap script inherits
/// the same sandbox, so [macCanSelfInstall] probes the bundle's parent
/// folder first. When the probe fails the DMG opens in the browser
/// instead and the person drags Sahra into Applications by hand.
///
/// Android and iOS have no in-app install (no APK in the releases, and
/// iOS cannot install an IPA from inside the app): the release page
/// opens in the browser.
class Updates {
  Updates._();
  static final instance = Updates._();

  /// The newer build found by the last check, if any.
  final ValueNotifier<UpdateInfo?> available = ValueNotifier(null);

  /// Download progress (0..1) while an update downloads in-app.
  final ValueNotifier<double?> progress = ValueNotifier(null);

  static const _checkEvery = Duration(days: 30);

  String? get _os => Platform.isMacOS
      ? 'macos'
      : Platform.isWindows
          ? 'windows'
          : Platform.isAndroid
              ? 'android'
              : Platform.isIOS
                  ? 'ios'
                  : null;
  bool get supported => _os != null;
  bool get isLocalBuild => kAppBuild.trim().isEmpty;

  String? _kv(String k) => AppState.instance.accounts.global.getKv(k);
  void _setKv(String k, String? v) => AppState.instance.accounts.global.setKv(k, v);

  /// On by default, but only once a month (see [_checkEvery]); the
  /// manual Settings check works anytime regardless.
  bool get autoCheck => _kv('update_auto') != '0';
  set autoCheck(bool on) => _setKv('update_auto', on ? '1' : '0');

  /// Asks GitHub now. Returns the newer build, or null when this one is
  /// the newest or GitHub could not be reached ([reached] tells which).
  Future<({UpdateInfo? newer, bool reached, UpdateCheckError? error, int? status})>
      check() async {
    final os = _os;
    if (os == null) return (newer: null, reached: false, error: null, status: null);
    final r = await fetchLatestReleaseResult(os: os, arm: Abi.current() == Abi.macosArm64);
    final info = r.info;
    // A local build (no build number) still gets told what the latest
    // release is, with the page offered, instead of a dead end.
    // A release without this computer's files is reached but not offered.
    final newer = info != null &&
            info.hasFileForThisComputer &&
            (isLocalBuild || isNewerBuild(info.build, kAppBuild))
        ? info
        : null;
    available.value = isLocalBuild ? null : newer;
    return (newer: newer, reached: info != null, error: r.error, status: r.status);
  }

  /// Opens the releases page in the browser; false when even that fails.
  Future<bool> openReleasesPage() =>
      launchUrl(Uri.parse(kReleasesPage), mode: LaunchMode.externalApplication);

  /// At launch: wait a little, check at most once a month, and return a
  /// newer build to offer once nothing is playing. Null when there is
  /// nothing to offer, or the person skipped that build.
  Future<UpdateInfo?> checkOnLaunch() async {
    if (!supported || isLocalBuild || !autoCheck) return null;
    final now = DateTime.now().millisecondsSinceEpoch;
    final last = int.tryParse(_kv('update_last') ?? '') ?? 0;
    if (now - last < _checkEvery.inMilliseconds) return null;
    await Future<void>.delayed(const Duration(seconds: 10));
    final result = await check();
    // Only a check that reached GitHub counts: offline at launch tries
    // again next launch instead of waiting a month.
    if (result.reached) _setKv('update_last', '$now');
    final newer = result.newer;
    if (newer == null || _kv('update_skip') == '${newer.build}') return null;
    while (AppState.instance.isPlaying) {
      await Future<void>.delayed(const Duration(minutes: 1));
    }
    // The wait can be long: the person may have skipped this build
    // (or turned auto-check off) from Settings meanwhile.
    if (!autoCheck || _kv('update_skip') == '${newer.build}') return null;
    return newer;
  }

  /// "Skip this version": no more launch prompts until a newer one.
  void skip(UpdateInfo info) => _setKv('update_skip', '${info.build}');

  /// Why the last [install] failed, when it was the file check.
  UpdateError? lastError;

  /// True when the last [install] started an in-app install that closes
  /// (and on macOS relaunches) Sahra itself, so the dialog stays up
  /// instead of closing as if a browser download had started.
  bool installWillRestart = false;

  bool? _macCanSelfInstall;

  /// Whether this Mac copy can replace its own bundle: running from an
  /// .app whose parent folder is writable from inside the sandbox.
  /// Probed by creating and deleting a scratch file there; the usual
  /// /Applications install fails the probe and takes the DMG path.
  bool get macCanSelfInstall {
    if (!Platform.isMacOS) return false;
    final cached = _macCanSelfInstall;
    if (cached != null) return cached;
    var ok = false;
    final bundle = bundlePathFromExecutable(Platform.resolvedExecutable);
    if (bundle != null) {
      final probe = File(p.join(p.dirname(bundle), '.sahra-update-probe-$pid'));
      try {
        probe.createSync(exclusive: true);
        probe.deleteSync();
        ok = true;
      } catch (_) {
        try {
          if (probe.existsSync()) probe.deleteSync();
        } catch (_) {}
      }
    }
    return _macCanSelfInstall = ok;
  }

  Future<bool>? _installFlight;

  /// Gets [info] onto this device. Returns false when it could not start.
  /// Single-flight: a second call while one is running joins it
  /// instead of starting a second download/installer.
  Future<bool> install(UpdateInfo info) {
    final flight = _installFlight;
    if (flight != null) return flight;
    late final Future<bool> f;
    f = _install(info).whenComplete(() {
      if (identical(_installFlight, f)) _installFlight = null;
    });
    return _installFlight = f;
  }

  Future<bool> _install(UpdateInfo info) async {
    lastError = null;
    installWillRestart = false;
    final url = info.downloadUrl;
    if (url == null) {
      // No file for this device (Android/iOS): the release page.
      return launchUrl(Uri.parse(info.pageUrl), mode: LaunchMode.externalApplication);
    }
    if (Platform.isWindows) return _installWindows(info, url);
    if (Platform.isMacOS) return _installMac(info, url);
    return launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
  }

  Future<bool> _installWindows(UpdateInfo info, String url) async {
    // No checksum from GitHub: don't run anything, open the release page.
    if (info.sha256 == null) {
      return launchUrl(Uri.parse(info.pageUrl), mode: LaunchMode.externalApplication);
    }
    final got = await _downloadVerified(info, url, fallbackName: 'Sahra-Setup.exe');
    if (got == null) return false;
    try {
      // /SILENT (not CI's /VERYSILENT) so the person sees installer
      // progress; no message boxes, and no restart of the machine.
      await Process.start(
        got.file.path,
        const ['/SILENT', '/SUPPRESSMSGBOXES', '/NORESTART'],
        mode: ProcessStartMode.detached,
      );
    } catch (_) {
      return false;
    }
    installWillRestart = true;
    // The installer replaces Sahra's files, so Sahra steps aside.
    Timer(const Duration(milliseconds: 600), () => exit(0));
    return true;
  }

  Future<bool> _installMac(UpdateInfo info, String url) async {
    // Sandboxed away from its own bundle, or no checksum to verify
    // against: the DMG in the browser, drag into Applications by hand.
    if (!macCanSelfInstall || info.sha256 == null) {
      return launchUrl(Uri.parse(info.fallbackUrl ?? info.pageUrl),
          mode: LaunchMode.externalApplication);
    }
    final bundle = bundlePathFromExecutable(Platform.resolvedExecutable)!;
    final got = await _downloadVerified(info, url, fallbackName: 'Sahra-macOS.zip');
    if (got == null) return false;
    try {
      final extracted = Directory(p.join(got.dir.path, 'extracted'));
      await extracted.create();
      final unzip =
          await Process.run('/usr/bin/ditto', ['-x', '-k', got.file.path, extracted.path]);
      if (unzip.exitCode != 0) return false;
      Directory? newApp;
      await for (final e in extracted.list()) {
        if (e is Directory && e.path.endsWith('.app')) {
          newApp = e;
          break;
        }
      }
      if (newApp == null) return false;
      // The swap cannot happen while Sahra is running from the bundle
      // being replaced, so a detached script waits for this process to
      // exit, moves the old bundle aside, dittoes the new one in,
      // clears quarantine, relaunches, and only then drops the old
      // copy (restoring it if the copy failed). Paths travel as
      // arguments, never interpolated into the script.
      final script = File(p.join(got.dir.path, 'swap.sh'));
      await script.writeAsString(_macSwapScript);
      await Process.start(
        '/bin/sh',
        [script.path, newApp.path, bundle, '$pid'],
        mode: ProcessStartMode.detached,
      );
    } catch (_) {
      return false;
    }
    installWillRestart = true;
    Timer(const Duration(milliseconds: 600), () => exit(0));
    return true;
  }

  /// Downloads [url] into a fresh temp folder, hashing as it goes, and
  /// keeps it only when it is exactly the file GitHub published
  /// ([UpdateInfo.sha256]); a mismatch deletes the folder and sets
  /// [lastError] to [UpdateError.checksum]. Null on any failure.
  Future<({File file, Directory dir})?> _downloadVerified(
    UpdateInfo info,
    String url, {
    required String fallbackName,
  }) async {
    final want = info.sha256;
    if (want == null) return null;
    final client = http.Client();
    Directory? dir;
    IOSink? sink;
    try {
      progress.value = 0;
      // A hung connection must not leave the dialog spinning forever:
      // 30s to first byte, then 30s without a chunk (a slow but
      // moving download of a large installer is fine).
      final res = await client
          .send(http.Request('GET', Uri.parse(url)))
          .timeout(const Duration(seconds: 30));
      if (res.statusCode != 200) return null;
      dir = await Directory.systemTemp.createTemp('sahra-update-');
      final file = File(p.join(dir.path, info.assetName ?? fallbackName));
      sink = file.openWrite();
      final digest = _DigestSink();
      final hasher = crypto.sha256.startChunkedConversion(digest);
      final total = res.contentLength ?? 0;
      var got = 0;
      await for (final chunk in res.stream.timeout(const Duration(seconds: 30))) {
        sink.add(chunk);
        hasher.add(chunk);
        got += chunk.length;
        if (total > 0) progress.value = got / total;
      }
      await sink.close();
      sink = null;
      hasher.close();
      if ((total > 0 && got != total) || digest.value?.toString() != want) {
        lastError = UpdateError.checksum;
        try {
          await dir.delete(recursive: true);
        } catch (_) {}
        return null;
      }
      return (file: file, dir: dir);
    } catch (_) {
      try {
        await sink?.close();
      } catch (_) {}
      try {
        await dir?.delete(recursive: true);
      } catch (_) {}
      return null;
    } finally {
      client.close();
      progress.value = null;
    }
  }
}

/// $1 = new .app, $2 = installed .app to replace, $3 = Sahra's pid.
const _macSwapScript = r'''
#!/bin/sh
new_app="$1"
bundle="$2"
pid="$3"
while kill -0 "$pid" 2>/dev/null; do sleep 0.3; done
backup="$bundle.old-$$"
rm -rf "$backup"
mv "$bundle" "$backup" || exit 1
if /usr/bin/ditto "$new_app" "$bundle"; then
  xattr -dr com.apple.quarantine "$bundle" 2>/dev/null
  rm -rf "$backup"
else
  rm -rf "$bundle"
  mv "$backup" "$bundle"
fi
open "$bundle"
''';

enum UpdateError { checksum }

class _DigestSink implements Sink<crypto.Digest> {
  crypto.Digest? value;
  @override
  void add(crypto.Digest data) => value = data;
  @override
  void close() {}
}
