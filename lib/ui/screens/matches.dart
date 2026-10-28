import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/layout.dart';
import '../../core/normalize.dart';
import '../../core/strings.dart';
import '../../core/theme.dart';
import '../../data/epg_repo.dart';
import '../../data/football_fixtures.dart';
import '../../data/matches.dart';
import '../../data/models.dart';
import '../../state/app_state.dart';
import '../launcher.dart';
import '../widgets/cards.dart';
import '../widgets/cached_image.dart';
import '../widgets/smooth_scroll.dart';

/// Sports hub: live match on top, upcoming fixtures from your channels' guide,
/// your teams' highlights, then every sports channel.
class MatchesScreen extends StatefulWidget {
  const MatchesScreen({super.key});

  @override
  State<MatchesScreen> createState() => _MatchesScreenState();
}

Color teamColor(String id) => switch (id) {
  'ahly' || 'egypt' || 'arsenal' || 'united' => const Color(0xFFE5243B),
  'city' => const Color(0xFF68B7E8),
  'barcelona' => const Color(0xFFAF3450),
  _ => const Color(0xFFFEBE10),
};

class _MatchesScreenState extends State<MatchesScreen> {
  final _sc = SmoothScrollController();
  final app = AppState.instance;
  int _version = -1;
  String? _team; // null = all teams
  List<Category> _cats = const [];
  String? _cat;
  List<MediaItem> _channels = const [];
  int _channelLimit = 60;
  final Map<String, List<MediaItem>> _teamVod = {};
  final Map<String, List<MediaItem>> _teamLive = {};

  List<MatchSlot> _schedule = const [];
  bool _scanning = false;
  bool _scanFailed = false;
  SportsChannels? _sports;
  DateTime? _scannedAt;
  List<ExternalFixture> _fixtures = const [];
  bool _loadingFixtures = false;
  bool _fixtureError = false;
  String? _fixtureKey;
  String? _league;

