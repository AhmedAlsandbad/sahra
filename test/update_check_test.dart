import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sahra/core/update_check.dart';

Map<String, dynamic> release(
        {String tag = 'build-43',
        bool prerelease = false,
        String? name,
        String? body,
        bool windowsOnly = false}) =>
    {
      'tag_name': tag,
      'name': name,
      'body': body,
      'draft': false,
      'prerelease': prerelease,
      'html_url': 'https://github.com/AhmedAlsandbad/sahra/releases/tag/$tag',
      'assets': [
        for (final n in [
          if (!windowsOnly) ...[
            'Sahra-macOS-arm64.dmg',
            'Sahra-macOS-arm64.zip',
            'Sahra-macOS-intel.dmg',
            'Sahra-macOS-intel.zip',
          ],
          'Sahra-Setup.exe',
        ])
          {
            'name': n,
            'browser_download_url':
                'https://github.com/AhmedAlsandbad/sahra/releases/download/$tag/$n',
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

  test('picks the zip for the Mac chip, DMG as fallback, installer for Windows', () {
    final arm = parseLatestRelease(release(), os: 'macos', arm: true)!;
    expect(arm.assetName, 'Sahra-macOS-arm64.zip');
    expect(arm.downloadUrl, endsWith('/build-43/Sahra-macOS-arm64.zip'));
    expect(arm.fallbackAssetName, 'Sahra-macOS-arm64.dmg');
    expect(arm.fallbackUrl, endsWith('/build-43/Sahra-macOS-arm64.dmg'));

    final intel = parseLatestRelease(release(), os: 'macos', arm: false)!;
    expect(intel.assetName, 'Sahra-macOS-intel.zip');
    expect(intel.fallbackAssetName, 'Sahra-macOS-intel.dmg');

    final win = parseLatestRelease(release(), os: 'windows')!;
    expect(win.downloadUrl, endsWith('/build-43/Sahra-Setup.exe'));
    expect(win.fallbackUrl, isNull);
  });

  test('android and ios get no file, just the release page', () {
    for (final os in ['android', 'ios']) {
      expect(assetNameFor(os: os), isNull);
      final info = parseLatestRelease(release(), os: os)!;
      expect(info.downloadUrl, isNull);
      expect(info.assetName, isNull);
      expect(info.sha256, isNull);
      expect(info.fallbackUrl, isNull);
      expect(info.pageUrl, endsWith('/releases/tag/build-43'));
    }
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

  test('keeps the release name and a plain-text notes excerpt', () {
    final info = parseLatestRelease(
      release(
        name: 'Sahra build 43',
        body: '## What changed\n\n'
            '- **Faster** home screen\n'
            '- Fixed [the player](https://example.com/issue) stalling\n\n'
            '![shot](https://example.com/shot.png)\n'
            'See https://example.com/more for details.\n',
      ),
      os: 'macos',
    )!;
    expect(info.name, 'Sahra build 43');
    expect(info.notes, contains('What changed'));
    expect(info.notes, contains('• Faster home screen'));
    expect(info.notes, contains('• Fixed the player stalling'));
    expect(info.notes, isNot(contains('#')));
    expect(info.notes, isNot(contains('**')));
    expect(info.notes, isNot(contains('http')));
    expect(info.notes, isNot(contains('shot.png')));
  });

  test('notes excerpt caps at about 400 chars on a word boundary', () {
    final body = List.filled(120, 'word').join(' ');
    final notes = notesExcerpt(body)!;
    expect(notes.length, lessThanOrEqualTo(401));
    expect(notes, endsWith('…'));
    expect(notes, isNot(contains('wor…')));
    expect(notesExcerpt('short notes'), 'short notes');
    expect(notesExcerpt(''), isNull);
    expect(notesExcerpt(null), isNull);
    expect(notesExcerpt('## \n\n---\n'), isNull);
  });

  test('missing name and body stay null', () {
    final info = parseLatestRelease(release(name: '  '), os: 'windows')!;
    expect(info.name, isNull);
    expect(info.notes, isNull);
  });

  test('bundle path comes from the executable inside the .app', () {
    expect(bundlePathFromExecutable('/Applications/Sahra.app/Contents/MacOS/Sahra'),
        '/Applications/Sahra.app');
    expect(
      bundlePathFromExecutable('/Users/mo/Applications/Sahra.app/Contents/MacOS/sahra'),
      '/Users/mo/Applications/Sahra.app',
    );
    expect(bundlePathFromExecutable('/usr/local/bin/sahra'), isNull);
    expect(bundlePathFromExecutable('/Applications/Sahra.app/Contents/Frameworks/x'), isNull);
    expect(bundlePathFromExecutable('Sahra'), isNull);
    expect(bundlePathFromExecutable(''), isNull);
  });

  test('fetch returns null when GitHub fails', () async {
    final down = MockClient((_) async => http.Response('nope', 503));
    expect(await fetchLatestRelease(os: 'macos', client: down), isNull);
    final ok = MockClient((_) async => http.Response(jsonEncode(release()), 200));
    expect((await fetchLatestRelease(os: 'macos', client: ok))!.build, 43);
  });

  const atom = '''
<feed><entry>
<id>tag:github.com,2008:Repository/1/build-62</id>
<link rel="alternate" type="text/html" href="https://github.com/AhmedAlsandbad/sahra/releases/tag/build-62"/>
<title>Sahra 1.3.0 (build 62)</title>
<content type="html">&lt;p&gt;Faster &amp;amp; smoother.&lt;/p&gt;</content>
</entry></feed>''';

  test('atom feed parses to deterministic asset urls, no digest', () {
    final info = parseReleasesAtom(atom, os: 'macos', arm: true)!;
    expect(info.build, 62);
    expect(info.name, 'Sahra 1.3.0 (build 62)');
    expect(info.downloadUrl,
        'https://github.com/AhmedAlsandbad/sahra/releases/download/build-62/Sahra-macOS-arm64.zip');
    expect(info.fallbackUrl, endsWith('Sahra-macOS-arm64.dmg'));
    expect(info.sha256, isNull);
    expect(info.notes, contains('Faster'));
  });

  test('rate-limited API falls back to the atom feed', () async {
    final client = MockClient((req) async => req.url.path.endsWith('.atom')
        ? http.Response(atom, 200)
        : http.Response('rate limited', 403,
            headers: {'x-ratelimit-remaining': '0'}));
    final r = await fetchLatestReleaseResult(os: 'windows', client: client);
    expect(r.info!.build, 62);
    expect(r.error, isNull);
  });

  test('failure keeps its specific kind for the UI', () async {
    final client = MockClient((_) async => http.Response('nope', 403,
        headers: {'x-ratelimit-remaining': '0'}));
    final r = await fetchLatestReleaseResult(os: 'windows', client: client);
    expect(r.info, isNull);
    expect(r.error, UpdateCheckError.rateLimited);
    expect(describeUpdateError(r.error, ar: false), contains('rate-limiting'));
    expect(describeUpdateError(r.error, ar: true), contains('GitHub'));
  });

  test('in-app install needs file + checksum + a self-install path', () {
    UpdateInfo info({String? url, String? sha}) => UpdateInfo(
        build: 63, pageUrl: 'https://example.com', downloadUrl: url, sha256: sha);
    const url = 'https://github.com/x/Sahra-Setup.exe';
    final sha = 'ab' * 32;
    bool inApp(UpdateInfo i,
            {bool win = false, bool mac = false, bool self = false}) =>
        updateInstallsInApp(i,
            isWindows: win, isMacOS: mac, macCanSelfInstall: self);
    // Windows with a verified file: in-app. Without checksum (Atom
    // fallback) or without a file: browser, whatever the platform.
    expect(inApp(info(url: url, sha: sha), win: true), isTrue);
    expect(inApp(info(url: url), win: true), isFalse);
    expect(inApp(info(sha: sha), win: true), isFalse);
    // Mac only when it can replace its own bundle.
    expect(inApp(info(url: url, sha: sha), mac: true, self: true), isTrue);
    expect(inApp(info(url: url, sha: sha), mac: true), isFalse);
    expect(inApp(info(url: url), mac: true, self: true), isFalse);
    // Other platforms never install in-app.
    expect(inApp(info(url: url, sha: sha)), isFalse);
  });

  test('a Windows-only release is no update for a Mac', () {
    final mac = parseLatestRelease(release(windowsOnly: true), os: 'macos')!;
    expect(mac.hasFileForThisComputer, isFalse);
    expect(mac.downloadUrl, isNull);
    final win = parseLatestRelease(release(windowsOnly: true), os: 'windows')!;
    expect(win.hasFileForThisComputer, isTrue);
    expect(parseLatestRelease(release(), os: 'macos')!.hasFileForThisComputer, isTrue);
    // iOS and Android only ever get the page, so they keep being told.
    expect(parseLatestRelease(release(windowsOnly: true), os: 'ios')!.hasFileForThisComputer, isTrue);
  });
}
