import 'dart:async';
import 'dart:convert';
import 'dart:io' show SocketException;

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

  /// False when the release lists its files and none is for this
  /// computer (a build whose Mac part couldn't get a Mac machine, say):
  /// it isn't an update here, since its page has nothing to install.
  final bool hasFileForThisComputer;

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
    this.hasFileForThisComputer = true,
  });
}

/// Whether installing [info] downloads inside Sahra (progress bar,
/// then Sahra closes/reopens) rather than handing off to the browser.
/// Needs a direct file AND its SHA-256 to verify (the Atom fallback
/// has no digest, so it must not promise an in-app install), on a
/// platform path that can self-install: Windows always, macOS only
/// when the bundle's folder is writable ([macCanSelfInstall]).
bool updateInstallsInApp(
  UpdateInfo info, {
  required bool isWindows,
  required bool isMacOS,
  required bool macCanSelfInstall,
}) =>
    info.downloadUrl != null &&
    info.sha256 != null &&
    (isWindows || (isMacOS && macCanSelfInstall));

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
    hasFileForThisComputer: want == null || url != null || fallbackUrl != null,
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

/// Why an update check failed, so the UI can say something exact
/// instead of a generic "couldn't reach GitHub".
enum UpdateCheckError { timeout, network, rateLimited, http, invalid }

typedef UpdateCheckResult = ({UpdateInfo? info, UpdateCheckError? error, int? status});

const kReleasesAtom = 'https://github.com/AhmedAlsandbad/sahra/releases.atom';

/// Parses the first entry of GitHub's releases Atom feed. The feed is
/// not subject to the unauthenticated API rate limit (60/hour/IP —
/// the failure Mo hit), so it is the fallback when the API refuses.
/// Asset URLs are deterministic per tag; no SHA-256 is available from
/// the feed, so in-app install safely degrades to the DMG/page path.
UpdateInfo? parseReleasesAtom(String xml, {required String os, bool arm = true}) {
  final entry = RegExp(r'<entry>([\s\S]*?)</entry>').firstMatch(xml)?.group(1);
  if (entry == null) return null;
  final tag = RegExp(r'/releases/tag/(build-\d+)').firstMatch(entry)?.group(1);
  final build = buildFromTag(tag);
  if (build == null) return null;
  String? unescape(String? s) => s
      ?.replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll('&amp;', '&');
  final title = unescape(RegExp(r'<title>([\s\S]*?)</title>').firstMatch(entry)?.group(1))?.trim();
  final content = unescape(RegExp(r'<content[^>]*>([\s\S]*?)</content>').firstMatch(entry)?.group(1));
  String? assetUrl(String? name) =>
      name == null ? null : 'https://github.com/AhmedAlsandbad/sahra/releases/download/$tag/$name';
  final want = assetNameFor(os: os, arm: arm);
  final fallbackWant = fallbackAssetNameFor(os: os, arm: arm);
  return UpdateInfo(
    build: build,
    pageUrl: 'https://github.com/AhmedAlsandbad/sahra/releases/tag/$tag',
    name: (title == null || title.isEmpty) ? null : title,
    notes: notesExcerpt(content),
    downloadUrl: assetUrl(want),
    assetName: want,
    fallbackUrl: assetUrl(fallbackWant),
    fallbackAssetName: fallbackWant,
  );
}

/// Asks GitHub for the newest build: API first (it carries SHA-256
/// digests), one retry, then the Atom feed when the API is rate
/// limited or unreachable. The error kind survives to the UI.
Future<UpdateCheckResult> fetchLatestReleaseResult(
    {required String os, bool arm = true, http.Client? client}) async {
  final c = client ?? http.Client();
  UpdateCheckError? lastError;
  int? lastStatus;
  try {
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        final res = await c.get(Uri.parse(kReleasesApi), headers: const {
          'Accept': 'application/vnd.github+json',
          'User-Agent': 'Sahra',
        }).timeout(const Duration(seconds: 12));
        lastStatus = res.statusCode;
        if (res.statusCode == 200) {
          final j = jsonDecode(res.body);
          final info =
              j is Map<String, dynamic> ? parseLatestRelease(j, os: os, arm: arm) : null;
          if (info != null) return (info: info, error: null, status: 200);
          lastError = UpdateCheckError.invalid;
          break;
        }
        final remaining = res.headers['x-ratelimit-remaining'];
        if (res.statusCode == 403 || res.statusCode == 429 || remaining == '0') {
          lastError = UpdateCheckError.rateLimited;
          break; // retrying the API only burns the same budget
        }
        lastError = UpdateCheckError.http;
      } on TimeoutException {
        lastError = UpdateCheckError.timeout;
      } on SocketException {
        lastError = UpdateCheckError.network;
      } on http.ClientException {
        lastError = UpdateCheckError.network;
      } on FormatException {
        lastError = UpdateCheckError.invalid;
        break;
      }
      if (attempt == 0) await Future<void>.delayed(const Duration(milliseconds: 600));
    }
    // Atom fallback: same answer, no API budget.
    try {
      final res = await c.get(Uri.parse(kReleasesAtom), headers: const {
        'Accept': 'application/atom+xml',
        'User-Agent': 'Sahra',
      }).timeout(const Duration(seconds: 12));
      if (res.statusCode == 200) {
        final info = parseReleasesAtom(res.body, os: os, arm: arm);
        if (info != null) return (info: info, error: null, status: res.statusCode);
      }
    } catch (_) {
      // Keep the API error: it is the more specific one.
    }
    return (info: null, error: lastError ?? UpdateCheckError.network, status: lastStatus);
  } finally {
    if (client == null) c.close();
  }
}

/// Asks GitHub for the newest build. Null on any network or format error.
Future<UpdateInfo?> fetchLatestRelease(
        {required String os, bool arm = true, http.Client? client}) async =>
    (await fetchLatestReleaseResult(os: os, arm: arm, client: client)).info;

/// Exact, actionable update-check failure text.
String describeUpdateError(UpdateCheckError? error, {required bool ar, int? status}) =>
    switch (error) {
      UpdateCheckError.rateLimited => ar
          ? 'GitHub حدّد عدد الطلبات من شبكتك مؤقتًا. افتح صفحة الإصدارات أو حاول بعد ساعة.'
          : 'GitHub is rate-limiting requests from your network for now. Open the releases page or try again in an hour.',
      UpdateCheckError.timeout => ar
          ? 'GitHub ما ردش في الوقت المناسب. اتأكد من النت وحاول تاني.'
          : "GitHub didn't answer in time. Check your connection and try again.",
      UpdateCheckError.network => ar
          ? 'مش قادر أوصل لـ GitHub. اتأكد من اتصال النت أو الـ VPN.'
          : "Can't reach GitHub. Check your internet connection or VPN.",
      UpdateCheckError.http => ar
          ? 'GitHub رد بخطأ${status == null ? '' : ' ($status)'}. حاول تاني بعد شوية.'
          : 'GitHub answered with an error${status == null ? '' : ' ($status)'}. Try again in a bit.',
      _ => ar
          ? 'مقدرتش أقرا بيانات الإصدار من GitHub. افتح صفحة الإصدارات يدويًا.'
          : "Couldn't read the release data from GitHub. Open the releases page manually.",
    };
