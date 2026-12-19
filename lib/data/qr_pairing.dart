import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

/// "Add by QR" pairing: Sahra listens on the home network for a few
/// minutes and shows a QR code; scanning it with a phone opens a small
/// form (served by this file, no external assets) where the playlist
/// details are typed instead of on the TV/desktop keyboard.
///
/// Security shape: one random token in the QR link, a five-minute
/// window, a cap on submissions, a cap on body size, and the server is
/// torn down after the first successful submission, on expiry, on
/// lock-out, or when the screen closes — whichever comes first.
/// Credentials are handed to the caller's submit callback and are never
/// logged or echoed back to the phone.

const qrPairingTtl = Duration(minutes: 5);
const qrPairingMaxAttempts = 10;
const qrPairingMaxBodyBytes = 16 * 1024;

/// Playlist details typed on the phone. Mirrors the manual form:
/// server/username/name are trimmed, the password is kept exactly as
/// typed (the manual form does not trim it either).
class QrPairingPayload {
  final String server;
  final String username;
  final String password;
  final String? name;

  const QrPairingPayload({
    required this.server,
    required this.username,
    required this.password,
    this.name,
  });
}

/// What the app made of a submission. On failure the phone shows
/// [errorAr]/[errorEn] (or a generic message) and may retry while the
/// window and the attempt budget last. Never put credentials or raw
/// provider errors in these strings — they go to the phone.
class QrSubmitOutcome {
  final bool success;
  final String? errorAr;
  final String? errorEn;

  /// End the session after answering this submission instead of
  /// offering a retry — for when the pairing screen is already gone
  /// (signing in pops it) but the phone still deserves its answer.
  final bool closeAfter;

  const QrSubmitOutcome.success()
      : success = true,
        errorAr = null,
        errorEn = null,
        closeAfter = false;

  const QrSubmitOutcome.failure(
      {this.errorAr, this.errorEn, this.closeAfter = false})
      : success = false;
}

typedef QrPairingSubmit = Future<QrSubmitOutcome> Function(
    QrPairingPayload payload);

/// Why a pairing session ended.
enum QrPairingEnd { success, expired, locked, cancelled }

// ---------- pure helpers (unit-tested) ----------

/// 256-bit token, base64url without padding (43 chars, QR-friendly).
String generateQrToken([Random? random]) {
  final r = random ?? Random.secure();
  return base64Url.encode(
      [for (var i = 0; i < 32; i++) r.nextInt(256)]).replaceAll('=', '');
}

/// Compares without an early exit, so the reply time does not reveal
/// how much of a guessed token was right.
bool constantTimeEquals(String a, String b) {
  final x = utf8.encode(a);
  final y = utf8.encode(b);
  var diff = x.length ^ y.length;
  final n = max(x.length, y.length);
  for (var i = 0; i < n; i++) {
    diff |= (i < x.length ? x[i] : 0) ^ (i < y.length ? y[i] : 0);
  }
  return diff == 0;
}

bool isQrTokenExpired(DateTime expiresAt, DateTime now) =>
    !now.isBefore(expiresAt);

/// Picks the address a phone on the same Wi-Fi can reach: private IPv4
/// only, preferring the usual home ranges 192.168/16, then 10/8, then
/// 172.16/12. Loopback, link-local, public and malformed addresses are
/// skipped; ties keep the order the OS reported.
String? pickLanIpv4(Iterable<String> addresses) {
  String? best;
  var bestRank = 1 << 30;
  for (final raw in addresses) {
    final parts = raw.trim().split('.');
    if (parts.length != 4) continue;
    final octets = [for (final p in parts) int.tryParse(p)];
    if (octets.any((o) => o == null || o < 0 || o > 255)) continue;
    final a = octets[0]!, b = octets[1]!;
    final rank = switch ((a, b)) {
      (192, 168) => 0,
      (10, _) => 1,
      (172, >= 16 && <= 31) => 2,
      _ => -1, // loopback, link-local, public, multicast, ...
    };
    if (rank < 0 || rank >= bestRank) continue;
    best = raw.trim();
    bestRank = rank;
  }
  return best;
}

