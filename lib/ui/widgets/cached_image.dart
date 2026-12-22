import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../../core/theme.dart';
import 'smooth_scroll.dart';

/// Network image provider with a persistent on-disk cache, so posters load
/// instantly on every launch after the first.
///
/// The disk cache is LRU-bounded (~500 MB, pruned in the background at init
/// and after enough new writes), failures are negative-cached in memory for
/// 10 minutes so dead provider links aren't refetched on every rebuild, and
/// network fetches are capped at 8 concurrent with absurd payloads
/// (>25 MB, non-image content type, unknown magic bytes) rejected before
/// they reach disk.
@immutable
class DiskCachedImage extends ImageProvider<DiskCachedImage> {
  final String url;
  DiskCachedImage(this.url);

  static const _maxCacheBytes = 500 * 1024 * 1024;
  static const _maxPayloadBytes = 25 * 1024 * 1024;
  static const _negativeTtl = Duration(minutes: 10);
  static const _maxConcurrentFetches = 8;
  static const _pruneGrace = Duration(hours: 1);
  static const _touchInterval = Duration(hours: 6);

  static String? _dir;
  static final http.Client _client = http.Client();
  static final Map<String, Future<Uint8List>> _inflight = {};

  /// url -> when it last failed; dead links fail fast for [_negativeTtl].
  static final Map<String, DateTime> _failed = {};

  /// path -> last mtime touch, so cache hits don't rewrite metadata often.
  static final Map<String, DateTime> _touched = {};

  static int _activeFetches = 0;
  static final Queue<Completer<void>> _fetchWaiters = Queue();
  static int _bytesWrittenSincePrune = 0;
  static bool _pruning = false;

  static Future<void> init(String dir) async {
    await Directory(dir).create(recursive: true);
    _dir = dir;
    // Bound the cache without blocking startup on a directory walk.
    unawaited(_prune());
  }

  @override
  Future<DiskCachedImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture<DiskCachedImage>(this);

  @override
  ImageStreamCompleter loadImage(DiskCachedImage key, ImageDecoderCallback decode) =>
      MultiFrameImageStreamCompleter(codec: _load(key, decode), scale: 1.0, debugLabel: url);

  static Future<ui.Codec> _load(DiskCachedImage key, ImageDecoderCallback decode) async {
    final bytes = await _bytes(key.url);
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    return decode(buffer);
  }

  /// Raw (disk-cached) bytes of an image URL.
  static Future<Uint8List> bytesOf(String url) => _bytes(url);

  static Future<Uint8List> _bytes(String url) {
    final existing = _inflight[url];
    if (existing != null) return existing;
    final failedAt = _failed[url];
    if (failedAt != null) {
      if (DateTime.now().difference(failedAt) < _negativeTtl) {
        return Future.error(HttpException('Image recently failed', uri: Uri.tryParse(url)));
      }
      _failed.remove(url);
    }
    final f = _fetch(url);
    _inflight[url] = f;
    f.then((_) {
      _failed.remove(url);
    }, onError: (_) {
      _failed.remove(url);
      _failed[url] = DateTime.now();
      if (_failed.length > 512) _failed.remove(_failed.keys.first);
    }).ignore();
    f.whenComplete(() => _inflight.remove(url)).ignore();
    return f;
  }

  static Future<Uint8List> _fetch(String url) async {
    final dir = _dir;
    File? file;
    if (dir != null) {
      file = File(p.join(dir, md5.convert(utf8.encode(url)).toString()));
      try {
        final b = await file.readAsBytes();
        if (b.isNotEmpty && _looksLikeImage(b)) {
          _touch(file);
          return b;
        }
        if (b.isNotEmpty) unawaited(file.delete().then((_) {}, onError: (_) {}));
      } on FileSystemException {
        // Not cached yet (or unreadable): fall through to the network.
      }
    }
    final bytes = await _download(url);
    if (file != null) unawaited(_store(file, bytes));
    return bytes;
  }

