import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sahra/core/update_check.dart';

Map<String, dynamic> release({String tag = 'build-43', bool prerelease = false}) => {
      'tag_name': tag,
      'draft': false,
      'prerelease': prerelease,
      'html_url': 'https://github.com/AhmedAlsandbad/sahra/releases/tag/$tag',
      'assets': [
        for (final n in ['Sahra-macOS-arm64.dmg', 'Sahra-macOS-intel.dmg', 'Sahra-Setup.exe'])
          {
            'name': n,
            'browser_download_url': 'https://github.com/AhmedAlsandbad/sahra/releases/download/$tag/$n',
            'digest': 'sha256:${'AB' * 32}',
          },
      ],
    };

void main() {
  test('reads the build number from the tag', () {
    expect(buildFromTag('build-42'), 42);
    expect(buildFromTag('v1.0'), isNull);
    expect(buildFromTag(null), isNull);
  });

  test('picks the DMG for the Mac chip and the installer for Windows', () {
    expect(parseLatestRelease(release(), os: 'macos', arm: true)!.assetName, 'Sahra-macOS-arm64.dmg');
    expect(parseLatestRelease(release(), os: 'macos', arm: false)!.assetName, 'Sahra-macOS-intel.dmg');
    expect(parseLatestRelease(release(), os: 'windows')!.downloadUrl, endsWith('/build-43/Sahra-Setup.exe'));
  });

  test('a prerelease or a non-build tag is ignored', () {
    expect(parseLatestRelease(release(prerelease: true), os: 'macos'), isNull);
    expect(parseLatestRelease(release(tag: 'v2'), os: 'macos'), isNull);
  });

  test('only a higher build counts as newer, and a local build never asks', () {
    expect(isNewerBuild(43, '42'), isTrue);
    expect(isNewerBuild(42, '42'), isFalse);
    expect(isNewerBuild(43, ''), isFalse);
  });

  test('takes the SHA-256 GitHub reports for the chosen file', () {
    final info = parseLatestRelease(release(tag: 'build-60'), os: 'windows')!;
    expect(info.sha256, 'ab' * 32);
    expect(sha256FromDigest('sha256:${'0' * 64}'), '0' * 64);
    expect(sha256FromDigest('md5:abc'), isNull);
    expect(sha256FromDigest('sha256:short'), isNull);
    expect(sha256FromDigest(null), isNull);
  });

  test('fetch returns null when GitHub fails', () async {
    final down = MockClient((_) async => http.Response('nope', 503));
    expect(await fetchLatestRelease(os: 'macos', client: down), isNull);
    final ok = MockClient((_) async => http.Response(jsonEncode(release()), 200));
    expect((await fetchLatestRelease(os: 'macos', client: ok))!.build, 43);
  });
}