/// The LAN address to bind and put in the QR code, or null when this
/// device is not on a private network (no Wi-Fi, VPN-only, ...).
Future<String?> findLanIpv4() async {
  final interfaces = await NetworkInterface.list(
    type: InternetAddressType.IPv4,
    includeLoopback: false,
    includeLinkLocal: false,
  );
  return pickLanIpv4(
      interfaces.expand((i) => i.addresses).map((a) => a.address));
}

Uri qrPairingUrl(String host, int port, String token) => Uri(
    scheme: 'http',
    host: host,
    port: port,
    path: '/pair',
    queryParameters: {'t': token});

/// Validates raw form/JSON fields into a payload. Throws
/// [FormatException] naming the missing field (never its value).
QrPairingPayload parseQrPairingFields(Map<String, Object?> fields) {
  String text(List<String> keys) {
    for (final k in keys) {
      final v = fields[k];
      if (v is String && v.isNotEmpty) return v;
      if (v is num) return '$v';
    }
    return '';
  }

  final server = text(['server', 'serverUrl', 'url']).trim();
  final username = text(['username', 'user']).trim();
  final password = text(['password', 'pass']);
  final name = text(['name', 'playlistName']).trim();
  if (server.isEmpty) throw const FormatException('missing:server');
  if (username.isEmpty) throw const FormatException('missing:username');
  if (password.isEmpty) throw const FormatException('missing:password');
  return QrPairingPayload(
    server: server,
    username: username,
    password: password,
    name: name.isEmpty ? null : name,
  );
}

/// Parses a submission body: `application/x-www-form-urlencoded` (the
/// phone form) or JSON. Throws [FormatException] on anything else.
QrPairingPayload parseQrPairingBody(String body, String? contentType) {
  final type = (contentType ?? '').toLowerCase();
  if (type.contains('json') || body.trimLeft().startsWith('{')) {
    final decoded = jsonDecode(body);
    if (decoded is! Map) throw const FormatException('not an object');
    return parseQrPairingFields(
        {for (final e in decoded.entries) '${e.key}': e.value});
  }
  if (type.isEmpty || type.contains('application/x-www-form-urlencoded')) {
    return parseQrPairingFields(Uri.splitQueryString(body));
  }
  throw FormatException('unsupported content type: $type');
}

// ---------- phone pages (self-contained, bilingual, RTL) ----------

String _esc(String s) => s
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll("'", '&#39;');

const _pageCss = '''
*{box-sizing:border-box}
body{margin:0;background:#090c13;color:#f2f4f8;font-family:system-ui,-apple-system,"Segoe UI",Roboto,sans-serif;padding:24px 16px}
main{max-width:480px;margin:0 auto;background:#10151f;border:1px solid #232c3d;border-radius:22px;padding:28px 24px}
h1{font-size:24px;margin:0 0 4px}
.sub{color:#9ea6b8;margin:0 0 20px}
.en{direction:ltr;unicode-bidi:isolate;color:#9ea6b8;font-size:.86em}
label{display:block;font-weight:600;margin:16px 0 6px}
input{width:100%;background:#171e2b;border:1px solid #232c3d;border-radius:12px;color:#f2f4f8;padding:14px;font-size:16px}
input:focus{outline:2px solid #f5b942;outline-offset:1px}
button{width:100%;margin-top:24px;background:#f5b942;color:#1a1305;border:0;border-radius:12px;padding:15px;font-size:17px;font-weight:700}
.note{color:#9ea6b8;font-size:13.5px;line-height:1.7;margin:20px 0 0}
.error{background:rgba(229,72,77,.14);border:1px solid #e5484d;color:#ffb4b4;border-radius:12px;padding:12px 14px;line-height:1.6}
.mark{font-size:52px;text-align:center;color:#3ddc84;margin:8px 0}
.center{text-align:center}
''';

