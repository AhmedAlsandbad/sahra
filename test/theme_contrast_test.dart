import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sahra/core/theme.dart';

/// WCAG contrast ratio between two opaque colours.
double _contrast(Color a, Color b) {
  final la = a.computeLuminance();
  final lb = b.computeLuminance();
  return (math.max(la, lb) + 0.05) / (math.min(la, lb) + 0.05);
}

void main() {
  test('semantic colours clear WCAG AA (4.5:1) on every palette', () {
    for (final p in Palette.all) {
      for (final (name, colour) in [
        ('live', p.live),
        ('error', p.error),
        ('success', p.success),
      ]) {
        for (final (bgName, bg) in [
          ('bg', p.bg),
          ('surface', p.surface),
          ('surface2', p.surface2),
        ]) {
          expect(
            _contrast(colour, bg),
            greaterThanOrEqualTo(4.5),
            reason: '${p.id} $name on $bgName',
          );
        }
      }
      // Text drawn on a live/destructive fill (LIVE badge, Remove).
      expect(
        _contrast(p.onLive, p.live),
        greaterThanOrEqualTo(4.5),
        reason: '${p.id} onLive on live',
      );
    }
  });

  test('getters follow the current palette', () {
    final before = Palette.current;
    addTearDown(() => Palette.current = before);
    Palette.current = Palette.light;
    expect(kError, Palette.light.error);
    expect(kSuccess, Palette.light.success);
    expect(kLive, Palette.light.live);
    expect(kOnLive, Palette.light.onLive);
    Palette.current = Palette.sahra;
    expect(kError, Palette.sahra.error);
  });
}
