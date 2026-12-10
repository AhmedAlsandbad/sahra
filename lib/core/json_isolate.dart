import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

/// JSON strings at least this long (in UTF-16 code units) are decoded on a
/// background isolate. Smaller payloads are decoded inline, where spawning
/// an isolate would cost more than it saves.
const int kJsonIsolateThreshold = 64 * 1024;

/// Values with at least this many JSON nodes (maps, lists and scalars) are
/// encoded on a background isolate.
const int kJsonEncodeNodeThreshold = 4000;

/// Decodes [source] like [jsonDecode], moving large payloads off the calling
/// isolate so big provider responses don't block the UI thread.
///
/// Throws [FormatException] for invalid JSON on both paths.
Future<dynamic> decodeJsonAsync(String source) {
  if (source.length < kJsonIsolateThreshold) {
    return Future<dynamic>.sync(() => jsonDecode(source));
  }
  return Isolate.run<dynamic>(() => jsonDecode(source));
}

/// Decodes UTF-8 JSON straight from bytes (malformed UTF-8 is replaced,
/// as with `utf8.decode(allowMalformed: true)`), without first building the
/// whole body as a String. Returns null when the body is empty or only
/// whitespace; a leading UTF-8 byte order mark is skipped.
Object? decodeJsonBytes(Uint8List bytes) {
  final start = jsonPayloadStart(bytes);
  if (start < 0) return null;
  final payload = start == 0 ? bytes : Uint8List.sublistView(bytes, start);
  return const Utf8Decoder(allowMalformed: true).fuse(const JsonDecoder()).convert(payload);
}

/// Like [decodeJsonBytes], on a background isolate for large bodies.
Future<dynamic> decodeJsonBytesAsync(Uint8List bytes) {
  if (bytes.length < kJsonIsolateThreshold) {
    return Future<dynamic>.sync(() => decodeJsonBytes(bytes));
  }
  return Isolate.run<dynamic>(() => decodeJsonBytes(bytes));
}

/// Index of the first byte after an optional UTF-8 BOM and leading JSON
/// whitespace, or -1 if there is nothing else.
int jsonPayloadStart(Uint8List bytes) {
  var i = 0;
  if (bytes.length >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF) i = 3;
  while (i < bytes.length) {
    final b = bytes[i];
    if (b != 0x20 && b != 0x09 && b != 0x0A && b != 0x0D) return i;
    i++;
  }
  return -1;
}

/// Encodes [value] like [jsonEncode], moving large values off the calling
/// isolate. [value] must only contain JSON-compatible data (maps, lists,
/// strings, numbers, booleans and null).
Future<String> encodeJsonAsync(Object? value) {
  if (!isLargeJsonValue(value)) {
    return Future<String>.sync(() => jsonEncode(value));
  }
  return Isolate.run<String>(() => jsonEncode(value));
}

/// Cheaply estimates whether [value] is big enough to encode in the
/// background, stopping as soon as [threshold] nodes have been seen.
bool isLargeJsonValue(Object? value, {int threshold = kJsonEncodeNodeThreshold}) {
  var seen = 0;
  final stack = <Object?>[value];
  while (stack.isNotEmpty) {
    final v = stack.removeLast();
    if (++seen >= threshold) return true;
    if (v is Map) {
      stack.addAll(v.values);
    } else if (v is List) {
      stack.addAll(v);
    } else if (v is String && v.length >= kJsonIsolateThreshold) {
      return true;
    }
  }
  return false;
}
