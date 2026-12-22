import 'package:flutter_test/flutter_test.dart';
import 'package:sahra/core/minute_tick.dart';

void main() {
  test('delayToNextMinute aligns to the wall-clock minute', () {
    expect(
      delayToNextMinute(DateTime(2026, 1, 1, 12, 30, 0)),
      const Duration(minutes: 1),
    );
    expect(
      delayToNextMinute(DateTime(2026, 1, 1, 12, 30, 45)),
      const Duration(seconds: 15),
    );
    expect(
      delayToNextMinute(DateTime(2026, 1, 1, 12, 30, 59, 500)),
      const Duration(milliseconds: 500),
    );
    expect(
      delayToNextMinute(DateTime(2026, 1, 1, 12, 30, 0, 1)),
      const Duration(milliseconds: 59999),
    );
  });
}
