import 'package:flutter_test/flutter_test.dart';
import 'package:sahra/core/player_ui.dart';

void main() {
  group('playerShortcutFallsThrough', () {
    bool falls({
      bool escape = false,
      bool enter = false,
      bool spaceOrArrow = false,
      bool textEditingFocused = false,
      bool digitEntryPending = false,
      bool controlFocused = false,
    }) =>
        playerShortcutFallsThrough(
          escape: escape,
          enter: enter,
          spaceOrArrow: spaceOrArrow,
          textEditingFocused: textEditingFocused,
          digitEntryPending: digitEntryPending,
          controlFocused: controlFocused,
        );

    test('channel search typing never triggers shortcuts, except Escape', () {
      // Letters, space, digits, backspace: all fall through to the field.
      expect(falls(textEditingFocused: true), isTrue);
      expect(falls(textEditingFocused: true, spaceOrArrow: true), isTrue);
      expect(falls(textEditingFocused: true, enter: true), isTrue);
      expect(falls(textEditingFocused: true, escape: true), isFalse,
          reason: 'Escape still closes the drawer');
    });

    test('Enter is a shortcut only while digit entry is pending', () {
      expect(falls(enter: true), isTrue, reason: 'focused button keeps Enter');
      expect(falls(enter: true, digitEntryPending: true), isFalse);
      expect(falls(enter: true, digitEntryPending: true, controlFocused: true),
          isFalse);
    });

    test('space/arrows belong to a focused button, slider or text field', () {
      expect(falls(spaceOrArrow: true, controlFocused: true), isTrue);
      expect(falls(spaceOrArrow: true), isFalse,
          reason: 'nothing focused: space pauses, arrows seek/zap');
      expect(falls(controlFocused: true), isFalse,
          reason: 'letter shortcuts still work with a button focused');
    });
  });

  group('playerChromeLayout', () {
    test('390px phone row drops panel controls and ±10s/zap', () {
      // 390 window - 12px padding each side = 366 row.
      final chrome = playerChromeLayout(366);
      expect(chrome.compact, isTrue);
      expect(chrome.showSpeed, isFalse, reason: 'speed lives in the tracks panel');
      expect(chrome.showPip, isFalse, reason: 'PiP lives in the tune panel');
      expect(chrome.showRecall, isFalse);
      expect(chrome.showTime, isFalse);
      expect(chrome.showNextEpisode, isFalse);
      expect(chrome.collapseVolumeSlider, isTrue,
          reason: 'volume slider lives in the tune panel');
      expect(chrome.showSeekOrZap, isFalse);
      // Worst remaining row (episode: play, volume, episodes, subtitles,
      // tune, fullscreen at 50 + 5x48) fits the 366 row.
      expect(50 + 5 * 48, lessThanOrEqualTo(366));
    });

    test('±10s/zap return once the worst row fits', () {
      expect(playerChromeLayout(399).showSeekOrZap, isFalse);
      final chrome = playerChromeLayout(400);
      expect(chrome.showSeekOrZap, isTrue);
      // Worst row with ±10s/zap: play + 7 buttons at 48.
      expect(50 + 7 * 48, lessThanOrEqualTo(400));
      expect(chrome.compact, isTrue, reason: 'still compact below 760');
      expect(chrome.showSpeed, isFalse);
    });

    test('wide row shows everything', () {
      expect(playerChromeLayout(759).compact, isTrue);
      final chrome = playerChromeLayout(760);
      expect(chrome.compact, isFalse);
      expect(chrome.showSeekOrZap, isTrue);
      expect(chrome.showTime, isTrue);
      expect(chrome.showNextEpisode, isTrue);
      expect(chrome.showSpeed, isTrue);
      expect(chrome.showPip, isTrue);
      expect(chrome.showRecall, isTrue);
      expect(chrome.collapseVolumeSlider, isFalse);
    });
  });
}
