import 'dart:async';
import 'dart:io' show SocketException;

import 'package:http/http.dart' as http;

import '../data/xtream_api.dart';

/// Normalised manual-login input. Providers usually send one long
/// `get.php?username=…&password=…` link; pasting that whole link into
/// the server field (the most common manual-add mistake) now fills the
/// username/password too instead of failing with a vague error.
typedef LoginInput = ({String server, String username, String password, bool extracted});

LoginInput parseLoginInput(String server, String username, String password) {
  var s = server.trim();
  var u = username.trim();
  var p = password;
  var extracted = false;
  final candidate = s.contains('://') ? s : 'http://$s';
  final uri = Uri.tryParse(candidate);
  if (uri != null && uri.queryParameters.isNotEmpty) {
    final qu = uri.queryParameters['username'];
    final qp = uri.queryParameters['password'];
    if (qu != null && qu.isNotEmpty && u.isEmpty) {
      u = qu;
      extracted = true;
    }
    if (qp != null && qp.isNotEmpty && p.isEmpty) {
      p = qp;
      extracted = true;
    }
    if (extracted || uri.path.contains('get.php') || uri.path.contains('player_api.php')) {
      s = '${uri.scheme}://${uri.host}${uri.hasPort ? ':${uri.port}' : ''}';
    }
  }
  // Strip a pasted API path even without credentials in it.
  for (final tail in ['/player_api.php', '/get.php']) {
    final cut = s.indexOf(tail);
    if (cut > 0) s = s.substring(0, cut);
  }
  while (s.endsWith('/')) {
    s = s.substring(0, s.length - 1);
  }
  return (server: s, username: u, password: p, extracted: extracted);
}

/// Why the server field can't work, or null when it looks usable.
/// Checked before any network call so the message is instant and exact.
String? validateServer(String server, {required bool ar}) {
  final s = server.trim();
  if (s.isEmpty) return ar ? 'اكتب رابط السيرفر.' : 'Enter the server URL.';
  if (s.contains(' ')) {
    return ar
        ? 'رابط السيرفر فيه مسافات — انسخه زي ما هو من المزود من غير مسافات.'
        : 'The server URL contains spaces — copy it exactly as your provider sent it.';
  }
  final uri = Uri.tryParse(s.contains('://') ? s : 'http://$s');
  if (uri == null || uri.host.isEmpty || !uri.host.contains('.') && uri.host != 'localhost') {
    return ar
        ? 'رابط السيرفر مش مكتمل. مثال: http://example.com:8080'
        : 'That server URL looks incomplete. Example: http://example.com:8080';
  }
  return null;
}

/// Specific, actionable login failure text (never raw exception dumps,
/// never credentials or provider URLs).
String describeLoginError(Object e, {required bool ar}) {
  if (e is TimeoutException) {
    return ar
        ? 'السيرفر ما ردش في الوقت المناسب. اتأكد إن الرابط والبورت صح وإن النت شغال، وحاول تاني.'
        : "The server didn't answer in time. Check the URL and port and your connection, then try again.";
  }
  if (e is SocketException || e is http.ClientException) {
    return ar
        ? 'مش قادر أوصل للسيرفر. اتأكد من رابط السيرفر والبورت واتصال النت.'
        : "Can't reach the server. Check the server URL, port, and your internet connection.";
  }
  if (e is FormatException) {
    return ar
        ? 'السيرفر رد بحاجة مش مفهومة — غالبًا الرابط مش رابط Xtream صح.'
        : "The server replied with something unreadable — the URL is probably not a valid Xtream address.";
  }
  if (e is XtreamException) {
    final m = e.message;
    if (m.contains('Invalid username or password')) {
      return ar
          ? 'اسم المستخدم أو كلمة المرور غلط، أو الاشتراك منتهي. راجع البيانات من المزود.'
          : 'Wrong username or password, or the subscription has expired. Check the details from your provider.';
    }
    if (m.startsWith('HTTP 401') || m.startsWith('HTTP 403')) {
      return ar
          ? 'السيرفر رفض تسجيل الدخول. راجع اسم المستخدم وكلمة المرور وحالة الاشتراك.'
          : 'The server refused the sign-in. Check your username, password, and subscription status.';
    }
    if (m.startsWith('HTTP 404')) {
      return ar
          ? 'الرابط وصل لسيرفر بس مش لاقي خدمة Xtream عليه. اتأكد من الرابط والبورت.'
          : "Reached a server, but there's no Xtream service at that address. Check the URL and port.";
    }
    if (m.startsWith('HTTP 5')) {
      return ar
          ? 'سيرفر المزود عنده مشكلة دلوقتي. حاول تاني بعد شوية.'
          : "Your provider's server is having trouble right now. Try again in a bit.";
    }
    if (m.contains('Invalid server response')) {
      return ar
          ? 'ده مش رد سيرفر Xtream. اتأكد إن الرابط رابط اشتراكك مش رابط موقع.'
          : "That isn't an Xtream server response. Make sure the URL is your subscription address, not a website.";
    }
  }
  return ar
      ? 'حصلت مشكلة في الاتصال. راجع البيانات وحاول تاني.'
      : 'Something went wrong connecting. Check your details and try again.';
}
