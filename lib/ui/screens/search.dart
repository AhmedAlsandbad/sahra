import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/layout.dart';
import '../../core/strings.dart';
import '../../core/theme.dart';
import '../../data/models.dart';
import '../../state/app_state.dart';
import '../launcher.dart';
import '../widgets/cards.dart';
import '../widgets/smooth_scroll.dart';

/// Global instant search across movies, series and live channels.
class SearchScreen extends StatefulWidget {
  const SearchScreen({super.key});

  @override
  State<SearchScreen> createState() => SearchScreenState();
}

class SearchScreenState extends State<SearchScreen> {
  final _sc = SmoothScrollController();
  final _ctrl = TextEditingController();
  final _focus = FocusNode();
  Timer? _debounce;
  List<MediaItem> _results = const [];
  MediaKind? _type; // null = all
  bool _searching = false;

  void focus() {
    _focus.requestFocus();
    _ctrl.selection = TextSelection(baseOffset: 0, extentOffset: _ctrl.text.length);
  }

  void _onChanged(String q) {
    _debounce?.cancel();
    if (q.trim().isEmpty) {
      setState(() {
        _searching = false;
        _results = const [];
      });
      return;
    }
    // Keep showing the previous results while typing; spinner only on first query.
    if (_results.isEmpty && !_searching) setState(() => _searching = true);
    _debounce = Timer(const Duration(milliseconds: 180), () {
      if (!mounted) return;
      final results = AppState.instance.catalog.search(q);
      setState(() {
        _results = results;
        _searching = false;
      });
    });
  }

  @override
  void dispose() {
    _sc.dispose();
    _debounce?.cancel();
    _ctrl.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final compact = MediaQuery.sizeOf(context).width < 600;
    final side = compact ? 18.0 : 32.0;
    final movies = dedupeItems(_results.where((r) => r.kind == MediaKind.movie));
    final series = dedupeItems(_results.where((r) => r.kind == MediaKind.series));
    final live = _results.where((r) => r.kind == MediaKind.live).toList();
    final visibleCount = switch (_type) {
      MediaKind.series => series.length,
      MediaKind.movie => movies.length,
      MediaKind.live => live.length,
      null => series.length + movies.length + live.length,
    };

    List<Widget> section(String title, List<MediaItem> items, {bool channel = false}) {
      if (items.isEmpty) return const [];
      return [
        SliverPadding(
          padding: EdgeInsets.fromLTRB(side, 24, side, 12),
          sliver: SliverToBoxAdapter(
            child: Text('$title  (${items.length})',
                style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w800)),
          ),
        ),
        SliverPadding(
          padding: EdgeInsets.symmetric(horizontal: side),
          sliver: SliverGrid.builder(
            gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: compact ? (channel ? 165 : 150) : (channel ? 210 : 165),
              mainAxisSpacing: channel ? 16 : 20,
              crossAxisSpacing: compact ? 10 : 16,
              childAspectRatio: channel ? 1.25 : 0.56,
            ),
            itemCount: items.length,
            itemBuilder: (c, i) => channel
                ? ChannelCard(item: items[i], onTap: () => openItem(c, items[i]))
                : PosterCard(item: items[i], onTap: () => openItem(c, items[i])),
          ),
        ),
      ];
    }

    return CustomScrollView(
      controller: _sc,
      slivers: [
        SliverPadding(
          padding: EdgeInsets.fromLTRB(side, TopInset.of(context) + 16, side, 0),
          sliver: SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(s.ar ? 'ابحث في سهرة' : 'Search Sahra',
                    style: TextStyle(fontSize: compact ? 24 : 28, fontWeight: FontWeight.w900)),
                const SizedBox(height: 12),
                TextField(
                  controller: _ctrl,
                  focusNode: _focus,
                  autofocus: false,
                  onChanged: _onChanged,
                  style: TextStyle(fontSize: compact ? 16 : 20, fontWeight: FontWeight.w600),
                  decoration: InputDecoration(
                    hintText: s.searchHint,
                    prefixIcon: const Icon(Icons.search_rounded, size: 26),
                    suffixIcon: _ctrl.text.isEmpty
                        ? null
                        : IconButton(
                            icon: const Icon(Icons.close_rounded),
                            onPressed: () {
                              _ctrl.clear();
                              _onChanged('');
                            },
                          ),
                    contentPadding: EdgeInsets.symmetric(vertical: compact ? 14 : 20, horizontal: 16),
                  ),
                ),
                const SizedBox(height: 8),
                if (!compact) Text(s.searchShortcut, style: const TextStyle(color: kMuted, fontSize: 12.5)),
                const SizedBox(height: 14),
                Wrap(spacing: 8, children: [
                  for (final (k, label, n) in [
                    (null, s.all, series.length + movies.length + live.length),
                    (MediaKind.series, s.series, series.length),
                    (MediaKind.movie, s.movies, movies.length),
                    (MediaKind.live, s.live, live.length),
                  ])
                    ChoiceChip(
                      label: Text(_ctrl.text.trim().isEmpty ? label : '$label  $n'),
                      selected: _type == k,
                      showCheckmark: false,
                      selectedColor: kAccent,
                      labelStyle: TextStyle(
                        color: _type == k ? kOnAccent : Colors.white,
                        fontWeight: _type == k ? FontWeight.w800 : FontWeight.w600,
                      ),
                      onSelected: (_) => setState(() => _type = k),
                    ),
                ]),
              ],
            ),
          ),
        ),
        if (_ctrl.text.trim().isEmpty)
          SliverFillRemaining(
            hasScrollBody: false,
            child: Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.search_rounded, size: 52, color: kAccent.withValues(alpha: 0.6)),
              const SizedBox(height: 12),
              Text(s.ar ? 'ابحث عن فيلم أو مسلسل أو قناة' : 'Find a movie, series or channel',
                  style: const TextStyle(color: kMuted, fontSize: 16)),
            ])),
          )
        else if (_searching)
          SliverFillRemaining(hasScrollBody: false, child: Center(child: CircularProgressIndicator(color: kAccent)))
        else if (visibleCount == 0)
          SliverFillRemaining(
            hasScrollBody: false,
            child: Center(child: Text(s.noResults, style: const TextStyle(color: kMuted))),
          ),
        if (_type == null || _type == MediaKind.series) ...section(s.series, series),
        if (_type == null || _type == MediaKind.movie) ...section(s.movies, movies),
        if (_type == null || _type == MediaKind.live) ...section(s.live, live, channel: true),
        const SliverToBoxAdapter(child: SizedBox(height: 48)),
      ],
    );
  }
}