  static Future<Uint8List> _download(String url) async {
    await _acquireFetchSlot();
    try {
      final request = http.Request('GET', Uri.parse(url));
      final res = await _client.send(request).timeout(const Duration(seconds: 20));
      if (res.statusCode != 200) {
        res.stream.drain<void>().ignore();
        throw HttpException('Image HTTP ${res.statusCode}', uri: Uri.parse(url));
      }
      final declared = res.contentLength;
      if (declared != null && declared > _maxPayloadBytes) {
        res.stream.drain<void>().ignore();
        throw HttpException('Image too large ($declared bytes)', uri: Uri.parse(url));
      }
      final type = res.headers['content-type']?.split(';').first.trim().toLowerCase();
      if (type != null &&
          type.isNotEmpty &&
          !type.startsWith('image/') &&
          type != 'application/octet-stream') {
        res.stream.drain<void>().ignore();
        throw HttpException('Image content-type $type', uri: Uri.parse(url));
      }
      if (type == 'image/svg+xml') {
        res.stream.drain<void>().ignore();
        throw HttpException('Image content-type $type', uri: Uri.parse(url));
      }
      final builder = BytesBuilder(copy: false);
      await for (final chunk in res.stream.timeout(const Duration(seconds: 20))) {
        builder.add(chunk);
        if (builder.length > _maxPayloadBytes) {
          throw HttpException('Image too large', uri: Uri.parse(url));
        }
      }
      final bytes = builder.takeBytes();
      if (bytes.isEmpty || !_looksLikeImage(bytes)) {
        throw HttpException('Image payload is not an image', uri: Uri.parse(url));
      }
      return bytes;
    } finally {
      _releaseFetchSlot();
    }
  }

  static Future<void> _acquireFetchSlot() {
    if (_activeFetches < _maxConcurrentFetches) {
      _activeFetches++;
      return Future.value();
    }
    final waiter = Completer<void>();
    _fetchWaiters.add(waiter);
    return waiter.future;
  }

  static void _releaseFetchSlot() {
    if (_fetchWaiters.isNotEmpty) {
      // Hand the slot straight to the next waiter; count stays the same.
      _fetchWaiters.removeFirst().complete();
    } else {
      _activeFetches--;
    }
  }

  /// Magic-byte sniff for the formats Flutter can decode (plus AVIF/HEIC
  /// brands some platforms handle). Rejects HTML error pages served as 200.
  static bool _looksLikeImage(Uint8List b) {
    if (b.length < 12) return false;
    bool at(int i, List<int> sig) {
      for (var j = 0; j < sig.length; j++) {
        if (b[i + j] != sig[j]) return false;
      }
      return true;
    }

    if (at(0, [0xFF, 0xD8, 0xFF])) return true; // JPEG
    if (at(0, [0x89, 0x50, 0x4E, 0x47])) return true; // PNG
    if (at(0, [0x47, 0x49, 0x46, 0x38])) return true; // GIF8
    if (at(0, [0x52, 0x49, 0x46, 0x46]) && at(8, [0x57, 0x45, 0x42, 0x50])) return true; // WebP
    if (at(0, [0x42, 0x4D])) return true; // BMP
    if (at(4, [0x66, 0x74, 0x79, 0x70])) {
      // ISO-BMFF brand: avif / avis / heic / heix / mif1 / mif2
      final brand = String.fromCharCodes(b.sublist(8, 12));
      return const {'avif', 'avis', 'heic', 'heix', 'mif1', 'mif2'}.contains(brand);
    }
    return false;
  }

  static void _touch(File file) {
    final now = DateTime.now();
    final last = _touched[file.path];
    if (last != null && now.difference(last) < _touchInterval) return;
    _touched[file.path] = now;
    if (_touched.length > 4096) _touched.remove(_touched.keys.first);
    unawaited(file.setLastModified(now).then((_) {}, onError: (_) {}));
  }

  static Future<void> _store(File file, Uint8List bytes) async {
    try {
      // Write beside the target, then rename, so a crash mid-write never
      // leaves a truncated file under the cache key.
      final tmp = File('${file.path}.tmp$pid');
      await tmp.writeAsBytes(bytes, flush: false);
      await tmp.rename(file.path);
      _touched[file.path] = DateTime.now();
      _bytesWrittenSincePrune += bytes.length;
      if (_bytesWrittenSincePrune > 50 * 1024 * 1024) {
        _bytesWrittenSincePrune = 0;
        unawaited(_prune());
      }
    } catch (_) {
      // Cache write failures must never break image display.
    }
  }

  /// Delete oldest-mtime files until the cache is under 90% of the cap.
  /// Files touched within [_pruneGrace] are left alone (likely in use).
  static Future<void> _prune() async {
    final dir = _dir;
    if (dir == null || _pruning) return;
    _pruning = true;
    try {
      final entries = <({File file, int size, DateTime modified})>[];
      var total = 0;
      await for (final entity in Directory(dir).list()) {
        if (entity is! File) continue;
        try {
          final stat = await entity.stat();
          if (stat.size == 0) {
            unawaited(entity.delete().then((_) {}, onError: (_) {}));
            continue;
          }
          entries.add((file: entity, size: stat.size, modified: stat.modified));
          total += stat.size;
        } catch (_) {
          // Vanished mid-walk; ignore.
        }
      }
      if (total <= _maxCacheBytes) return;
      entries.sort((a, b) => a.modified.compareTo(b.modified));
      final target = (_maxCacheBytes * 0.9).round();
      final cutoff = DateTime.now().subtract(_pruneGrace);
      for (final e in entries) {
        if (total <= target) break;
        if (e.modified.isAfter(cutoff)) continue;
        try {
          await e.file.delete();
          total -= e.size;
          _touched.remove(e.file.path);
        } catch (_) {}
      }
    } catch (_) {
      // Pruning is best-effort.
    } finally {
      _pruning = false;
    }
  }

