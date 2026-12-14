import 'package:flutter_test/flutter_test.dart';
import 'package:sahra/ui/screens/player.dart';

void main() {
  final tracks = [
    (id: '1', title: 'English 5.1', language: 'eng'),
    (id: '2', title: 'Arabic Dub', language: 'ara'),
    (id: '3', title: 'Arabic Original', language: 'ara'),
  ];

  test('same language and title wins', () {
    expect(matchTrack(tracks, language: 'ara', title: 'Arabic Original'), 2);
  });

  test('falls back to the same language when titles differ between episodes', () {
    expect(matchTrack(tracks, language: 'ARA', title: 'Arabic'), 1);
  });

  test('matches by title when the track has no language', () {
    final noLang = [(id: '1', title: 'Main', language: null), (id: '2', title: 'Commentary', language: null)];
    expect(matchTrack(noLang, title: 'commentary'), 1);
  });

  test('no match keeps the episode default', () {
    expect(matchTrack(tracks, language: 'fre'), isNull);
    expect(matchTrack(tracks), isNull);
  });
}