  @override
  void initState() {
    super.initState();
    _fixtureKey = app.db.getKv('football_api_key');
    app.catalogTick.addListener(_onCatalogChange);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _scan();
      _loadFixtures();
    });
  }

  @override
  void dispose() {
    _sc.dispose();
    app.catalogTick.removeListener(_onCatalogChange);
    super.dispose();
  }

  void _onCatalogChange() {
    final key = app.db.getKv('football_api_key');
    if (key != _fixtureKey) {
      _fixtureKey = key;
      unawaited(_loadFixtures());
    }
  }

  Future<void> _loadFixtures({bool force = false}) async {
    if (_loadingFixtures || !mounted) return;
    final service = FootballFixtures(app.db);
    if ((_fixtureKey ?? '').isEmpty) {
      setState(() { _fixtures = const []; _fixtureError = false; });
      return;
    }
    final loadKey = _fixtureKey;
    setState(() { _loadingFixtures = true; _fixtureError = false; });
    try {
      final fixtures = await service.load(force: force);
      if (!mounted || _fixtureKey != loadKey) return;
      setState(() => _fixtures = fixtures);
    } catch (_) {
      if (!mounted || _fixtureKey != loadKey) return;
      setState(() { _fixtures = service.cached(); _fixtureError = true; });
    } finally {
      if (mounted) {
        setState(() => _loadingFixtures = false);
        if (_fixtureKey != loadKey) unawaited(_loadFixtures());
      }
    }
  }

  bool _forTeam(ExternalFixture fixture, String? team) {
    if (team == null) return true;
    final names = '${fixture.home} ${fixture.away}'.toLowerCase();
    final key = switch (team) {
      'ahly' => 'al ahly', 'madrid' => 'real madrid', 'egypt' => 'egypt',
      'city' => 'manchester city', 'arsenal' => 'arsenal',
      'united' => 'manchester united', 'barcelona' => 'barcelona', _ => '',
    };
    return key.isNotEmpty && names.contains(key);
  }

  bool _forLeague(ExternalFixture fixture) {
    if (_league == null) return true;
    final name = fixture.league.toLowerCase();
    return switch (_league) {
      'england' => fixture.country.toLowerCase() == 'england' && name.contains('premier league'),
      'spain' => fixture.country.toLowerCase() == 'spain' && (name.contains('la liga') || name.contains('primera division')),
      'champions' => name.contains('champions league'),
      'europa' => name.contains('europa league'),
      _ => true,
    };
  }

  Future<void> _scan({bool force = false}) async {
    if (_scanning) return;
    final acc = app.account;
    if (acc == null) return;
    _sports = SportsChannels.load(app.catalog, app.prefs.hiddenSections);
    setState(() => _schedule = MatchFinder.find(app.epg, _sports!));
    final last = int.tryParse(app.db.getKv('matches_scan_at') ?? '') ?? 0;
    final stale = DateTime.now().millisecondsSinceEpoch - last > EpgRepo.maxAge.inMilliseconds;
    if (!force && !stale) {
      _scannedAt = DateTime.fromMillisecondsSinceEpoch(last);
      return;
    }
    setState(() {
      _scanning = true;
      _scanFailed = false;
    });
    try {
      if (force) app.db.raw.execute('DELETE FROM epg_fetch');
      await refreshEpgInBackground(app.db.path, acc, _sports!.representatives.map((m) => m.id).toList());
      app.db.setKv('matches_scan_at', '${DateTime.now().millisecondsSinceEpoch}');
      _scannedAt = DateTime.now();
    } catch (_) {
      _scanFailed = true;
    }
    if (!mounted) return;
    setState(() {
      _scanning = false;
      _schedule = MatchFinder.find(app.epg, _sports!);
    });
  }

  void _reload() {
    final v = app.catalogTick.value * 1000 + app.layoutTick.value;
    if (_version == v) return;
    _version = v;
    final hidden = app.prefs.hiddenSections;
    _cats = app.catalog
        .categories(MediaKind.live)
        .where((c) => !hidden.contains('live:${c.id}') && sportsCategoryPattern.hasMatch(c.name))
        .toList();
    if (_cat != null && !_cats.any((c) => c.id == _cat)) _cat = null;
    _loadChannels();

    for (final t in kTeams) {
      final found = <String, MediaItem>{};
      for (final a in t.include) {
        for (final m in app.catalog.search(a, limit: 120)) {
          if (t.matches(m.norm)) found['${m.kind.key}:${m.id}'] = m;
        }
      }
      final all = found.values.toList()..sort((a, b) => b.added.compareTo(a.added));
      _teamVod[t.id] = dedupeItems(all.where((m) => m.kind != MediaKind.live), limit: 30);
      _teamLive[t.id] = all.where((m) => m.kind == MediaKind.live).take(20).toList();
    }
  }

  void _loadChannels() {
    _channelLimit = 60;
    if (_cat != null) {
      _channels = app.catalog.items(MediaKind.live, categoryId: _cat);
    } else {
      final out = <MediaItem>[];
      for (final c in _cats) {
        out.addAll(app.catalog.items(MediaKind.live, categoryId: c.id));
        if (out.length > 800) break;
      }
      _channels = out;
    }
  }

  String _when(S s, DateTime t) {
    final now = DateTime.now();
    final diff = DateTime(t.year, t.month, t.day).difference(DateTime(now.year, now.month, now.day)).inDays;
    final h = t.hour % 12 == 0 ? 12 : t.hour % 12;
    final time = '$h:${t.minute.toString().padLeft(2, '0')} ${s.ar ? (t.hour < 12 ? 'ص' : 'م') : (t.hour < 12 ? 'AM' : 'PM')}';
    if (diff == 0) return '${s.ar ? 'النهارده' : 'Today'} · $time';
    if (diff == 1) return '${s.ar ? 'بكرة' : 'Tomorrow'} · $time';
    const arDays = ['الاتنين', 'التلات', 'الأربع', 'الخميس', 'الجمعة', 'السبت', 'الحد'];
    const enDays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    return '${(s.ar ? arDays : enDays)[t.weekday - 1]} ${t.day}/${t.month} · $time';
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: app.catalogTick,
      builder: (context, _, __) {
        _reload();
        final s = S.of(context);
        final now = DateTime.now();
        final sched = _schedule.where((m) => _team == null || m.team.id == _team).toList();
        final live = sched.where((m) => m.isLive(now)).toList();
        final upcoming = sched.where((m) => !m.isLive(now)).toList();
        final teams = kTeams.where((t) => _team == null || t.id == _team);
        final shown = _channels.take(_channelLimit).toList();
        final fixtures = _fixtures.where((f) => _forTeam(f, _team) && _forLeague(f)).toList();

        return CustomScrollView(
      controller: _sc,
          slivers: [
            SliverToBoxAdapter(child: SizedBox(height: TopInset.of(context))),

            // ---- header + team filter
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(32, 14, 24, 0),
              sliver: SliverToBoxAdapter(
                child: Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(s.matches, style: const TextStyle(fontSize: 30, fontWeight: FontWeight.w900)),
                    const SizedBox(width: 8),
                    for (final (id, label) in [
                      (null, s.all),
                      for (final t in kTeams) (t.id, s.ar ? t.nameAr : t.nameEn),
                    ])
                      ChoiceChip(
                        label: Text(label),
                        selected: _team == id,
                        showCheckmark: false,
                        selectedColor: id == null ? kAccent : teamColor(id),
                        labelStyle: TextStyle(
                          fontWeight: FontWeight.w800,
                          color: _team == id ? (id == 'madrid' || id == 'city' ? Colors.black : (id == null ? kOnAccent : Colors.white)) : Colors.white,
                        ),
                        onSelected: (_) => setState(() => _team = id),
                      ),
                    const SizedBox(width: 6),
                    if (_scanning)
                      SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: kAccent))
                    else
                      IconButton(
                        tooltip: _scannedAt == null
                            ? s.refreshLibrary
                            : '${s.lastSync}: ${_scannedAt!.hour.toString().padLeft(2, '0')}:${_scannedAt!.minute.toString().padLeft(2, '0')}',
                        onPressed: () { _scan(force: true); _loadFixtures(force: true); },
                        icon: const Icon(Icons.refresh_rounded),
                      ),
                  ],
                ),
              ),
            ),

            if (_scanFailed)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(32, 14, 32, 0),
                  child: Text(s.ar ? 'تعذّر تحديث دليل المباريات؛ المعروض من البيانات المحفوظة.' : 'Could not refresh the match guide; showing saved data.',
                      style: const TextStyle(color: Color(0xFFFFA4A4))),
                ),
              ),

            SliverPadding(
              padding: const EdgeInsets.fromLTRB(32, 22, 32, 0),
              sliver: SliverToBoxAdapter(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    Icon(Icons.event_rounded, color: kAccent),
                    const SizedBox(width: 8),
                    Expanded(child: Text(s.ar ? 'مواعيد المباريات' : 'Match fixtures',
                      style: const TextStyle(fontSize: 21, fontWeight: FontWeight.w800))),
                    if (_loadingFixtures) const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
                  ]),
                  const SizedBox(height: 10),
                  Wrap(spacing: 8, runSpacing: 8, children: [
                    for (final (id, label) in [
                      (null, s.ar ? 'كل البطولات' : 'All competitions'),
                      ('champions', s.ar ? 'دوري الأبطال' : 'Champions League'),
                      ('europa', s.ar ? 'الدوري الأوروبي' : 'Europa League'),
                      ('england', s.ar ? 'الإنجليزي' : 'Premier League'),
                      ('spain', s.ar ? 'الإسباني' : 'La Liga'),
                    ])
                      ChoiceChip(label: Text(label), selected: _league == id, showCheckmark: false,
                        selectedColor: kAccent,
                        labelStyle: TextStyle(color: _league == id ? kOnAccent : Colors.white),
                        onSelected: (_) => setState(() => _league = id)),
                  ]),
                  const SizedBox(height: 10),
                  if ((_fixtureKey ?? '').isEmpty)
                    Text(s.ar ? 'أضف مفتاح API-Football من الإعدادات ← الخدمات لعرض جدول خارجي.' : 'Add an API-Football key in Settings → Services for external fixtures.',
                      style: const TextStyle(color: kMuted))
                  else if (_fixtureError)
                    Text(s.ar ? 'تعذّر تحديث المواعيد الخارجية. راجع المفتاح وخطة المزود؛ إن توفرت بيانات محفوظة ستظهر هنا.' : 'Could not refresh external fixtures. Check the key and provider plan; cached data is shown if available.',
                      style: const TextStyle(color: Color(0xFFFFA4A4)))
                  else if (!_loadingFixtures && fixtures.isEmpty)
                    Text(s.ar ? 'لا توجد مواعيد متاحة لهذا الاختيار في الأيام القادمة.' : 'No fixtures available for this selection in the coming days.',
                      style: const TextStyle(color: kMuted)),
                  if ((_fixtureKey ?? '').isNotEmpty)
                    Text(s.ar ? 'المواعيد من API-Football؛ القنوات فقط عند تطابق دليل القنوات.' : 'Fixtures from API-Football; channels are shown only when the guide matches.',
                      style: const TextStyle(color: kMuted, fontSize: 12)),
                ]),
              ),
            ),
            if (fixtures.isNotEmpty)
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(32, 12, 32, 0),
                sliver: SliverList.builder(
                  itemCount: fixtures.length,
                  itemBuilder: (context, index) {
                    final fixture = fixtures[index];
                    final matches = matchingGuide(fixture, _schedule);
                    final channels = <int, MediaItem>{};
                    for (final match in matches) {
                      for (final channel in match.channels) { channels[channel.id] = channel; }
                    }
                    return _ExternalFixtureCard(fixture: fixture, channels: channels.values.toList());
                  },
                ),
              ),

            // ---- live now
            for (final m in live)
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(32, 18, 32, 0),
                sliver: SliverToBoxAdapter(child: _LiveMatchHero(slot: m)),
              ),

            // ---- upcoming
            SliverToBoxAdapter(
              child: upcoming.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.fromLTRB(32, 22, 32, 0),
                      child: Container(
                        padding: const EdgeInsets.all(18),
                        decoration: BoxDecoration(
                          color: kSurface,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: kStroke),
                        ),
                        child: Row(children: [
                          const Text('📅', style: TextStyle(fontSize: 22)),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Text(
                              _scanning
                                  ? (s.ar ? 'بدوّر في دليل برامج القنوات الرياضية في اشتراكك…' : 'Scanning your sports channels\' guide…')
                                  : (s.ar
                                      ? 'مفيش ماتشات جاية في بيانات دليل برامج قنواتك المتاحة.'
                                      : 'No upcoming matches in the available channel guide.'),
                              style: const TextStyle(color: kMuted),
                            ),
                          ),
                        ]),
                      ),
                    )
                  : _Schedule(slots: upcoming, when: (t) => _when(s, t)),
            ),

            // ---- team highlights / programmes
            for (final t in teams) ...[
              if ((_teamLive[t.id] ?? const []).isNotEmpty)
                SliverToBoxAdapter(
                  child: ShelfRow(
                    title: '${s.ar ? 'قنوات' : 'Channels'} · ${s.ar ? t.nameAr : t.nameEn}',
                    count: _teamLive[t.id]!.length,
                    height: 170,
                    itemWidth: 200,
                    builder: (c, i) {
                      final m = _teamLive[t.id]![i];
                      return ChannelCard(item: m, onTap: () => playLive(c, m, list: _teamLive[t.id]));
                    },
                  ),
                ),
              if ((_teamVod[t.id] ?? const []).isNotEmpty)
                SliverToBoxAdapter(
                  child: ShelfRow(
                    title: '${s.ar ? 'ملخصات وبرامج' : 'Highlights & shows'} · ${s.ar ? t.nameAr : t.nameEn}',
                    count: _teamVod[t.id]!.length,
                    builder: (c, i) {
                      final m = _teamVod[t.id]![i];
                      return PosterCard(item: m, onTap: () => openItem(c, m));
                    },
                  ),
                ),
            ],

            // ---- sports channels
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(32, 34, 32, 0),
              sliver: SliverToBoxAdapter(
                child: Text(s.sportsChannels, style: const TextStyle(fontSize: 21, fontWeight: FontWeight.w800)),
              ),
            ),
            if (_cats.isEmpty)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.all(32),
                  child: Text(s.noSports, style: const TextStyle(color: kMuted)),
                ),
              )
            else ...[
              SliverToBoxAdapter(
                child: SizedBox(
                  height: 58,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.fromLTRB(32, 12, 32, 6),
                    itemCount: _cats.length + 1,
                    separatorBuilder: (_, __) => const SizedBox(width: 8),
                    itemBuilder: (context, i) {
                      final id = i == 0 ? null : _cats[i - 1].id;
                      final active = id == _cat;
                      return ChoiceChip(
                        label: Text(i == 0 ? s.all : _cats[i - 1].title),
                        selected: active,
                        showCheckmark: false,
                        onSelected: (_) => setState(() {
                          _cat = id;
                          _loadChannels();
                        }),
                        labelStyle: TextStyle(
                          fontWeight: active ? FontWeight.w800 : FontWeight.w600,
                          color: active ? kOnAccent : Colors.white,
                        ),
                        selectedColor: kAccent,
                        backgroundColor: kSurface2,
                        side: BorderSide(color: active ? kAccent : kStroke),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
                      );
                    },
                  ),
                ),
              ),
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(32, 14, 32, 10),
                sliver: SliverGrid.builder(
                  gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                    maxCrossAxisExtent: 200,
                    mainAxisSpacing: 14,
                    crossAxisSpacing: 14,
                    childAspectRatio: 1.2,
                  ),
                  itemCount: shown.length,
                  itemBuilder: (c, i) => RepaintBoundary(
                    child: ChannelCard(item: shown[i], onTap: () => playLive(c, shown[i], list: _channels)),
                  ),
                ),
              ),
              if (_channels.length > shown.length)
                SliverToBoxAdapter(
                  child: Center(
                    child: TextButton(
                      onPressed: () => setState(() => _channelLimit += 120),
                      child: Text(s.ar ? 'اعرض قنوات أكتر (${_channels.length - shown.length})' : 'Show more (${_channels.length - shown.length})'),
                    ),
                  ),
                ),
            ],
            const SliverToBoxAdapter(child: SizedBox(height: 56)),
          ],
        );
      },
    );
  }
}