String _page(String title, String body) => '''<!DOCTYPE html>
<html lang="ar" dir="rtl">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="referrer" content="no-referrer">
<title>${_esc(title)}</title>
<style>$_pageCss</style>
</head>
<body><main>$body</main></body>
</html>''';

/// The form the phone sees after scanning. [errorAr]/[errorEn] re-show
/// it after a failed attempt.
String qrPairingFormPage(
    {required String token, String? errorAr, String? errorEn}) {
  final error = (errorAr == null && errorEn == null)
      ? ''
      : '<p class="error">${_esc(errorAr ?? '')}'
          '${errorEn == null ? '' : '<br><span class="en">${_esc(errorEn)}</span>'}</p>';
  return _page('سهرة · Sahra', '''
<h1>إضافة قائمة</h1>
<p class="sub">اكتب بيانات اشتراكك وهتوصل لسهرة على طول<br><span class="en">Type your subscription details and they go straight to Sahra</span></p>
$error
<form method="post" action="/pair?t=${Uri.encodeQueryComponent(token)}">
<label for="server">رابط السيرفر <span class="en">Server URL</span></label>
<input id="server" name="server" dir="ltr" type="text" inputmode="url" autocomplete="url" autocapitalize="none" spellcheck="false" placeholder="http://example.com:8080" required>
<label for="username">اسم المستخدم <span class="en">Username</span></label>
<input id="username" name="username" dir="ltr" type="text" autocomplete="username" autocapitalize="none" spellcheck="false" required>
<label for="password">كلمة المرور <span class="en">Password</span></label>
<input id="password" name="password" dir="ltr" type="password" autocomplete="current-password" required>
<label for="name">اسم القائمة (اختياري) <span class="en">Playlist name (optional)</span></label>
<input id="name" name="name" dir="auto" type="text" autocomplete="off">
<button type="submit">اتصال · Connect</button>
</form>
<p class="note">الرابط ده شغال ٥ دقايق بس وعلى نفس شبكة الواي فاي، فاستخدمه من موبايلك انت بس وما تبعتهوش لحد.<br><span class="en">This link works for 5 minutes on this Wi-Fi only — use it from your own phone and don't share it.</span></p>
''');
}

/// A terminal page for the phone: success, forbidden, expired, locked.
String qrPairingMessagePage({
  required String titleAr,
  required String titleEn,
  required String bodyAr,
  required String bodyEn,
  bool success = false,
}) {
  return _page('سهرة · Sahra', '''
${success ? '<p class="mark">✓</p>' : ''}
<h1 class="center">${_esc(titleAr)}</h1>
<p class="sub center"><span class="en">${_esc(titleEn)}</span></p>
<p class="center">${_esc(bodyAr)}<br><span class="en">${_esc(bodyEn)}</span></p>
''');
}

// ---------- the one-time server ----------

class QrPairingServer {
  final HttpServer _server;
  final QrPairingSubmit _onSubmit;
  final int _maxAttempts;
  final int _maxBodyBytes;
  final DateTime Function() _now;

  final String token;
  final DateTime expiresAt;

  /// The link encoded in the QR code.
  final Uri url;

  Timer? _timer;
  int _attempts = 0;
  bool _submitting = false;
  bool _completed = false;

  /// Requests whose body stream was already listened to (a second
  /// listen throws, so _respond must not try to drain those).
  final Set<HttpRequest> _bodyRead = {};
  bool _expiryPending = false;
  bool _closed = false;
  Future<void>? _teardown;
  final _done = Completer<QrPairingEnd>();

  QrPairingServer._(this._server, this._onSubmit, this._maxAttempts,
      this._maxBodyBytes, this._now, this.token, this.expiresAt, this.url);

  int get port => _server.port;
  bool get isClosed => _closed;
  int get attemptsRemaining => max(0, _maxAttempts - _attempts);
  Duration get remaining {
    final left = expiresAt.difference(_now());
    return left.isNegative ? Duration.zero : left;
  }

  /// Completes once the server has fully torn down, with the reason.
  Future<QrPairingEnd> get done => _done.future;

