import 'dart:async';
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

/// Network image provider with a persistent on-disk cache, so posters load
/// instantly on every launch after the first.
@immutable
class DiskCachedImage extends ImageProvider<DiskCachedImage> {
  final String url;
  DiskCachedImage(this.url);

  static String? _dir;
  static final http.Client _client = http.Client();
  static final Map<String, Future<Uint8List>> _inflight = {};

  static Future<void> init(String dir) async {
    await Directory(dir).create(recursive: true);
    _dir = dir;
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
    final f = _fetch(url);
    _inflight[url] = f;
    f.whenComplete(() => _inflight.remove(url)).ignore();
    return f;
  }

  static Future<Uint8List> _fetch(String url) async {
    final dir = _dir;
    File? file;
    if (dir != null) {
      file = File(p.join(dir, md5.convert(utf8.encode(url)).toString()));
      if (await file.exists()) {
        final b = await file.readAsBytes();
        if (b.isNotEmpty) return b;
      }
    }
    final res = await _client.get(Uri.parse(url)).timeout(Duration(seconds: 20));
    if (res.statusCode != 200 || res.bodyBytes.isEmpty) {
      throw HttpException('Image HTTP ${res.statusCode}', uri: Uri.parse(url));
    }
    if (file != null) {
      unawaited(file.writeAsBytes(res.bodyBytes).then((_) {}, onError: (_) {}));
    }
    return res.bodyBytes;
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
      filterQuality: FilterQuality.medium,
      frameBuilder: (context, child, frame, sync) {
        if (sync) return child;
        return AnimatedOpacity(
          opacity: frame == null ? 0 : 1,
          duration: Duration(milliseconds: 220),
          child: child,
        );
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