/// Big "live now" card with the team colour and one-tap channels.
class _ExternalFixtureCard extends StatelessWidget {
  final ExternalFixture fixture;
  final List<MediaItem> channels;
  const _ExternalFixtureCard({required this.fixture, required this.channels});

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final local = fixture.start;
    final time = '${local.day}/${local.month} · ${local.hour.toString().padLeft(2, '0')}:${local.minute.toString().padLeft(2, '0')}';
    Widget badge(String? url) => ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: SizedBox(width: 38, height: 38, child: url == null
        ? const Icon(Icons.sports_soccer_rounded, color: kMuted)
        : NetImage(url, fit: BoxFit.contain, decodeWidth: 76)),
    );
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(color: kSurface, borderRadius: BorderRadius.circular(16), border: Border.all(color: kStroke)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          badge(fixture.homeLogo), const SizedBox(width: 8),
          Expanded(child: Text('${fixture.home}  ×  ${fixture.away}', maxLines: 2, overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15))),
          const SizedBox(width: 8), badge(fixture.awayLogo),
        ]),
        const SizedBox(height: 7),
        Text('${fixture.league} · ${fixture.timeKnown ? time : (s.ar ? 'الوقت لم يُحدد' : 'Time TBD')}',
          style: const TextStyle(color: kMuted, fontSize: 12)),
        if (channels.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text(s.ar ? 'قنوات مطابقة في دليل اشتراكك' : 'Matching channels in your guide',
            style: const TextStyle(color: kMuted, fontSize: 12)),
          Wrap(spacing: 6, runSpacing: 4, children: [
            for (final channel in channels.take(4))
              ActionChip(avatar: const Icon(Icons.live_tv_rounded, size: 16),
                label: Text(channel.title), onPressed: () => playLive(context, channel, list: channels)),
          ]),
        ],
      ]),
    );
  }
}

