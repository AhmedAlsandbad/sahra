import 'dart:convert';

import 'package:http/http.dart' as http;

/// Sahra's public releases. CI publishes each build as the tag `build-<n>`.
const kReleasesApi = 'https://api.github.com/repos/AhmedAlsandbad/sahra/releases/latest';
const kReleasesPage = 'https://github.com/AhmedAlsandbad/sahra/releases';

/// The newest published build and the file to download for this device.
class UpdateInfo {
  final int build;
  final String pageUrl;

  /// The release title GitHub shows (the `name` field), when it has one.
  final String? name;

  /// Plain-text excerpt of the release notes, capped for the dialog.
  final String? notes;

  /// Direct download for this device, or null when the release has none
  /// (then the release page is offered instead).
  final String? downloadUrl;
  final String? assetName;

  /// SHA-256 of the download (64 lower-case hex digits) as GitHub reports
  /// it. The in-app installer only runs a file that matches it.
  final String? sha256;

  /// Browser fallback when the in-app install cannot run: on macOS the
  /// DMG for this chip (drag Sahra into Applications by hand).
  final String? fallbackUrl;
  final String? fallbackAssetName;

  const UpdateInfo({
    required this.build,
    required this.pageUrl,
    this.name,
    this.notes,
    this.downloadUrl,
    this.assetName,
    this.sha256,
    this.fallbackUrl,
    this.fallbackAssetName,
  });
}

/// `build-42` -> 42; anything else -> null.
int? buildFromTag(String? tag) {
  final m = RegExp(r'^build-(\d+)$').firstMatch((tag ?? '').trim());
  return m == null ? null : int.tryParse(m.group(1)!);
}

/// The release file for [os] to install in-app. Macs get the zip for
/// their chip (unzipped and swapped in place); Windows gets the
/// installer. Android has no APK in the releases and iOS cannot install
/// the IPA from inside the app, so both get null and the release page
/// is offered instead.
String? assetNameFor({required String os, bool arm = true}) => switch (os) {
      'macos' => arm ? 'Sahra-macOS-arm64.zip' : 'Sahra-macOS-intel.zip',
      'windows' => 'Sahra-Setup.exe',
      _ => null, // android, ios: page fallback, see above
    };

/// The by-hand download for [os] when the in-app install cannot run:
/// the DMG for this Mac's chip. Null elsewhere (the page is the fallback).
String? fallbackAssetNameFor({required String os, bool arm = true}) => switch (os) {
      'macos' => arm ? 'Sahra-macOS-arm64.dmg' : 'Sahra-macOS-intel.dmg',
      _ => null,
    };

/// Release-notes markdown -> a short plain-text excerpt for the dialog:
/// headings, emphasis, links and list markers stripped, blank lines
/// collapsed, capped at about [cap] characters on a word boundary.
/// Null when there is nothing to show.
String? notesExcerpt(String? body, {int cap = 400}) {
  if (body == null) return null;
  var text = body.replaceAll('\r\n', '\n');
  // Fenced code blocks and images carry nothing readable here.
  text = text.replaceAll(RegExp(r'```[\s\S]*?```'), '');
  text = text.replaceAll(RegExp(r'!\[[^\]]*\]\([^)]*\)'), '');
  // Links keep their label; bare URLs and HTML tags go.
  text = text.replaceAllMapped(RegExp(r'\[([^\]]+)\]\([^)]*\)'), (m) => m.group(1)!);
  text = text.replaceAll(RegExp(r'https?://\S+'), '');
  text = text.replaceAll(RegExp(r'<[^>]+>'), '');
  final lines = <String>[];
  for (final raw in text.split('\n')) {
    var line = raw.trim();
    if (RegExp(r'^(-{3,}|\*{3,}|_{3,})$').hasMatch(line)) continue; // rule
    line = line.replaceFirst(RegExp(r'^#{1,6}(\s+|$)'), ''); // heading
    line = line.replaceFirst(RegExp(r'^>\s?'), ''); // quote
    line = line.replaceFirst(RegExp(r'^[-*+]\s+'), '• '); // bullet
    line = line.replaceFirst(RegExp(r'^\d+[.)]\s+'), ''); // numbered list
    line = line.replaceAll('**', '').replaceAll('__', '').replaceAll('`', '');
    line = line.replaceAllMapped(RegExp(r'(?<!\w)\*([^*\n]+)\*(?!\w)'), (m) => m.group(1)!);
    line = line.replaceAll(RegExp(r'[ \t]+'), ' ').trim();
    if (line.isEmpty) {
      if (lines.isNotEmpty && lines.last.isNotEmpty) lines.add('');
    } else {
      lines.add(line);
    }
  }
  while (lines.isNotEmpty && lines.last.isEmpty) {
    lines.removeLast();
  }
  var out = lines.join('\n').trim();
  if (out.isEmpty) return null;
  if (out.length > cap) {
    out = out.substring(0, cap);
    final cut = out.lastIndexOf(RegExp(r'\s'));
    if (cut > cap ~/ 2) out = out.substring(0, cut);
    out = '${out.trimRight()}…';
  }
  return out;
}