  /// Binds [address] on a random port and starts the expiry clock.
  /// [hostForUrl] is what the QR code points at (defaults to the bound
  /// address; tests bind loopback and say so explicitly).
  static Future<QrPairingServer> start({
    required QrPairingSubmit onSubmit,
    required InternetAddress address,
    String? hostForUrl,
    Duration ttl = qrPairingTtl,
    int maxAttempts = qrPairingMaxAttempts,
    int maxBodyBytes = qrPairingMaxBodyBytes,
    String? token,
    DateTime Function() now = DateTime.now,
  }) async {
    final tok = token ?? generateQrToken();
    final http = await HttpServer.bind(address, 0);
    http.serverHeader = 'Sahra';
    http.idleTimeout = const Duration(seconds: 30);
    final pairing = QrPairingServer._(
      http,
      onSubmit,
      maxAttempts,
      maxBodyBytes,
      now,
      tok,
      now().add(ttl),
      qrPairingUrl(hostForUrl ?? address.address, http.port, tok),
    );
    http.listen((req) => unawaited(pairing._handle(req)),
        onError: (Object _) {});
    pairing._timer = Timer(ttl, pairing._onExpiryTimer);
    return pairing;
  }

  /// Tears the server down now (cancel / screen closed). Idempotent;
  /// the first reason wins.
  Future<void> close([QrPairingEnd end = QrPairingEnd.cancelled]) =>
      _teardownOnce(end);

  void _onExpiryTimer() {
    if (_closed || _completed) return;
    // A submission is being checked (or the person is answering the
    // secure-store dialog): let it finish, then expire if it failed.
    if (_submitting) {
      _expiryPending = true;
      return;
    }
    unawaited(_teardownOnce(QrPairingEnd.expired));
  }

  bool get _expired => _expiryPending || isQrTokenExpired(expiresAt, _now());

  Future<void> _teardownOnce(QrPairingEnd end) {
    final existing = _teardown;
    if (existing != null) return existing;
    _closed = true;
    _timer?.cancel();
    final future = () async {
      try {
        await _server.close(force: true);
      } catch (_) {
        // Already gone; teardown is teardown.
      }
      if (!_done.isCompleted) _done.complete(end);
    }();
    return _teardown = future;
  }

  Future<void> _handle(HttpRequest req) async {
    try {
      await _route(req);
    } catch (_) {
      // A dropped phone connection must not take the session with it,
      // and nothing about the request (least of all credentials) is
      // logged here.
      try {
        await _respond(
            req,
            HttpStatus.internalServerError,
            qrPairingMessagePage(
              titleAr: 'حصلت مشكلة',
              titleEn: 'Something went wrong',
              bodyAr: 'جرّب تاني من نفس الرابط.',
              bodyEn: 'Please try again from the same link.',
            ));
      } catch (_) {}
    }
  }

