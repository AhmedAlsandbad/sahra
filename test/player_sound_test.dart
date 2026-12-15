import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:sahra/data/models.dart';
import 'package:sahra/ui/screens/details_series.dart';
import 'package:sahra/ui/screens/player.dart';

void main() {
  test('audio device label prefers the description', () {
    expect(audioDeviceLabel(const AudioDevice('coreaudio/AirPods-ID', 'AirPods Pro')), 'AirPods Pro');
  });

  test('audio device label drops the backend prefix when there is no description', () {
    expect(audioDeviceLabel(const AudioDevice('coreaudio/BuiltInSpeaker', '')), 'BuiltInSpeaker');
  });

  test('night mode uses mpv dynamic normalisation', () {
    expect(nightAudioFilter, startsWith('lavfi=[dynaudnorm'));
  });

  test('series copies with the same quality get numbered chips', () {
    MediaItem copy(int id, String name) => MediaItem(kind: MediaKind.series, id: id, name: name, pQuality: 2);
    final a = copy(1, 'Show');
    final b = copy(2, 'Show HD');
    final uhd = MediaItem(kind: MediaKind.series, id: 3, name: 'Show 4K', pQuality: 4);
    final all = [uhd, a, b];
    expect(versionChipLabel(all, uhd), '4K');
    expect(versionChipLabel(all, a), 'HD');
    expect(versionChipLabel(all, b), 'HD 2');
  });
}