class _LiveMatchHero extends StatelessWidget {
  final MatchSlot slot;
  const _LiveMatchHero({required this.slot});

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final c = teamColor(slot.team.id);
    final now = DateTime.now();
    final frac = (now.difference(slot.start).inSeconds / slot.end.difference(slot.start).inSeconds).clamp(0.0, 1.0);
    return Container(
      padding: const EdgeInsets.all(22),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(20),
        gradient: LinearGradient(colors: [c.withValues(alpha: 0.35), kSurface], begin: Alignment.topLeft, end: Alignment.bottomRight),
        border: Border.all(color: c.withValues(alpha: 0.7), width: 1.5),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          if (slot.team.id == 'ahly') ...[
            Image.asset('assets/al_ahly.png', width: 36, height: 40, fit: BoxFit.contain),
            const SizedBox(width: 10),
          ],
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(color: const Color(0xFFE5243B), borderRadius: BorderRadius.circular(6)),
            child: Text(s.ar ? '● مباشر الآن' : '● LIVE NOW',
                style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w900, fontSize: 12.5)),
          ),
          const SizedBox(width: 12),
          Text(s.ar ? slot.team.nameAr : slot.team.nameEn, style: TextStyle(color: c, fontWeight: FontWeight.w800)),
        ]),
        const SizedBox(height: 12),
        Text(slot.title, style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w900)),
        const SizedBox(height: 12),
        ClipRRect(
          borderRadius: BorderRadius.circular(3),
          child: LinearProgressIndicator(value: frac, minHeight: 5, color: c, backgroundColor: const Color(0x33FFFFFF)),
        ),
        const SizedBox(height: 16),
        Wrap(spacing: 10, runSpacing: 10, children: [
          for (final ch in slot.channels.take(5))
            FilledButton.icon(
              style: FilledButton.styleFrom(backgroundColor: Colors.white, foregroundColor: Colors.black),
              onPressed: () => playLive(context, ch, list: slot.channels),
              icon: const Icon(Icons.play_arrow_rounded),
              label: Text(ch.title, style: const TextStyle(fontWeight: FontWeight.w800)),
            ),
        ]),
      ]),
    );
  }
}