  @override
  bool operator ==(Object other) => other is DiskCachedImage && other.url == url;

  @override
  int get hashCode => url.hashCode;
}

bool _validUrl(String? u) =>
    u != null && (u.startsWith('http://') || u.startsWith('https://'));

/// Cached, decoded-at-display-size image with a graceful fallback.
class NetImage extends StatelessWidget {
  final String? url;
  final BoxFit fit;
  final double? decodeWidth;

  /// Hard cap on decoded physical width, whatever the DPR (hero art:
  /// 1280 logical on a 2x display would otherwise decode 2560px wide).
  final int? maxPhysicalWidth;
  final String? fallbackText;
  final Alignment alignment;

  /// Sampling quality. [FilterQuality.low] (bilinear) is plenty for posters
  /// and logos decoded near display size; hero/details art passes medium.
  final FilterQuality filterQuality;

  /// Shown instead of the "no artwork" card when the URL is missing or fails.
  final Widget? fallback;

  NetImage(
    this.url, {
    super.key,
    this.fit = BoxFit.cover,
    this.decodeWidth,
    this.maxPhysicalWidth,
    this.fallbackText,
    this.alignment = Alignment.center,
    this.fallback,
    this.filterQuality = FilterQuality.low,
  });

  @override
  Widget build(BuildContext context) {
    if (!_validUrl(url)) return fallback ?? _Fallback(fallbackText);
    final dpr = MediaQuery.devicePixelRatioOf(context);
    ImageProvider provider = DiskCachedImage(url!);
    if (decodeWidth != null) {
      var w = (decodeWidth! * dpr).round();
      if (maxPhysicalWidth != null && w > maxPhysicalWidth!) w = maxPhysicalWidth!;
      provider = ResizeImage(provider, width: w, allowUpscaling: false);
    }
    return Image(
      image: provider,
      fit: fit,
      alignment: alignment,
      gaplessPlayback: true,
      filterQuality: filterQuality,
      frameBuilder: (context, child, frame, sync) {
        // No fade for memory-cache hits (sync) or while scrolling: dozens of
        // simultaneous opacity animations during a fling are pure raster cost.
        if (sync || isScrolling(context)) return child;
        if (frame != null) return child;
        // Still loading: a soft surface instead of a blank hole, so
        // grids read as "posters coming" rather than broken layout.
        return Stack(fit: StackFit.expand, children: [
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [kSurface2, kSurface],
              ),
            ),
          ),
          AnimatedOpacity(
            opacity: 0,
            duration: const Duration(milliseconds: 220),
            child: child,
          ),
        ]);
      },
      errorBuilder: (_, __, ___) => fallback ?? _Fallback(fallbackText),
    );
  }
}

class _Fallback extends StatelessWidget {
  final String? text;
  const _Fallback(this.text);

  @override
  Widget build(BuildContext context) {
    // A deliberate "no artwork" card: soft gradient, film glyph, title.
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color.lerp(kSurface2, Palette.current.glow, 0.45)!, kSurface],
        ),
      ),
      alignment: Alignment.center,
      child: LayoutBuilder(builder: (context, c) {
        // Tiny slots (channel logos in lists) get just a scaled glyph.
        if (c.maxHeight < 90 || c.maxWidth < 70) {
          return Icon(Icons.movie_creation_outlined,
              color: kMuted.withValues(alpha: 0.7), size: (c.biggest.shortestSide * 0.5).clamp(10.0, 22.0));
        }
        return Padding(
          padding: const EdgeInsets.all(12),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.movie_creation_outlined, color: kMuted.withValues(alpha: 0.7), size: 28),
            if (text != null) ...[
              const SizedBox(height: 10),
              Flexible(
                child: Text(
                  text!,
                  textAlign: TextAlign.center,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: kText, fontSize: 13, fontWeight: FontWeight.w600, height: 1.3),
                ),
              ),
            ],
          ]),
        );
      }),
    );
  }
}
