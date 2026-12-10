import 'package:flutter_test/flutter_test.dart';
import 'package:sahra/core/smart_names.dart';
import 'package:sahra/data/models.dart';

MediaItem _ch(int id, String name) => MediaItem(kind: MediaKind.live, id: id, name: name);

void main() {
  tearDown(() => SmartNames.enabled = true);

  test('cleans channel names (Arabic + Latin) for display', () {
    expect(cleanChannelName('AR | MBC مصر HD'), 'MBC مصر');
    expect(cleanChannelName('AR: beIN SPORTS 1 4K ◉'), 'beIN SPORTS 1');
    expect(cleanChannelName('[AR] Al Jazeera |SD|'), 'Al Jazeera');
    expect(cleanChannelName('VIP | AR | MBC 2 FHD'), 'MBC 2');
    expect(cleanChannelName('🇪🇬 الحياة HD'), 'الحياة');
    expect(cleanChannelName('ON E FHD'), 'ON E');
    expect(cleanChannelName('BBC World News HEVC'), 'BBC World News');
    expect(cleanChannelName('HD'), 'HD', reason: 'never cleans a name to nothing');
  });

  test('cleans category names', () {
    expect(cleanCategoryName('VOD | AR | ACTION ⭐ [4K]'), 'ACTION');
    expect(cleanCategoryName('AR | مسلسلات رمضان'), 'مسلسلات رمضان');
  });

  test('raw names are kept and shown when Smart names is off', () {
    final m = _ch(1, 'AR | MBC مصر HD');
    expect(m.title, 'MBC مصر');
    expect(m.name, 'AR | MBC مصر HD');
    SmartNames.enabled = false;
    expect(m.title, 'AR | MBC مصر HD');
    expect(Category('c', 'AR | Sports').title, 'AR | Sports');
    expect(Category('c', 'AR | Sports', customName: 'My sports').title, 'My sports');
  });

  test('groups quality copies of a channel, best first, in first-seen order', () {
    final items = [
      _ch(1, 'beIN SPORTS 1 HD'),
      _ch(2, 'beIN SPORTS 1 4K'),
      _ch(3, 'MBC مصر'),
      _ch(4, 'beIN SPORTS 1 SD'),
      _ch(5, 'AR | MBC مصر FHD'),
      _ch(6, 'MBC مصر 2'),
    ];
    final groups = groupChannels(items);
    expect(groups.map((g) => g.variants.map((v) => v.id).toList()).toList(), [
      [2, 1, 4],
      [5, 3],
      [6],
    ]);
    expect(groups.first.primary.id, 2);
    expect(liveVariants[1]!.map((v) => v.id), [2, 1, 4]);

    SmartNames.enabled = false;
    expect(groupChannels(items).length, items.length);
  });

  test('fallback picks the best untried variant', () {
    expect(nextUntried([2, 1, 4], {2}), 1);
    expect(nextUntried([2, 1, 4], {2, 1}), 4);
    expect(nextUntried([2, 1, 4], {2, 1, 4}), isNull);
  });
}
