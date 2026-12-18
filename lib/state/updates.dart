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

/// Checks GitHub for a newer Sahra build and installs it.
///
/// macOS builds run in the App Sandbox, so the Mac version downloads the
/// new DMG in the browser (one click), then you drag Sahra into
/// Applications. Windows downloads the installer inside the app, starts
/// it and closes Sahra so the files can be replaced.
class Updates {
  Updates._();
  static final instance = Updates._();

  /// The newer build found by the last check, if any.
  final ValueNotifier<UpdateInfo?> available = ValueNotifier(null);

  /// Download progress (0..1) while the Windows installer downloads.
  final ValueNotifier<double?> progress = ValueNotifier(null);

  static const _checkEvery = Duration(hours: 6);

  String? get _os => Platform.isMacOS ? 'macos' : (Platform.isWindows ? 'windows' : null);
  bool get supported => _os != null;
  bool get isLocalBuild => kAppBuild.trim().isEmpty;

  String? _kv(String k) => AppState.instance.accounts.global.getKv(k);
  void _setKv(String k, String? v) => AppState.instance.accounts.global.setKv(k, v);

  bool get autoCheck => _kv('update_auto') != '0';
  set autoCheck(bool on) => _setKv('update_auto', on ? '1' : '0');

  /// Asks GitHub now. Returns the newer build, or null when this one is
  /// the newest or GitHub could not be reached ([reached] tells which).
  Future<({UpdateInfo? newer, bool reached})> check() async {
    final os = _os;
    if (os == null) return (newer: null, reached: false);
    final info = await fetchLatestRelease(os: os, arm: Abi.current() == Abi.macosArm64);
    final newer = info != null && isNewerBuild(info.build, kAppBuild) ? info : null;
    available.value = newer;
    return (newer: newer, reached: info != null);
  }

  /// At launch: wait a little, check at most every 6 hours, and return a
  /// newer build to offer once nothing is playing. Null when there is
  /// nothing to offer, or the person skipped that build.
  Future<UpdateInfo?> checkOnLaunch() async {
    if (!supported || isLocalBuild || !autoCheck) return null;
    final now = DateTime.now().millisecondsSinceEpoch;
    final last = int.tryParse(_kv('update_last') ?? '') ?? 0;
    if (now - last < _checkEvery.inMilliseconds) return null;
    await Future<void>.delayed(const Duration(seconds: 10));
    _setKv('update_last', '$now');
    final newer = (await check()).newer;
    if (newer == null || _kv('update_skip') == '${newer.build}') return null;
    while (AppState.instance.isPlaying) {
      await Future<void>.delayed(const Duration(minutes: 1));
    }
    return newer;
  }

  /// "Skip this version": no more launch prompts until a newer one.
  void skip(UpdateInfo info) => _setKv('update_skip', '${info.build}');

  /// Why the last [install] failed, when it was the file check.
  UpdateError? lastError;

  /// Gets [info] onto this device. Returns false when it could not start.
  Future<bool> install(UpdateInfo info) async {
    lastError = null;
    final url = info.downloadUrl;
    if (url == null) {
      return launchUrl(Uri.parse(info.pageUrl), mode: LaunchMode.externalApplication);
    }
    if (!Platform.isWindows) {
      return launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
    }
    // No checksum from GitHub: don't run anything, open the release page.
    final want = info.sha256;
    if (want == null) {
      return launchUrl(Uri.parse(info.pageUrl), mode: LaunchMode.externalApplication);
    }
    final client = http.Client();
    try {
      progress.value = 0;
      final res = await client.send(http.Request('GET', Uri.parse(url)));
      if (res.statusCode != 200) return false;
      final dir = await Directory.systemTemp.createTemp('sahra-update-');
      final file = File(p.join(dir.path, info.assetName ?? 'Sahra-Setup.exe'));
      final sink = file.openWrite();
      final digest = _DigestSink();
      final hasher = crypto.sha256.startChunkedConversion(digest);
      final total = res.contentLength ?? 0;
      var got = 0;
      await for (final chunk in res.stream) {
        sink.add(chunk);
        hasher.add(chunk);
        got += chunk.length;
        if (total > 0) progress.value = got / total;
      }
      await sink.close();
      hasher.close();
      // Only run the installer when it is exactly the file GitHub published.
      if ((total > 0 && got != total) || digest.value?.toString() != want) {
        try {
          await dir.delete(recursive: true);
        } catch (_) {}
        lastError = UpdateError.checksum;
        return false;
      }
      await Process.start(file.path, const ['/SP-'], mode: ProcessStartMode.detached);
      // The installer replaces Sahra's files, so Sahra steps aside.
      Timer(const Duration(milliseconds: 600), () => exit(0));
      return true;
    } catch (_) {
      return false;
    } finally {
      client.close();
      progress.value = null;
    }
  }
}

enum UpdateError { checksum }

class _DigestSink implements Sink<crypto.Digest> {
  crypto.Digest? value;
  @override
  void add(crypto.Digest data) => value = data;
  @override
  void close() {}
}
