import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:sahra/core/json_isolate.dart';

void main() {
  Map<String, dynamic> bigValue() => {
        'episodes': {
          for (var s = 1; s <= 10; s++)
            '$s': [
              for (var e = 1; e <= 400; e++) {'id': '${s * 1000 + e}', 'title': 'Episode $e', 'season': s},
            ],
        },
      };

  test('decodes small payloads inline', () async {
    const source = '{"a":1,"b":[true,null,"x"]}';
    expect(source.length, lessThan(kJsonIsolateThreshold));
    expect(await decodeJsonAsync(source), {
      'a': 1,
      'b': [true, null, 'x'],
    });
  });

  test('decodes large payloads on a background isolate', () async {
    final value = bigValue();
    final source = jsonEncode(value);
    expect(source.length, greaterThanOrEqualTo(kJsonIsolateThreshold));
    expect(await decodeJsonAsync(source), value);
  });

  test('reports invalid JSON as FormatException on both paths', () async {
    await expectLater(decodeJsonAsync('{bad'), throwsA(isA<FormatException>()));
    final bigBad = '${jsonEncode(bigValue())}}';
    expect(bigBad.length, greaterThanOrEqualTo(kJsonIsolateThreshold));
    await expectLater(decodeJsonAsync(bigBad), throwsA(isA<FormatException>()));
  });

  test('encodes small and large values like jsonEncode', () async {
    const small = {'a': 1, 'b': 'two'};
    expect(isLargeJsonValue(small), isFalse);
    expect(await encodeJsonAsync(small), jsonEncode(small));

    final big = bigValue();
    expect(isLargeJsonValue(big), isTrue);
    expect(await encodeJsonAsync(big), jsonEncode(big));
  });

  test('treats a single huge string as large', () {
    expect(isLargeJsonValue({'s': 'x' * kJsonIsolateThreshold}), isTrue);
    expect(isLargeJsonValue({'s': 'x'}), isFalse);
  });
}
