import 'package:flutter/material.dart';

import '../../core/layout.dart';
import '../../core/normalize.dart';
import '../../core/strings.dart';
import '../../core/theme.dart';
import '../../data/models.dart';
import '../../state/app_state.dart';
import '../../data/epg_repo.dart';
import '../../data/matches.dart';
import '../launcher.dart';
import '../widgets/cards.dart';

/// Sports hub: your teams first, then every sports channel in the package.
class MatchesScreen extends StatefulWidget {
  const MatchesScreen({super.key});

  @override
  State<MatchesScreen> createState() => _MatchesScreenState();
}

class _Team {
  final String nameAr;
  final String nameEn;
  final List<String> aliases;
  const _Team(this.nameAr, this.nameEn, this.aliases);
}

const _teams = [
  _Team('الأهلي', 'Al Ahly', ['الأهلي', 'Al Ahly', 'Ahly']),
  _Team('ريال مدريد', 'Real Madrid', ['ريال مدريد', 'Real Madrid']),
];

final _sportsPattern = sportsCategoryPattern;

class _MatchesScreenState extends State<MatchesScreen> {
  final app = AppState.instance;
  int _version = -1;
  List<Category> _cats = const [];
  String? _cat;
  List<MediaItem> _channels = const [];
  final Map<String, List<MediaItem>> _teamVod = {};
  final Map<String, List<MediaItem>> _teamLive = {};

  // ---- schedule from the subscription's EPG
  List<MatchSlot> _schedule = const [];
  bool _scanning = false;
  SportsChannels? _sports;
  DateTime? _scannedAt;

