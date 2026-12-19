/// Pure multiview geometry + resource budgeting (unit-tested, no Flutter).
///
/// Up to [multiviewMaxTiles] live tiles (Mo: 4 is enough, 9 is overkill). Layout ids match
/// SavedMultiview.layout strings; legacy ids map forward:
/// `side_by_side` -> `columns`, `three_up` -> `grid`.
const multiviewMaxTiles = 4;

const multiviewLayouts = {'grid', 'main_side', 'columns', 'focus_strip'};

String normalizeMultiviewLayout(String? id) => switch (id) {
      'side_by_side' => 'columns',
      'three_up' => 'grid',
      final v when multiviewLayouts.contains(v) => v!,
      _ => 'grid',
    };

/// Tile rectangles as (left, top, width, height) in a [w]x[h] area.
/// [focus] is the audible tile; only `focus_strip` geometry depends on it.
List<(double, double, double, double)> multiviewRects(
    String layout, int count, double w, double h, {int focus = 0}) {
  final n = count.clamp(1, multiviewMaxTiles);
  if (n == 1) return [(0, 0, w, h)];
  switch (normalizeMultiviewLayout(layout)) {
    case 'columns':
      // Tall side-by-side columns (2-3 read best; more get thin by choice).
      return [for (var i = 0; i < n; i++) (i * w / n, 0.0, w / n, h)];
    case 'main_side':
      final mainW = w * 0.7;
      final sideH = h / (n - 1);
      return [
        (0, 0, mainW, h),
        for (var i = 1; i < n; i++) (mainW, (i - 1) * sideH, w - mainW, sideH),
      ];
    case 'focus_strip':
      // Focused tile large on top, the rest in a bottom strip.
      final f = focus.clamp(0, n - 1);
      final mainH = h * 0.74;
      final stripW = w / (n - 1);
      var strip = 0;
      return [
        for (var i = 0; i < n; i++)
          if (i == f)
            (0.0, 0.0, w, mainH)
          else
            ((strip++) * stripW, mainH, stripW, h - mainH),
      ];
    default: // grid: 2=2x1, 3-4=2x2
      final cols = n <= 2 ? n : 2;
      final rows = (n / cols).ceil();
      return [
        for (var i = 0; i < n; i++)
          ((i % cols) * w / cols, (i ~/ cols) * h / rows, w / cols, h / rows),
      ];
  }
}

/// Per-tile mpv buffer budget: demuxer 32MiB / back 8MiB per tile at
/// 2-4 tiles (total ceiling 128+32MiB), cache 10s. Plus each Player's
/// fixed 12MiB bufferSize, worst case 4 tiles ≈ 208MiB configured.
({int demuxerMiB, int backMiB, int cacheSecs}) multiviewBufferCaps(int count) {
  final n = count.clamp(1, multiviewMaxTiles);
  final demuxer = (128 ~/ n).clamp(8, 32);
  return (
    demuxerMiB: demuxer,
    backMiB: (demuxer ~/ 4).clamp(2, 8),
    cacheSecs: 10,
  );
}

/// True when adding one more tile would exceed the account's known
/// simultaneous-connection limit, so the user must confirm first.
bool multiviewNeedsConfirm(int currentTiles, int? maxConnections) =>
    maxConnections != null && maxConnections >= 1 && currentTiles + 1 > maxConnections;
