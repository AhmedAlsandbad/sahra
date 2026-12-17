/// How much the player buffers before and during playback.
///
/// Stutter on IPTV almost always means the buffer ran dry: the panel sent
/// data slower than it plays for a moment. A bigger buffer and a short
/// wait before starting ride out those dips, at the cost of a slower start.
enum BufferMode {
  fast('fast'),
  balanced('balanced'),
  smooth('smooth');

  final String key;
  const BufferMode(this.key);

  static const kvKey = 'buffer_mode';

  static BufferMode parse(String? v) =>
      BufferMode.values.firstWhere((m) => m.key == v, orElse: () => BufferMode.balanced);
}

/// libmpv cache options for [mode], for a live channel or on-demand title.
Map<String, String> bufferOptions(BufferMode mode, {required bool live}) {
  final (secs, maxMb, backMb, ahead, initial, wait) = live
      ? switch (mode) {
          BufferMode.fast => (10, 64, 16, 8, false, 1.0),
          BufferMode.balanced => (20, 96, 16, 15, true, 1.0),
          BufferMode.smooth => (45, 160, 16, 30, true, 4.0),
        }
      : switch (mode) {
          BufferMode.fast => (60, 128, 32, 30, true, 1.0),
          BufferMode.balanced => (120, 256, 48, 60, true, 2.0),
          BufferMode.smooth => (300, 512, 64, 180, true, 5.0),
        };
  return {
    'cache-secs': '$secs',
    'demuxer-max-bytes': '${maxMb}MiB',
    'demuxer-max-back-bytes': '${backMb}MiB',
    'demuxer-readahead-secs': '$ahead',
    'cache-pause-initial': initial ? 'yes' : 'no',
    'cache-pause-wait': wait.toStringAsFixed(1),
  };
}