/// Fixture card in the "Upcoming matches" shelf.
class _MatchCard extends StatefulWidget {
  final MatchSlot slot;
  final String when;
  const _MatchCard({required this.slot, required this.when});

  @override
  State<_MatchCard> createState() => _MatchCardState();
}

class _MatchCardState extends State<_MatchCard> {
  final app = AppState.instance;

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final m = widget.slot;
    final c = teamColor(m.team.id);
    final reminded = app.prefs.hasReminder(m.key);
    final channels = m.channels.take(3).toList();

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: kSurface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: kStroke),
        gradient: LinearGradient(colors: [c.withValues(alpha: 0.16), kSurface], begin: Alignment.topLeft, end: Alignment.bottomRight),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Container(width: 10, height: 10, decoration: BoxDecoration(color: c, shape: BoxShape.circle)),
          const SizedBox(width: 8),
          Expanded(
            child: Text(widget.when,
                maxLines: 1, overflow: TextOverflow.ellipsis,
                style: TextStyle(color: c, fontWeight: FontWeight.w800)),
          ),
          IconButton(
            tooltip: s.ar ? 'ذكّرني قبلها بـ15 دقيقة' : 'Remind me 15 min before',
            onPressed: channels.isEmpty
                ? null
                : () => setState(() => app.prefs.toggleReminder(m.key, m.title, m.start, channels.first.id)),
            icon: Icon(reminded ? Icons.notifications_active_rounded : Icons.notifications_none_rounded,
                color: reminded ? kAccent : kMuted),
          ),
        ]),
        const SizedBox(height: 4),
        Text(m.title, maxLines: 2, overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w900, height: 1.3)),
        const Spacer(),
        Wrap(spacing: 6, runSpacing: 6, children: [
          for (final ch in channels)
            ActionChip(
              visualDensity: VisualDensity.compact,
              avatar: const Icon(Icons.live_tv_rounded, size: 16),
              label: Text(ch.title, overflow: TextOverflow.ellipsis),
              onPressed: () => playLive(context, ch, list: m.channels),
            ),
        ]),
      ]),
    );
  }
}