  Future<void> _scan({bool force = false}) async {
    if (_scanning) return;
    final acc = app.account;
    if (acc == null) return;
    _sports = SportsChannels.load(app.catalog, app.prefs.hiddenSections);
    // Show whatever is cached immediately.
    setState(() => _schedule = MatchFinder.find(app.epg, _sports!));
    final last = int.tryParse(app.db.getKv('matches_scan_at') ?? '') ?? 0;
    final stale = DateTime.now().millisecondsSinceEpoch - last > EpgRepo.maxAge.inMilliseconds;
    if (!force && !stale) {
      _scannedAt = DateTime.fromMillisecondsSinceEpoch(last);
      return;
    }
    setState(() => _scanning = true);
    try {
      if (force) app.db.raw.execute('DELETE FROM epg_fetch');
      await refreshEpgInBackground(app.db.path, acc, _sports!.representatives.map((m) => m.id).toList());
      app.db.setKv('matches_scan_at', '${DateTime.now().millisecondsSinceEpoch}');
      _scannedAt = DateTime.now();
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _scanning = false;
      _schedule = MatchFinder.find(app.epg, _sports!);
    });
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _scan());
  }

  void _reload() {
    if (_version == app.catalogTick.value) return;
    _version = app.catalogTick.value;
    _cats = app.catalog
        .categories(MediaKind.live)
        .where((c) => _sportsPattern.hasMatch(normalizeForSearch(c.name)) || _sportsPattern.hasMatch(c.name))
        .toList();
    if (_cat != null && !_cats.any((c) => c.id == _cat)) _cat = null;
    _loadChannels();

    for (final t in _teams) {
      final found = <MediaItem>[];
      for (final a in t.aliases) {
        found.addAll(app.catalog.search(a, limit: 80));
      }
      final uniq = <String, MediaItem>{};
      for (final m in found) {
        uniq['${m.kind.key}:${m.id}'] = m;
      }
      final all = uniq.values.toList()..sort((a, b) => b.added.compareTo(a.added));
      _teamVod[t.nameEn] = dedupeItems(all.where((m) => m.kind != MediaKind.live), limit: 30);
      _teamLive[t.nameEn] = all.where((m) => m.kind == MediaKind.live).take(20).toList();
    }
  }

  void _loadChannels() {
    if (_cat != null) {
      _channels = app.catalog.items(MediaKind.live, categoryId: _cat);
    } else {
      final out = <MediaItem>[];
      for (final c in _cats) {
        out.addAll(app.catalog.items(MediaKind.live, categoryId: c.id));
        if (out.length > 600) break;
      }
      _channels = out;
    }
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: app.catalogTick,
      builder: (context, _, __) {
        _reload();
        final s = S.of(context);
        return CustomScrollView(
          slivers: [
            SliverToBoxAdapter(child: SizedBox(height: TopInset.of(context))),
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(32, 12, 32, 0),
              sliver: SliverToBoxAdapter(
                child: Row(children: [
                  Text(s.matches, style: const TextStyle(fontSize: 30, fontWeight: FontWeight.w900)),
                  const SizedBox(width: 10),
                  const Text('⚽', style: TextStyle(fontSize: 26)),
                ]),
              ),
            ),

            // ---- upcoming matches (from your channels' EPG)
            SliverToBoxAdapter(child: _scheduleSection(context)),

            // ---- my teams
            for (final t in _teams) ...[
              if ((_teamLive[t.nameEn] ?? const []).isNotEmpty)
                SliverToBoxAdapter(
                  child: ShelfRow(
                    title: '${s.ar ? t.nameAr : t.nameEn} · ${s.live}',
                    count: _teamLive[t.nameEn]!.length,
                    height: 170,
                    itemWidth: 200,
                    builder: (c, i) {
                      final m = _teamLive[t.nameEn]![i];
                      return ChannelCard(item: m, onTap: () => openItem(c, m));
                    },
                  ),
                ),
              if ((_teamVod[t.nameEn] ?? const []).isNotEmpty)
                SliverToBoxAdapter(
                  child: ShelfRow(
                    title: s.ar ? t.nameAr : t.nameEn,
                    count: _teamVod[t.nameEn]!.length,
                    builder: (c, i) {
                      final m = _teamVod[t.nameEn]![i];
                      return PosterCard(item: m, onTap: () => openItem(c, m));
                    },
                  ),
                ),
            ],

            // ---- sports channels
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(32, 34, 32, 0),
              sliver: SliverToBoxAdapter(
                child: Text(s.sportsChannels,
                    style: const TextStyle(fontSize: 21, fontWeight: FontWeight.w800)),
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
                padding: const EdgeInsets.fromLTRB(32, 14, 32, 56),
                sliver: SliverGrid.builder(
                  gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                    maxCrossAxisExtent: 210,
                    mainAxisSpacing: 16,
                    crossAxisSpacing: 16,
                    childAspectRatio: 1.25,
                  ),
                  itemCount: _channels.length,
                  itemBuilder: (c, i) => ChannelCard(item: _channels[i], onTap: () => openItem(c, _channels[i])),
                ),
              ),
            ],
          ],
        );
      },
    );
  }

  String _when(S s, DateTime t) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final day = DateTime(t.year, t.month, t.day);
    final diff = day.difference(today).inDays;
    final h = t.hour % 12 == 0 ? 12 : t.hour % 12;
    final m = t.minute.toString().padLeft(2, '0');
    final ampm = s.ar ? (t.hour < 12 ? 'ص' : 'م') : (t.hour < 12 ? 'AM' : 'PM');
    final time = '$h:$m $ampm';
    if (diff == 0) return '${s.ar ? 'النهارده' : 'Today'} · $time';
    if (diff == 1) return '${s.ar ? 'بكرة' : 'Tomorrow'} · $time';
    const arDays = ['الاتنين', 'التلات', 'الأربع', 'الخميس', 'الجمعة', 'السبت', 'الحد'];
    const enDays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    final d = (s.ar ? arDays : enDays)[t.weekday - 1];
    return '$d ${t.day}/${t.month} · $time';
  }

  Widget _scheduleSection(BuildContext context) {
    final s = S.of(context);
    final now = DateTime.now();
    return Padding(
      padding: const EdgeInsets.fromLTRB(32, 22, 32, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Text(s.ar ? 'ماتشات فرقي الجاية' : 'My teams — upcoming',
                style: const TextStyle(fontSize: 21, fontWeight: FontWeight.w800)),
            const SizedBox(width: 12),
            if (_scanning)
              SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: kAccent)),
            const Spacer(),
            if (_scannedAt != null && !_scanning)
              Text(
                '${s.lastSync}: ${_scannedAt!.hour.toString().padLeft(2, '0')}:${_scannedAt!.minute.toString().padLeft(2, '0')}',
                style: const TextStyle(color: kMuted, fontSize: 12),
              ),
            IconButton(
              tooltip: s.refreshLibrary,
              onPressed: _scanning ? null : () => _scan(force: true),
              icon: const Icon(Icons.refresh_rounded),
            ),
          ]),
          const SizedBox(height: 6),
          if (_schedule.isEmpty)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(18),
              decoration: BoxDecoration(
                color: kSurface,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: kStroke),
              ),
              child: Text(
                _scanning
                    ? (s.ar ? 'بدوّر في دليل برامج القنوات الرياضية في اشتراكك…' : 'Scanning your sports channels\' TV guide…')
                    : (s.ar
                        ? 'مفيش ماتشات للأهلي أو ريال مدريد في دليل برامج قنواتك خلال الأسبوع الجاي.'
                        : 'No Al Ahly or Real Madrid matches in your channels\' guide for the next 7 days.'),
                style: const TextStyle(color: kMuted),
              ),
            )
          else
            for (final m in _schedule.take(12)) _MatchCard(slot: m, when: _when(s, m.start), live: m.isLive(now)),
        ],
      ),
    );
  }
}

