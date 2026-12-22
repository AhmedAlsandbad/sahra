import 'dart:async';
import 'dart:io' show SocketException;

import 'package:flutter_test/flutter_test.dart';
import 'package:sahra/core/login_input.dart';
import 'package:sahra/data/xtream_api.dart';

void main() {
  group('parseLoginInput', () {
    test('pasted get.php link fills username and password', () {
      final r = parseLoginInput(
          'http://srv.example.com:8080/get.php?username=mo123&password=secret&type=m3u_plus',
          '',
          '');
      expect(r.server, 'http://srv.example.com:8080');
      expect(r.username, 'mo123');
      expect(r.password, 'secret');
      expect(r.extracted, isTrue);
    });

    test('typed fields win over link credentials', () {
      final r = parseLoginInput(
          'http://srv.example.com/get.php?username=link&password=linkpw', 'typed', 'typedpw');
      expect(r.username, 'typed');
      expect(r.password, 'typedpw');
      expect(r.server, 'http://srv.example.com');
    });

    test('plain server passes through, trailing slash stripped', () {
      final r = parseLoginInput(' http://srv.example.com:8080/ ', ' u ', 'pw');
      expect(r.server, 'http://srv.example.com:8080');
      expect(r.username, 'u');
      expect(r.extracted, isFalse);
    });

    test('player_api path stripped', () {
      final r = parseLoginInput('srv.example.com/player_api.php', 'u', 'pw');
      expect(r.server, 'srv.example.com');
    });
  });

  group('validateServer', () {
    test('accepts host with port, with or without scheme', () {
      expect(validateServer('http://example.com:8080', ar: false), isNull);
      expect(validateServer('example.com:8080', ar: true), isNull);
    });
    test('rejects empty, spaces, and bare words in both languages', () {
      expect(validateServer('', ar: false), isNotNull);
      expect(validateServer('http://exa mple.com', ar: true), isNotNull);
      expect(validateServer('hello', ar: false), isNotNull);
    });
  });

  group('describeLoginError', () {
    test('auth failure is specific and bilingual', () {
      final e = XtreamException('Invalid username or password');
      expect(describeLoginError(e, ar: false), contains('Wrong username or password'));
      expect(describeLoginError(e, ar: true), contains('غلط'));
    });
    test('timeout, network, http classes differ', () {
      final timeout = describeLoginError(TimeoutException('x'), ar: false);
      final network = describeLoginError(const SocketException('x'), ar: false);
      final notFound = describeLoginError(XtreamException('HTTP 404'), ar: false);
      final serverDown = describeLoginError(XtreamException('HTTP 503'), ar: false);
      expect({timeout, network, notFound, serverDown}.length, 4);
    });
    test('never leaks raw exception text', () {
      final msg = describeLoginError(
          XtreamException('HTTP 500 for http://srv/?password=hunter2'), ar: false);
      expect(msg, isNot(contains('hunter2')));
    });
  });
}
