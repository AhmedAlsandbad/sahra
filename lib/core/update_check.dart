import 'dart:convert';

import 'package:http/http.dart' as http;

/// Sahra's public releases. CI publishes each build as the tag `build-<n>`.
const kReleasesApi = 'https://api.github.com/repos/AhmedAlsandbad/sahra/releases/latest';
const kReleasesPage = 'https://github.com/AhmedAlsandbad/sahra/releases';

/// The newest published build and the file to download for this device.
class UpdateInfo {
  final int build;
  final String pageUrl;

  /// Direct download for this device, or null when the release has none
  /// (then the release page is offered instead).
  final String? downloadUrl;
  final String? assetName;

  /// SHA-256 of the download (64 lower-case hex digits) as GitHub reports
  /// it. The in-app installer only runs a file that matches it.
  final String? sha256;

  const UpdateInfo({required this.build, required this.pageUrl, this.downloadUrl, this.assetName, this.sha256});
}

/// `build-42` -> 42; anything else -> null.
int? buildFromTag(String? tag) {
  final m = RegExp(r'^build-(\d+)$').firstMatch((tag ?? '').trim());
  return m == null ? null : int.tryParse(m.group(1)!);
}

/// The release file for [os] ('macos' or 'windows'). Macs get the DMG for
/// their chip; Windows gets the installer.
String? assetNameFor({required String os, bool arm = true}) => switch (os) {
      'macos' => arm ? 'Sahra-macOS-arm64.dmg' : 'Sahra-macOS-intel.dmg',
      'windows' => 'Sahra-Setup.exe',
      _ => null,
    };

/// Reads GitHub's "latest release" JSON. Null when it is not a Sahra build.
UpdateInfo? parseLatestRelease(Map<String, dynamic> json, {required String os, bool arm = true}) {
  if (json['draft'] == true || json['prerelease'] == true) return null;
  final build = buildFromTag(json['tag_name'] as String?);
  if (build == null) return null;
  final page = (json['html_url'] as String?) ?? kReleasesPage;
  final want = assetNameFor(os: os, arm: arm);
  String? url;
  String? digest;
  final assets = json['assets'];
  if (want != null && assets is List) {
    for (final a in assets) {
      if (a is Map && a['name'] == want) {
        final u = a['browser_download_url'];
        if (u is String && u.startsWith('https://github.com/')) url = u;
        digest = sha256FromDigest(a['digest']);
        break;
      }
    }
  }
  return UpdateInfo(
      build: build,
      pageUrl: page,
      downloadUrl: url,
      assetName: url == null ? null : want,
      sha256: url == null ? null : digest);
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
Future<UpdateInfo?> fetchLatestRelease({required String os, bool arm = true, http.Client? client}) async {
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
