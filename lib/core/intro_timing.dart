/// Whether playback is inside a known intro. Earlier scenes are left intact.
bool isInsideIntro(int positionMs, int? startMs, int? endMs) {
  if (startMs == null || endMs == null || startMs < 0 || endMs <= startMs) return false;
  return positionMs >= startMs && positionMs < endMs - 1500;
}
