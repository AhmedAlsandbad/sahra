import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'cached_image.dart';

/// Average "vivid" colour of an image (Apple TV style ambient backgrounds).
/// Decodes a tiny thumbnail, so it is cheap; results are memoised.
class DominantColor {
  static final Map<String, Future<Color?>> _cache = {};

  static Future<Color?> of(String? url) {
    if (url == null || !url.startsWith('http')) return Future.value(null);
    final existing = _cache.remove(url);
    if (existing != null) {
      _cache[url] = existing;
      return existing;
    }
    if (_cache.length >= 256) _cache.remove(_cache.keys.first);
    final result = _compute(url);
    _cache[url] = result;
    // Don't memoise failures: a transient network/decode error would pin
    // the ambient tint to null for the whole session. Evict so a later
    // visit retries (the image layer negative-caches dead links itself).
    result.then((color) {
      if (color == null && identical(_cache[url], result)) _cache.remove(url);
    }).ignore();
    return result;
  }

  static Future<Color?> _compute(String url) async {
    try {
      final bytes = await DiskCachedImage.bytesOf(url);
      // A 24px tint never justifies decoding a huge payload; absurdly large
      // artwork (or a mislabelled file) is skipped rather than decoded.
      if (bytes.length > 12 * 1024 * 1024) return null;
      final codec = await ui.instantiateImageCodec(bytes, targetWidth: 24, targetHeight: 24);
      try {
        final frame = await codec.getNextFrame();
        try {
          final data = await frame.image.toByteData(format: ui.ImageByteFormat.rawRgba);
          if (data == null) return null;
          return _average(data);
        } finally {
          frame.image.dispose();
        }
      } finally {
        codec.dispose();
      }
    } catch (_) {
      return null;
    }
  }

  static Color? _average(ByteData data) {
    double r = 0, g = 0, b = 0, wSum = 0;
    for (var i = 0; i + 3 < data.lengthInBytes; i += 4) {
      final pr = data.getUint8(i), pg = data.getUint8(i + 1), pb = data.getUint8(i + 2), pa = data.getUint8(i + 3);
      if (pa < 128) continue;
      final hsl = HSLColor.fromColor(Color.fromARGB(255, pr, pg, pb));
      // Favour saturated mid-tones; ignore near-black / near-white pixels.
      if (hsl.lightness < 0.12 || hsl.lightness > 0.92) continue;
      final w = 0.2 + hsl.saturation;
      r += pr * w;
      g += pg * w;
      b += pb * w;
      wSum += w;
    }
    if (wSum == 0) return null;
    final c = Color.fromARGB(255, (r / wSum).round(), (g / wSum).round(), (b / wSum).round());
    // Keep it rich but dark enough for white text on top.
    final hsl = HSLColor.fromColor(c);
    return hsl
        .withSaturation((hsl.saturation * 1.15).clamp(0.0, 0.85))
        .withLightness(hsl.lightness.clamp(0.22, 0.42))
        .toColor();
  }
}