  Future<void> _route(HttpRequest req) async {
    if (req.uri.path != '/pair') {
      await _respond(
          req,
          HttpStatus.notFound,
          qrPairingMessagePage(
            titleAr: 'مش موجود',
            titleEn: 'Not found',
            bodyAr: 'امسح رمز QR من شاشة سهرة.',
            bodyEn: 'Scan the QR code on the Sahra screen.',
          ));
      return;
    }
    if (req.method != 'GET' && req.method != 'POST') {
      req.response.headers.set(HttpHeaders.allowHeader, 'GET, POST');
      await _respond(
          req,
          HttpStatus.methodNotAllowed,
          qrPairingMessagePage(
            titleAr: 'مش مسموح',
            titleEn: 'Method not allowed',
            bodyAr: 'امسح رمز QR من شاشة سهرة.',
            bodyEn: 'Scan the QR code on the Sahra screen.',
          ));
      return;
    }

    final isPost = req.method == 'POST';
    if (isPost) _attempts++;

    if (!constantTimeEquals(req.uri.queryParameters['t'] ?? '', token)) {
      await _fail(
          req,
          HttpStatus.forbidden,
          'الرابط ده مش صح أو انتهى. امسح رمز QR من شاشة سهرة من جديد.',
          'This link is not valid. Scan the QR code on the Sahra screen again.',
          form: false,
          allowExpiry: false);
      return;
    }
    if (_completed) {
      await _respond(
          req,
          HttpStatus.gone,
          qrPairingMessagePage(
            titleAr: 'خلصنا خلاص',
            titleEn: 'Already done',
            bodyAr: 'القائمة اتضافت. ارجع لشاشة سهرة.',
            bodyEn: 'The playlist was added. Go back to the Sahra screen.',
            success: true,
          ));
      return;
    }
    if (_submitting) {
      await _fail(
          req,
          HttpStatus.conflict,
          'بنراجع البيانات اللي بعتها، استنى لحظة.',
          'Checking the details you sent — one moment.',
          countAsFailure: false);
      return;
    }
    if (_expired) {
      await _respond(req, HttpStatus.gone, _expiredPage());
      await _teardownOnce(QrPairingEnd.expired);
      return;
    }

    if (!isPost) {
      await _respond(req, HttpStatus.ok, qrPairingFormPage(token: token));
      return;
    }

    // Submission. Body first, capped, then parse, then hand over.
    final declared = req.contentLength;
    if (declared > _maxBodyBytes) {
      await _fail(
          req,
          HttpStatus.requestEntityTooLarge,
          'البيانات كبيرة قوي، راجعها وجرّب تاني.',
          'That was too large — check the details and try again.');
      return;
    }
    final List<int> bytes;
    try {
      bytes = await _readBody(req);
    } on _BodyTooLarge {
      await _fail(
          req,
          HttpStatus.requestEntityTooLarge,
          'البيانات كبيرة قوي، راجعها وجرّب تاني.',
          'That was too large — check the details and try again.');
      return;
    } on TimeoutException {
      await _fail(req, HttpStatus.requestTimeout, 'الاتصال بطيء، جرّب تاني.',
          'The connection timed out — please try again.');
      return;
    }

    final QrPairingPayload payload;
    try {
      payload = parseQrPairingBody(
          utf8.decode(bytes), req.headers.contentType?.mimeType);
    } on FormatException {
      await _fail(
          req,
          HttpStatus.badRequest,
          'راجع البيانات: رابط السيرفر واسم المستخدم وكلمة المرور لازمين.',
          'Check the details: server URL, username and password are all required.');
      return;
    }

    _submitting = true;
    QrSubmitOutcome outcome;
    try {
      outcome = await _onSubmit(payload);
    } catch (_) {
      outcome = const QrSubmitOutcome.failure();
    } finally {
      _submitting = false;
    }

    if (outcome.success) {
      _completed = true;
      await _respond(
          req,
          HttpStatus.ok,
          qrPairingMessagePage(
            titleAr: 'تم الاتصال',
            titleEn: 'Connected',
            bodyAr: 'القائمة اتضافت في سهرة. تقدر تقفل الصفحة دي.',
            bodyEn:
                'Your playlist was added to Sahra. You can close this page.',
            success: true,
          ));
      await _teardownOnce(QrPairingEnd.success);
      return;
    }
    final errorAr = outcome.errorAr ?? 'فشل الاتصال، راجع البيانات وجرّب تاني.';
    final errorEn = outcome.errorEn ??
        'Connection failed — check your details and try again.';
    if (outcome.closeAfter) {
      await _respond(
          req,
          HttpStatus.unauthorized,
          qrPairingMessagePage(
            titleAr: 'ما تمش الاتصال',
            titleEn: 'Not connected',
            bodyAr: errorAr,
            bodyEn: errorEn,
          ));
      await _teardownOnce(QrPairingEnd.cancelled);
      return;
    }
    await _fail(req, HttpStatus.unauthorized, errorAr, errorEn);
  }

  String _expiredPage() => qrPairingMessagePage(
        titleAr: 'الرابط انتهى',
        titleEn: 'Link expired',
        bodyAr:
            'الرابط بيشتغل ٥ دقايق بس. ابدأ من جديد من شاشة سهرة وامسح الرمز الجديد.',
        bodyEn:
            'Links last 5 minutes. Start again on the Sahra screen and scan the new code.',
      );