/// `/Applications/Sahra.app/Contents/MacOS/Sahra` -> `/Applications/Sahra.app`.
/// Null when [executable] is not inside an app bundle (a bare binary, a
/// test runner), so the caller falls back instead of replacing anything.
String? bundlePathFromExecutable(String executable) {
  final parts = executable.split('/');
  // …/<Name>.app/Contents/MacOS/<binary>
  if (parts.length < 4) return null;
  final macos = parts[parts.length - 2];
  final contents = parts[parts.length - 3];
  final bundle = parts[parts.length - 4];
  if (macos != 'MacOS' ||
      contents != 'Contents' ||
      !bundle.endsWith('.app') ||
      bundle.length <= 4) {
    return null;
  }
  final path = parts.sublist(0, parts.length - 3).join('/');
  return path.isEmpty ? null : path;
}

/// Reads GitHub's "latest release" JSON. Null when it is not a Sahra build.
UpdateInfo? parseLatestRelease(Map<String, dynamic> json, {required String os, bool arm = true}) {
  if (json['draft'] == true || json['prerelease'] == true) return null;
  final build = buildFromTag(json['tag_name'] as String?);
  if (build == null) return null;
  final page = (json['html_url'] as String?) ?? kReleasesPage;
  final want = assetNameFor(os: os, arm: arm);
  final fallbackWant = fallbackAssetNameFor(os: os, arm: arm);
  String? url;
  String? digest;
  String? fallbackUrl;
  final assets = json['assets'];
  if (assets is List) {
    for (final a in assets) {
      if (a is! Map) continue;
      final u = a['browser_download_url'];
      final ok = u is String && u.startsWith('https://github.com/');
      if (want != null && a['name'] == want && ok) {
        url = u;
        digest = sha256FromDigest(a['digest']);
      } else if (fallbackWant != null && a['name'] == fallbackWant && ok) {
        fallbackUrl = u;
      }
    }
  }
  final rawName = (json['name'] as String?)?.trim();
  return UpdateInfo(
    build: build,
    pageUrl: page,
    name: (rawName == null || rawName.isEmpty) ? null : rawName,
    notes: notesExcerpt(json['body'] as String?),
    downloadUrl: url,
    assetName: url == null ? null : want,
    sha256: url == null ? null : digest,
    fallbackUrl: fallbackUrl,
    fallbackAssetName: fallbackUrl == null ? null : fallbackWant,
  );
}

/// GitHub's asset digest `sha256:<hex>` -> the hex; anything else -> null.
String? sha256FromDigest(Object? digest) {
  if (digest is! String) return null;
  final m = RegExp(r'^sha256:([0-9a-fA-F]{64})$').firstMatch(digest.trim());
  return m?.group(1)!.toLowerCase();
}

/// True when [latest] is newer than the running build. A local build
/// (no build number) never asks to update.
bool isNewerBuild(int latest, String currentBuild) {
  final now = int.tryParse(currentBuild.trim());
  return now != null && latest > now;
}

/// Asks GitHub for the newest build. Null on any network or format error.
Future<UpdateInfo?> fetchLatestRelease(
    {required String os, bool arm = true, http.Client? client}) async {
  final c = client ?? http.Client();
  try {
    final res = await c.get(Uri.parse(kReleasesApi), headers: const {
      'Accept': 'application/vnd.github+json',
      'User-Agent': 'Sahra',
    }).timeout(const Duration(seconds: 12));
    if (res.statusCode != 200) return null;
    final j = jsonDecode(res.body);
    return j is Map<String, dynamic> ? parseLatestRelease(j, os: os, arm: arm) : null;
  } catch (_) {
    return null;
  } finally {
    if (client == null) c.close();
  }
}
