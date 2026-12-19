import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:sahra/data/qr_pairing.dart';

void main() {
  group('token', () {
    test('is at least 128 bits of base64url and differs each time', () {
      final a = generateQrToken();
      final b = generateQrToken();
      expect(a, isNot(b));
      expect(a, matches(RegExp(r'^[A-Za-z0-9_-]+$')));
      expect(base64Url.decode(base64Url.normalize(a)).length,
          greaterThanOrEqualTo(16));
    });

    test('constant-time compare agrees with equality', () {
      expect(constantTimeEquals('abc', 'abc'), isTrue);
      expect(constantTimeEquals('abc', 'abd'), isFalse);
      expect(constantTimeEquals('abc', 'abcd'), isFalse);
      expect(constantTimeEquals('abcd', 'abc'), isFalse);
      expect(constantTimeEquals('', ''), isTrue);
      expect(constantTimeEquals('', 'a'), isFalse);
    });

    test('expiry boundary', () {
      final at = DateTime(2026, 12, 19, 12);
      expect(isQrTokenExpired(at, at.subtract(const Duration(seconds: 1))),
          isFalse);
      expect(isQrTokenExpired(at, at), isTrue);
      expect(isQrTokenExpired(at, at.add(const Duration(seconds: 1))), isTrue);
    });
  });

  group('pickLanIpv4', () {
    test('prefers 192.168, then 10, then 172.16/12', () {
      expect(pickLanIpv4(['172.20.0.5', '10.0.0.5', '192.168.1.5']),
          '192.168.1.5');
      expect(pickLanIpv4(['172.20.0.5', '10.0.0.5']), '10.0.0.5');
      expect(pickLanIpv4(['172.31.255.5']), '172.31.255.5');
      expect(pickLanIpv4(['172.16.0.5']), '172.16.0.5');
      // First reported wins within a range.
      expect(pickLanIpv4(['192.168.1.5', '192.168.1.6']), '192.168.1.5');
    });

    test('skips loopback, link-local, public and junk', () {
      expect(
        pickLanIpv4([
          '127.0.0.1',
          '169.254.1.2',
          '8.8.8.8',
          '172.32.0.1',
          '172.15.0.1',
          '224.0.0.1',
          '::1',
          'not-an-ip',
          '192.168.1',
          '192.168.1.999',
          ''
        ]),
        isNull,
      );
      expect(pickLanIpv4(const []), isNull);
    });
  });

  group('payload parsing', () {
    test('trims server/username/name, keeps the password exact', () {
      final p = parseQrPairingFields({
        'server': '  http://panel.example:8080 ',
        'username': ' ahmed ',
        'password': ' s3cret ',
        'name': ' Home ',
      });
      expect(p.server, 'http://panel.example:8080');
      expect(p.username, 'ahmed');
      expect(p.password, ' s3cret ');
      expect(p.name, 'Home');
    });

    test('blank name is optional, the rest are required', () {
      final p = parseQrPairingFields(
          {'server': 'h', 'username': 'u', 'password': 'p', 'name': '  '});
      expect(p.name, isNull);
      for (final missing in ['server', 'username', 'password']) {
        final fields = {'server': 'h', 'username': 'u', 'password': 'p'}
          ..remove(missing);
        expect(() => parseQrPairingFields(fields), throwsFormatException,
            reason: missing);
      }
      expect(
          () => parseQrPairingFields(
              {'server': ' ', 'username': 'u', 'password': 'p'}),
          throwsFormatException);
    });

    test('urlencoded body (the phone form)', () {
      final body = Uri(queryParameters: {
        'server': 'http://panel.example:8080',
        'username': 'ahmed',
        'password': 'p&ss=w+rd%',
        'name': 'بيت',
      }).query;
      final p = parseQrPairingBody(body, 'application/x-www-form-urlencoded');
      expect(p.password, 'p&ss=w+rd%');
      expect(p.name, 'بيت');
    });

    test('JSON body, with aliases', () {
      final p = parseQrPairingBody(
          jsonEncode(
              {'serverUrl': 'http://h:1', 'username': 'u', 'password': 'p'}),
          'application/json');
      expect(p.server, 'http://h:1');
      expect(() => parseQrPairingBody('[1,2]', 'application/json'),
          throwsFormatException);
      expect(() => parseQrPairingBody('{nope', 'application/json'),
          throwsFormatException);
      expect(() => parseQrPairingBody('x', 'multipart/form-data'),
          throwsFormatException);
    });
  });

  group('phone pages', () {
    test('form is bilingual, RTL and self-contained', () {
      final html = qrPairingFormPage(token: 'tok123');
      expect(html, contains('dir="rtl"'));
      expect(html, contains('رابط السيرفر'));
      expect(html, contains('Server URL'));
      expect(html, contains('name="server"'));
      expect(html, contains('name="username"'));
      expect(html, contains('name="password"'));
      expect(html, contains('name="name"'));
      expect(html, contains('action="/pair?t=tok123"'));
      expect(html, isNot(contains('src=')));
      expect(html, isNot(contains('href=')));
      expect(html, isNot(contains('<link')));
      expect(html, isNot(contains('https://')));
      // The only http:// is the server field's placeholder hint.
      expect('http://'.allMatches(html), hasLength(1));
    });

    test('errors are escaped, not injected', () {
      final html = qrPairingFormPage(
          token: 't', errorAr: '<script>alert(1)</script>', errorEn: 'a & b');
      expect(html, contains('&lt;script&gt;'));
      expect(html, isNot(contains('<script>alert')));
      expect(html, contains('a &amp; b'));
    });
  });

  group('server (loopback)', () {
    final servers = <QrPairingServer>[];
    tearDown(() async {
      for (final s in servers) {
        await s.close();
      }
      servers.clear();
    });

    Future<QrPairingServer> start({
      required QrPairingSubmit onSubmit,
      Duration ttl = qrPairingTtl,
      int maxAttempts = qrPairingMaxAttempts,
      int maxBodyBytes = qrPairingMaxBodyBytes,
      DateTime Function()? now,
    }) async {
      final s = await QrPairingServer.start(
        onSubmit: onSubmit,
        address: InternetAddress.loopbackIPv4,
        ttl: ttl,
        maxAttempts: maxAttempts,
        maxBodyBytes: maxBodyBytes,
        token: 'test-token',
        now: now ?? DateTime.now,
      );
      servers.add(s);
      return s;
    }

    Future<({int status, String body})> request(
      Uri url, {
      String method = 'GET',
      String? body,
      String? contentType,
    }) async {
      final client = HttpClient();
      try {
        final req = await client.openUrl(method, url);
        if (contentType != null) {
          req.headers.contentType = ContentType.parse(contentType);
        }
        if (body != null) req.write(body);
        final res = await req.close();
        return (status: res.statusCode, body: await utf8.decodeStream(res));
      } finally {
        client.close(force: true);
      }
    }

    String formBody({String password = 's3cret'}) => Uri(queryParameters: {
          'server': 'http://panel.example:8080',
          'username': 'ahmed',
          'password': password,
          'name': 'Home',
        }).query;

    test('defaults are a 5-minute window and 10 attempts', () {
      expect(qrPairingTtl, const Duration(minutes: 5));
      expect(qrPairingMaxAttempts, 10);
    });

    test('GET serves the form only with the right token', () async {
      final s =
          await start(onSubmit: (_) async => const QrSubmitOutcome.success());
      final ok = await request(s.url);
      expect(ok.status, 200);
      expect(ok.body, contains('name="password"'));

      final wrong =
          await request(s.url.replace(queryParameters: {'t': 'nope'}));
      expect(wrong.status, 403);
      final none = await request(s.url.replace(queryParameters: const {}));
      expect(none.status, 403);
      final otherPath = await request(s.url.replace(path: '/other'));
      expect(otherPath.status, 404);
      expect(s.isClosed, isFalse, reason: 'browsing does not burn the session');
    });

    test('valid POST delivers credentials once, then the server is gone',
        () async {
      final received = <QrPairingPayload>[];
      final s = await start(onSubmit: (p) async {
        received.add(p);
        return const QrSubmitOutcome.success();
      });
      final res = await request(s.url,
          method: 'POST',
          body: formBody(),
          contentType: 'application/x-www-form-urlencoded');
      expect(res.status, 200);
      expect(res.body, contains('تم الاتصال'));
      expect(received, hasLength(1));
      expect(received.single.server, 'http://panel.example:8080');
      expect(received.single.username, 'ahmed');
      expect(received.single.password, 's3cret');
      expect(received.single.name, 'Home');
      expect(await s.done, QrPairingEnd.success);
      expect(s.isClosed, isTrue);

      // A second submission is rejected: 410 if it raced the teardown,
      // connection refused once the listener is fully down.
      var rejected = false;
      try {
        final second = await request(s.url,
            method: 'POST',
            body: formBody(),
            contentType: 'application/x-www-form-urlencoded');
        rejected = second.status != 200;
      } on SocketException {
        rejected = true;
      } on HttpException {
        rejected = true;
      }
      expect(rejected, isTrue);
      expect(received, hasLength(1),
          reason: 'credentials delivered exactly once');
    });

    test('JSON POST works too', () async {
      QrPairingPayload? received;
      final s = await start(onSubmit: (p) async {
        received = p;
        return const QrSubmitOutcome.success();
      });
      final res = await request(s.url,
          method: 'POST',
          body: jsonEncode(
              {'server': 'http://h:8080', 'username': 'u', 'password': 'p'}),
          contentType: 'application/json');
      expect(res.status, 200);
      expect(received?.username, 'u');
    });

    test('wrong-token and invalid POSTs never reach the app', () async {
      var calls = 0;
      final s = await start(onSubmit: (_) async {
        calls++;
        return const QrSubmitOutcome.success();
      });
      final wrong = await request(s.url.replace(queryParameters: {'t': 'nope'}),
          method: 'POST',
          body: formBody(),
          contentType: 'application/x-www-form-urlencoded');
      expect(wrong.status, 403);
      final invalid = await request(s.url,
          method: 'POST',
          body: 'server=http%3A%2F%2Fh&username=u',
          contentType: 'application/x-www-form-urlencoded');
      expect(invalid.status, 400);
      expect(invalid.body, contains('name="password"'),
          reason: 'form re-shown for retry');
      expect(calls, 0);
    });

    test('auth failure re-shows the form and a retry can succeed', () async {
      var calls = 0;
      final s = await start(onSubmit: (_) async {
        calls++;
        return calls == 1
            ? const QrSubmitOutcome.failure(
                errorAr: 'بيانات غلط', errorEn: 'Wrong details')
            : const QrSubmitOutcome.success();
      });
      final first = await request(s.url,
          method: 'POST',
          body: formBody(password: 'wrong'),
          contentType: 'application/x-www-form-urlencoded');
      expect(first.status, 401);
      expect(first.body, contains('بيانات غلط'));
      expect(first.body, contains('Wrong details'));
      expect(first.body, isNot(contains('wrong')),
          reason: 'password never echoed');
      expect(s.isClosed, isFalse);

      final second = await request(s.url,
          method: 'POST',
          body: formBody(),
          contentType: 'application/x-www-form-urlencoded');
      expect(second.status, 200);
      expect(calls, 2);
      expect(await s.done, QrPairingEnd.success);
    });

    test('attempt budget locks the session and tears it down', () async {
      var calls = 0;
      final s = await start(
        maxAttempts: 3,
        onSubmit: (_) async {
          calls++;
          return const QrSubmitOutcome.failure();
        },
      );
      for (var i = 1; i <= 3; i++) {
        final res = await request(s.url,
            method: 'POST',
            body: formBody(),
            contentType: 'application/x-www-form-urlencoded');
        expect(res.status, i < 3 ? 401 : 429, reason: 'attempt $i');
      }
      expect(calls, 3);
      expect(await s.done, QrPairingEnd.locked);
      expect(s.attemptsRemaining, 0);
      await expectLater(
        request(s.url,
            method: 'POST',
            body: formBody(),
            contentType: 'application/x-www-form-urlencoded'),
        throwsA(anyOf(isA<SocketException>(), isA<HttpException>())),
      );
      expect(calls, 3);
    });

    test('oversized body is refused before parsing', () async {
      var calls = 0;
      final s = await start(
        maxBodyBytes: 64,
        onSubmit: (_) async {
          calls++;
          return const QrSubmitOutcome.success();
        },
      );
      final res = await request(s.url,
          method: 'POST',
          body: 'server=${'x' * 200}&username=u&password=p',
          contentType: 'application/x-www-form-urlencoded');
      expect(res.status, 413);
      expect(calls, 0);
    });

    test('a second submission while one is being checked gets 409', () async {
      final entered = Completer<void>();
      final release = Completer<QrSubmitOutcome>();
      var calls = 0;
      final s = await start(onSubmit: (_) {
        calls++;
        if (!entered.isCompleted) entered.complete();
        return release.future;
      });
      final first = request(s.url,
          method: 'POST',
          body: formBody(),
          contentType: 'application/x-www-form-urlencoded');
      await entered.future;
      final second = await request(s.url,
          method: 'POST',
          body: formBody(),
          contentType: 'application/x-www-form-urlencoded');
      expect(second.status, 409);
      release.complete(const QrSubmitOutcome.success());
      expect((await first).status, 200);
      expect(calls, 1);
    });

    test('expiry during a submission waits for its answer', () async {
      final entered = Completer<void>();
      final release = Completer<QrSubmitOutcome>();
      final s = await start(
        ttl: const Duration(milliseconds: 200),
        onSubmit: (_) {
          if (!entered.isCompleted) entered.complete();
          return release.future;
        },
      );
      final post = request(s.url,
          method: 'POST',
          body: formBody(),
          contentType: 'application/x-www-form-urlencoded');
      await entered.future;
      await Future<void>.delayed(const Duration(milliseconds: 350));
      // The window has passed, but the submission is still being
      // checked: a stray request must not cut its answer off.
      final stray = await request(s.url);
      expect(stray.status, 409);
      expect(s.isClosed, isFalse);
      release.complete(const QrSubmitOutcome.success());
      expect((await post).status, 200);
      expect(await s.done, QrPairingEnd.success);
    });

    test('a failure answered after expiry ends the session', () async {
      final entered = Completer<void>();
      final release = Completer<QrSubmitOutcome>();
      final s = await start(
        ttl: const Duration(milliseconds: 200),
        onSubmit: (_) {
          if (!entered.isCompleted) entered.complete();
          return release.future;
        },
      );
      final post = request(s.url,
          method: 'POST',
          body: formBody(),
          contentType: 'application/x-www-form-urlencoded');
      await entered.future;
      await Future<void>.delayed(const Duration(milliseconds: 350));
      release.complete(const QrSubmitOutcome.failure());
      expect((await post).status, 410);
      expect(await s.done, QrPairingEnd.expired);
    });

    test('wrong-token spam during a submission cannot cut its answer',
        () async {
      final entered = Completer<void>();
      final release = Completer<QrSubmitOutcome>();
      final s = await start(
        maxAttempts: 2,
        onSubmit: (_) {
          if (!entered.isCompleted) entered.complete();
          return release.future;
        },
      );
      final post = request(s.url,
          method: 'POST',
          body: formBody(),
          contentType: 'application/x-www-form-urlencoded');
      await entered.future;
      final spam = await request(s.url.replace(queryParameters: {'t': 'nope'}),
          method: 'POST',
          body: formBody(),
          contentType: 'application/x-www-form-urlencoded');
      expect(spam.status, 429);
      expect(s.isClosed, isFalse);
      release.complete(const QrSubmitOutcome.success());
      expect((await post).status, 200);
      expect(await s.done, QrPairingEnd.success);
    });

    test('expiry tears the server down on its own', () async {
      final s = await start(
        ttl: const Duration(milliseconds: 200),
        onSubmit: (_) async => const QrSubmitOutcome.success(),
      );
      expect(await s.done.timeout(const Duration(seconds: 5)),
          QrPairingEnd.expired);
      expect(s.isClosed, isTrue);
      await expectLater(request(s.url),
          throwsA(anyOf(isA<SocketException>(), isA<HttpException>())));
    });

    test('a request after the window gets 410', () async {
      var now = DateTime(2026, 12, 19, 12);
      final s = await start(
        now: () => now,
        onSubmit: (_) async => const QrSubmitOutcome.success(),
      );
      now = now.add(qrPairingTtl + const Duration(seconds: 1));
      final res = await request(s.url);
      expect(res.status, 410);
      expect(await s.done, QrPairingEnd.expired);
    });

    test('closeAfter answers the phone, then ends the session', () async {
      final s = await start(
          onSubmit: (_) async =>
              const QrSubmitOutcome.failure(closeAfter: true));
      final res = await request(s.url,
          method: 'POST',
          body: formBody(),
          contentType: 'application/x-www-form-urlencoded');
      expect(res.status, 401);
      expect(res.body, isNot(contains('<form')));
      expect(await s.done, QrPairingEnd.cancelled);
    });

    test('cancel closes the listener', () async {
      final s =
          await start(onSubmit: (_) async => const QrSubmitOutcome.success());
      await s.close();
      expect(await s.done, QrPairingEnd.cancelled);
      await expectLater(request(s.url),
          throwsA(anyOf(isA<SocketException>(), isA<HttpException>())));
      await s.close(); // idempotent
    });

    test('random port and QR url shape', () async {
      final s =
          await start(onSubmit: (_) async => const QrSubmitOutcome.success());
      expect(s.port, greaterThan(0));
      expect(s.url.scheme, 'http');
      expect(s.url.host, '127.0.0.1');
      expect(s.url.path, '/pair');
      expect(s.url.queryParameters['t'], 'test-token');
      expect(max(0, s.remaining.inSeconds), greaterThan(0));
    });
  });
}
