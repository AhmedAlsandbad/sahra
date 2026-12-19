/// Texture-size buckets for multiview tiles.
///
/// A tile only ever shows a fraction of the window, so decoding and
/// uploading a full-resolution (often 1080p/4K) texture per tile wastes
/// GPU memory and bandwidth — four 4K tiles composite ~33M pixels into a
/// window that displays a fraction of that. Capping the video output at
/// roughly the tile's share of a large window keeps tiles sharp while
/// cutting texture area by 4-20x.
///
/// Returns null for "no cap" (a single tile fills the window, like the
/// main player). [layout] is the SavedMultiview layout id; [focus] is the
/// audible tile (only `focus_strip` depends on it).
(int, int)? multiviewTextureBucket(String layout, int count, int index, {int focus = 0}) {
  if (count <= 1) return null;
  return switch (layout) {
    // Hero tile takes 70% of the width; side tiles stack in the rest.
    'main_side' => index == 0 ? (1280, 720) : (640, 360),
    // Focused tile large on top; the strip tiles are thumbnails.
    'focus_strip' => index == focus ? (1280, 720) : (480, 270),
    // Two tiles side by side are each half the window; three or four
    // shrink to quarter-ish shares in every other arrangement.
    _ => count == 2 ? (960, 540) : (854, 480),
  };
}
