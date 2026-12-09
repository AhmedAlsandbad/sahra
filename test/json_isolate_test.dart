import 'dart:convert';
import 'dart:typed_data';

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

  test('decodes bytes with BOM, surrounding whitespace and malformed UTF-8', () async {
    Uint8List bytes(List<int> b) => Uint8List.fromList(b);
    expect(decodeJsonBytes(bytes([])), isNull);
    expect(decodeJsonBytes(bytes(utf8.encode(' \r\n\t '))), isNull);
    expect(decodeJsonBytes(bytes([0xEF, 0xBB, 0xBF])), isNull);
    expect(decodeJsonBytes(bytes([0xEF, 0xBB, 0xBF, ...utf8.encode(' {"a":"é"} \n')])), {'a': 'é'});
    expect(decodeJsonBytes(bytes([...utf8.encode('["'), 0xFF, ...utf8.encode('"]')])), ['\uFFFD']);
    expect(() => decodeJsonBytes(bytes(utf8.encode('{bad'))), throwsA(isA<FormatException>()));
    expect(await decodeJsonBytesAsync(bytes(utf8.encode('[1, 2]'))), [1, 2]);

    final value = bigValue();
    final big = bytes([0xEF, 0xBB, 0xBF, ...utf8.encode('\n${jsonEncode(value)}\n')]);
    expect(big.length, greaterThanOrEqualTo(kJsonIsolateThreshold));
    expect(await decodeJsonBytesAsync(big), value);
  });
}
