import 'package:flutter_test/flutter_test.dart';
import 'package:sahra/core/buffer_profile.dart';
import 'package:sahra/data/accounts.dart';

void main() {
  test('paused survives a json round trip and defaults to on', () {
    const a = AccountInfo(id: 'a', name: 'Home', server: 'http://x', username: 'u');
    expect(a.toJson().containsKey('paused'), isFalse);
    final p = AccountInfo.fromJson(a.copyWith(paused: true).toJson());
    expect(p.paused, isTrue);
    expect(AccountInfo.fromJson(a.toJson()).paused, isFalse);
    expect(p.copyWith(name: 'New').paused, isTrue);
  });

  test('buffer modes: smoother buffers more and waits longer', () {
    for (final live in [true, false]) {
      final fast = bufferOptions(BufferMode.fast, live: live);
      final bal = bufferOptions(BufferMode.balanced, live: live);
      final smooth = bufferOptions(BufferMode.smooth, live: live);
      int secs(Map<String, String> m) => int.parse(m['cache-secs']!);
      double wait(Map<String, String> m) => double.parse(m['cache-pause-wait']!);
      expect(secs(fast) < secs(bal) && secs(bal) < secs(smooth), isTrue);
      expect(wait(fast) <= wait(bal) && wait(bal) < wait(smooth), isTrue);
      expect(smooth['cache-pause-initial'], 'yes');
    }
    expect(bufferOptions(BufferMode.fast, live: true)['cache-pause-initial'], 'no');
    expect(BufferMode.parse(null), BufferMode.balanced);
    expect(BufferMode.parse('smooth'), BufferMode.smooth);
  });
}