class _MatchCard extends StatefulWidget {
  final MatchSlot slot;
  final String when;
  final bool live;
  const _MatchCard({required this.slot, required this.when, required this.live});

  @override
  State<_MatchCard> createState() => _MatchCardState();
}

class _MatchCardState extends State<_MatchCard> {
  final app = AppState.instance;

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final m = widget.slot;
    final team = m.team;
    final teamColor = team.id == 'ahly' ? const Color(0xFFE5243B) : const Color(0xFFFEBE10);
    final reminded = app.prefs.hasReminder(m.key);
    final channels = m.channels.take(4).toList();

    return Container(
      margin: const EdgeInsets.only(top: 10),
      decoration: BoxDecoration(
        color: kSurface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: widget.live ? teamColor : kStroke, width: widget.live ? 1.6 : 1),
      ),
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              width: 6,
              decoration: BoxDecoration(
                color: teamColor,
                borderRadius: const BorderRadiusDirectional.horizontal(start: Radius.circular(16)).resolve(Directionality.of(context)),
              ),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 12, 14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(children: [
                      if (widget.live)
                        Container(
                          margin: const EdgeInsetsDirectional.only(end: 10),
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(color: const Color(0xFFE5243B), borderRadius: BorderRadius.circular(6)),
                          child: Text(s.ar ? 'مباشر' : 'LIVE',
                              style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w900, color: Colors.white)),
                        ),
                      Text(widget.when, style: TextStyle(color: teamColor, fontWeight: FontWeight.w800)),
                      const SizedBox(width: 10),
                      Text(s.ar ? team.nameAr : team.nameEn, style: const TextStyle(color: kMuted, fontSize: 12.5)),
                    ]),
                    const SizedBox(height: 6),
                    Text(m.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 16.5, fontWeight: FontWeight.w800)),
                    const SizedBox(height: 10),
                    Wrap(spacing: 8, runSpacing: 8, children: [
                      for (final c in channels)
                        ActionChip(
                          avatar: const Icon(Icons.play_arrow_rounded, size: 18),
                          label: Text(c.title, overflow: TextOverflow.ellipsis),
                          onPressed: () => playLive(context, c, list: m.channels),
                        ),
                    ]),
                  ],
                ),
              ),
            ),
            if (!widget.live)
              IconButton(
                tooltip: s.ar ? 'ذكّرني قبلها بـ15 دقيقة' : 'Remind me 15 min before',
                onPressed: channels.isEmpty
                    ? null
                    : () => setState(() => app.prefs.toggleReminder(m.key, m.title, m.start, channels.first.id)),
                icon: Icon(reminded ? Icons.notifications_active_rounded : Icons.notifications_none_rounded,
                    color: reminded ? kAccent : kMuted),
              ),
            const SizedBox(width: 6),
          ],
        ),
      ),
    );
  }
}