/// Upcoming fixtures grouped by day, each as a compact row.
class _Schedule extends StatelessWidget {
  final List<MatchSlot> slots;
  final String Function(DateTime) when;
  const _Schedule({required this.slots, required this.when});

  String _dayLabel(S s, DateTime t) {
    final now = DateTime.now();
    final d = DateTime(t.year, t.month, t.day).difference(DateTime(now.year, now.month, now.day)).inDays;
    const arDays = ['الاتنين', 'التلات', 'الأربع', 'الخميس', 'الجمعة', 'السبت', 'الحد'];
    const enDays = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
    final name = (s.ar ? arDays : enDays)[t.weekday - 1];
    if (d == 0) return '${s.ar ? 'النهارده' : 'Today'} · $name ${t.day}/${t.month}';
    if (d == 1) return '${s.ar ? 'بكرة' : 'Tomorrow'} · $name ${t.day}/${t.month}';
    return '$name ${t.day}/${t.month}';
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final groups = <String, List<MatchSlot>>{};
    for (final m in slots) {
      groups.putIfAbsent(_dayLabel(s, m.start), () => []).add(m);
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(32, 24, 32, 0),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(s.ar ? 'جدول الماتشات' : 'Fixtures', style: const TextStyle(fontSize: 21, fontWeight: FontWeight.w800)),
        const SizedBox(height: 8),
        for (final e in groups.entries) ...[
          Padding(
            padding: const EdgeInsets.only(top: 14, bottom: 8),
            child: Row(children: [
              Icon(Icons.calendar_today_rounded, size: 15, color: kAccent),
              const SizedBox(width: 8),
              Text(e.key, style: TextStyle(color: kAccent, fontWeight: FontWeight.w800, fontSize: 14)),
              const SizedBox(width: 12),
              Expanded(child: Divider(color: kStroke, height: 1)),
            ]),
          ),
          for (final m in e.value) _MatchRow(slot: m),
        ],
      ]),
    );
  }
}