  /// Sends a failure, re-showing the form for a retry while attempts
  /// and time remain; the last allowed attempt (or an expired window)
  /// answers with a terminal page and tears the server down.
  Future<void> _fail(
      HttpRequest req, int status, String errorAr, String errorEn,
      {bool form = true,
      bool allowExpiry = true,
      bool countAsFailure = true}) async {
    if (countAsFailure && _attempts >= _maxAttempts && req.method == 'POST') {
      await _respond(
          req,
          HttpStatus.tooManyRequests,
          qrPairingMessagePage(
            titleAr: 'محاولات كتير',
            titleEn: 'Too many attempts',
            bodyAr: '$errorAr ابدأ من جديد من شاشة سهرة لو عايز تحاول تاني.',
            bodyEn: '$errorEn Start again on the Sahra screen to retry.',
          ));
      // While a submission is being checked, teardown waits for its
      // answer: that path locks (or succeeds) on its own, and cutting
      // the server now would strand the phone mid-reply.
      if (!_submitting) await _teardownOnce(QrPairingEnd.locked);
      return;
    }
    if (allowExpiry && _expired && !_submitting) {
      await _respond(req, HttpStatus.gone, _expiredPage());
      await _teardownOnce(QrPairingEnd.expired);
      return;
    }
    await _respond(
        req,
        status,
        form
            ? qrPairingFormPage(
                token: token, errorAr: errorAr, errorEn: errorEn)
            : qrPairingMessagePage(
                titleAr: 'الرابط مش شغال',
                titleEn: 'Link not valid',
                bodyAr: errorAr,
                bodyEn: errorEn,
              ));
  }

  Future<List<int>> _readBody(HttpRequest req) async {
    _bodyRead.add(req);
    final bytes = <int>[];
    await for (final chunk in req.timeout(const Duration(seconds: 15))) {
      bytes.addAll(chunk);
      if (bytes.length > _maxBodyBytes) throw const _BodyTooLarge();
    }
    return bytes;
  }

  Future<void> _respond(HttpRequest req, int status, String html) async {
    // Drain any unread request body first (early rejects: wrong token,
    // oversized, locked). Closing a socket with unread data resets the
    // connection on Windows and the phone never sees the answer.
    // Bounded so a huge body cannot hold the session open.
    if (!_bodyRead.contains(req)) {
      _bodyRead.add(req);
      // Listen to completion without cancelling: cancelling the
      // request subscription destroys the socket on Windows before
      // the reply is read.
      final drained = Completer<void>();
      var bytes = 0;
      req.listen(
        (chunk) {
          bytes += chunk.length;
          if (bytes > 256 * 1024 && !drained.isCompleted) {
            drained.complete();
          }
        },
        onDone: () {
          if (!drained.isCompleted) drained.complete();
        },
        onError: (_) {
          if (!drained.isCompleted) drained.complete();
        },
        cancelOnError: true,
      );
      await drained.future
          .timeout(const Duration(seconds: 3), onTimeout: () {});
    }
    try {
      final res = req.response;
      res.statusCode = status;
      res.headers.contentType = ContentType.html;
      res.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
      res.headers.set('x-content-type-options', 'nosniff');
      res.headers.set('referrer-policy', 'no-referrer');
      res.headers.set('content-security-policy',
          "default-src 'none'; style-src 'unsafe-inline'; form-action 'self'; base-uri 'none'; frame-ancestors 'none'");
      // No Connection: close — on Windows, closing right after an
      // early reply can reset the socket before the phone reads it.
      // The server teardown closes everything when the session ends.
      final bytes = utf8.encode(html);
      res.contentLength = bytes.length;
      res.add(bytes);
      await res.close();
    } catch (_) {
      // Phone went away mid-reply; nothing to salvage or log.
    }
  }
}

class _BodyTooLarge implements Exception {
  const _BodyTooLarge();
}