class _MatchRow extends StatefulWidget {
  final MatchSlot slot;
  const _MatchRow({required this.slot});

  @override
  State<_MatchRow> createState() => _MatchRowState();
}

class _MatchRowState extends State<_MatchRow> {
  final app = AppState.instance;

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final m = widget.slot;
    final c = teamColor(m.team.id);
    final reminded = app.prefs.hasReminder(m.key);
    final t = m.start;
    final h = t.hour % 12 == 0 ? 12 : t.hour % 12;
    final time = '$h:${t.minute.toString().padLeft(2, '0')}';
    final ampm = s.ar ? (t.hour < 12 ? 'ص' : 'م') : (t.hour < 12 ? 'AM' : 'PM');

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: kSurface.withValues(alpha: 0.85),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: kStroke),
      ),
      child: IntrinsicHeight(
        child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          // time block
          Container(
            width: 92,
            decoration: BoxDecoration(
              gradient: LinearGradient(colors: [c.withValues(alpha: 0.35), c.withValues(alpha: 0.08)],
                  begin: Alignment.topCenter, end: Alignment.bottomCenter),
              borderRadius: const BorderRadiusDirectional.horizontal(start: Radius.circular(16)).resolve(Directionality.of(context)),
            ),
            alignment: Alignment.center,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Text(time, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w900, height: 1.1)),
              Text(ampm, style: const TextStyle(color: kMuted, fontSize: 12)),
            ]),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.center, children: [
                Row(children: [
                  Container(width: 8, height: 8, decoration: BoxDecoration(color: c, shape: BoxShape.circle)),
                  const SizedBox(width: 6),
                  Text(s.ar ? m.team.nameAr : m.team.nameEn, style: TextStyle(color: c, fontSize: 12.5, fontWeight: FontWeight.w800)),
                ]),
                const SizedBox(height: 4),
                Text(m.title, maxLines: 2, overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
                const SizedBox(height: 8),
                Wrap(spacing: 6, runSpacing: 6, children: [
                  for (final ch in m.channels.take(4))
                    ActionChip(
                      visualDensity: VisualDensity.compact,
                      avatar: const Icon(Icons.live_tv_rounded, size: 15),
                      label: Text(ch.title, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12.5)),
                      onPressed: () => playLive(context, ch, list: m.channels),
                    ),
                ]),
              ]),
            ),
          ),
          Center(
            child: IconButton(
              tooltip: s.ar ? 'ذكّرني قبلها بـ15 دقيقة' : 'Remind me 15 min before',
              onPressed: m.channels.isEmpty
                  ? null
                  : () => setState(() => app.prefs.toggleReminder(m.key, m.title, m.start, m.channels.first.id)),
              icon: Icon(reminded ? Icons.notifications_active_rounded : Icons.notifications_none_rounded,
                  color: reminded ? kAccent : kMuted, size: 26),
            ),
          ),
          const SizedBox(width: 8),
        ]),
      ),
    );
  }
}
