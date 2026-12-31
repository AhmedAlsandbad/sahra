import 'watch_history.dart';
import 'dart:async';

import 'dart:convert';
import 'dart:io' show File, Platform;

import 'package:flutter/material.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/buffer_profile.dart';
import '../../core/layout.dart';
import '../../core/strings.dart';
import '../../core/app_version.dart';
import '../../core/theme.dart';
import '../../data/tmdb.dart';
import '../../data/trakt.dart';
import '../../data/epg_repo.dart';
import '../../data/xmltv.dart';
import '../../data/models.dart';
import 'customize_home.dart';
import 'manage_content.dart';
import '../../core/smart_names.dart';
import '../widgets/account_switcher.dart';
import '../widgets/cached_image.dart';
import '../../state/app_state.dart';
import '../widgets/smooth_scroll.dart';
import '../widgets/shortcuts_sheet.dart';
import '../widgets/mac_icons.dart';
import '../widgets/update_dialog.dart';
import '../../core/update_check.dart';
import '../../state/updates.dart';

class SettingsScreen extends StatefulWidget {
  SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final _sc = SmoothScrollController();
  final app = AppState.instance;

  void _toast(String msg) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));

  Future<void> _saveBackup() async {
    final ar = S.of(context).ar;
    final day = DateTime.now().toIso8601String().substring(0, 10);
    try {
      final loc = await FileSelectorPlatform.instance.getSaveLocation(
        options: SaveDialogOptions(suggestedName: 'Sahra-backup-$day.json'),
        acceptedTypeGroups: const [XTypeGroup(label: 'JSON', extensions: ['json'])],
      );
      if (loc == null) return;
      final json = const JsonEncoder.withIndent(' ').convert(app.makeBackup());
      await File(loc.path).writeAsString(json, flush: true);
      if (mounted) _toast(ar ? 'اتحفظت النسخة الاحتياطية.' : 'Backup saved.');
    } catch (_) {
      if (mounted) _toast(ar ? 'مقدرتش أحفظ الملف.' : "Couldn't save the file.");
    }
  }

  Future<void> _restoreBackup() async {
    final ar = S.of(context).ar;
    try {
      final f = await FileSelectorPlatform.instance.openFile(acceptedTypeGroups: const [XTypeGroup(label: 'JSON', extensions: ['json'])]);
      if (f == null) return;
      final data = jsonDecode(await f.readAsString());
      if (data is! Map<String, dynamic>) throw const FormatException();
      final r = app.restoreBackupFile(data);
      if (!mounted) return;
      setState(() {});
      final missing = r.missing.where((n) => n.isNotEmpty).toList();
      final done = ar ? 'اترجّعت ${r.restored.length} بلايليست.' : 'Restored ${r.restored.length} playlist(s).';
      _toast(missing.isEmpty
          ? done
          : ar
              ? '$done ضيف دول الأول وارجع استرجع تاني: ${missing.join('، ')}'
              : '$done Add these first, then restore again: ${missing.join(', ')}');
    } on FormatException {
      if (mounted) _toast(ar ? 'الملف ده مش نسخة احتياطية من سهرة.' : "This file isn't a Sahra backup.");
    } catch (_) {
      if (mounted) _toast(ar ? 'مقدرتش أقرا الملف.' : "Couldn't read the file.");
    }
}

  bool _checkingUpdate = false;

  Future<void> _checkForUpdate() async {
    final ar = S.of(context).ar;
    setState(() => _checkingUpdate = true);
    final r = await Updates.instance.check();
    if (!mounted) return;
    setState(() => _checkingUpdate = false);
    final newer = r.newer;
    if (newer != null) {
      await showUpdateDialog(context, newer);
      return;
    }
    if (!r.reached) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(describeUpdateError(r.error, ar: ar, status: r.status)),
        duration: const Duration(seconds: 8),
        action: SnackBarAction(
          label: ar ? 'افتح الإصدارات' : 'Open releases',
          onPressed: () => Updates.instance.openReleasesPage(),
        ),
      ));
      return;
    }
    final msg = Updates.instance.isLocalBuild
        ? (ar ? 'دي نسخة محلية، فمش هقدر أقارنها بالإصدارات.' : 'This is a local build, so it cannot be compared with releases.')
        : (ar ? 'انت على أحدث نسخة.' : "You're on the latest version.");
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }
  // Only the user's own keys go in the fields, never the built-in ones.
  Future<void> _connectTrakt(String? ownId) async {
    final s = S.of(context);
    if (ownId != null) {
      app.trakt.setClientId(ownId);
    } else {
      app.trakt.forgetCredentials(); // falls back to the built-in app
    }
    final ok = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const _TraktDialog(),
    );
    if (!mounted) return;
    setState(() {});
    if (ok == true) {
      unawaited(app.syncTraktWatched(force: true));
      unawaited(app.syncTraktWatchlist(force: true));
    } else {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(s.traktFailed)));
    }
  }

  /// "Remove playlist" deletes the active playlist from this device
  /// (it is not a sign-out that keeps the library), so it asks first,
  /// with the same wording as removing one from the playlist list.
  Future<void> _confirmRemoveActivePlaylist() async {
    final s = S.of(context);
    final active = app.activeAccount;
    if (active == null) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text(s.ar ? 'حذف "${active.name}"؟' : 'Remove "${active.name}"?'),
        content: Text(s.ar
            ? 'هيتمسح من الجهاز كل حاجة خاصة بالقائمة دي: المكتبة والمفضلة وسجل المشاهدة.'
            : "This deletes this playlist's library, favourites and watch history from this device."),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: Text(s.ar ? 'إلغاء' : 'Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: kLive, foregroundColor: kOnLive),
            onPressed: () => Navigator.pop(d, true),
            child: Text(s.ar ? 'حذف' : 'Remove'),
          ),
        ],
      ),
    );
    if (ok == true) await app.logout();
  }

  late final _traktId = TextEditingController(text: app.db.getKv('trakt_client_id') ?? '');
  late final _tmdbKey = TextEditingController(text: app.db.getKv('tmdb_key') ?? '');
  late final _osKey = TextEditingController(text: app.openSubtitlesKey ?? '');
  late final _xmltvUrl = TextEditingController(text: app.db.getKv(xmltvUrlKey) ?? '');
  String _section = 'account';
  final _search = TextEditingController();
  String _query = '';
  String? _highlightTitle;
  bool _advancedServices = false;
  bool _showTraktId = false;
  bool _showTmdbKey = false;
  bool _showOsKey = false;
  bool _epgRefreshing = false;
  bool _tmdbTesting = false;
  bool _traktSyncing = false;
  bool? _tmdbOk;
  String? _tmdbStatus;

  @override
  void dispose() {
    _sc.dispose();
    _traktId.dispose();
    _tmdbKey.dispose();
    _osKey.dispose();
    _xmltvUrl.dispose();
    _search.dispose();
    super.dispose();
  }

  // A Material (not a decorated Container) so switch rows show their
  // hover and press feedback.
  Widget _card(String title, List<Widget> children) => Padding(
        padding: EdgeInsets.only(bottom: 18),
        child: Material(
          color: kSurface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: BorderSide(
              color: _highlightTitle == title ? kAccent : kStroke,
              width: _highlightTitle == title ? 2 : 1,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: Padding(
            padding: EdgeInsets.all(MediaQuery.sizeOf(context).width < 600 ? 16 : 22),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                SizedBox(height: 14),
                ...children,
              ],
            ),
          ),
        ),
      );

  String _fmtDate(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')} '
      '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final acc = app.account;
    final expTs = int.tryParse(app.db.getKv('exp_date') ?? '');
    final exp = expTs == null ? null : DateTime.fromMillisecondsSinceEpoch(expTs * 1000);

    final wide = MediaQuery.sizeOf(context).width >= 900;
    final page = ListView(
      controller: _sc,
      padding: EdgeInsets.fromLTRB(
          MediaQuery.sizeOf(context).width < 600 ? 18 : 32,
          TopInset.of(context) + 16,
          MediaQuery.sizeOf(context).width < 600 ? 18 : 32, 48),
      children: [
        if (!wide) ...[
          Text(s.settings, style: TextStyle(fontSize: 28, fontWeight: FontWeight.w700)),
          SizedBox(height: 14),
          _searchField(s),
          SizedBox(height: 14),
          Wrap(spacing: 8, runSpacing: 8, children: [
            for (final (id, icon, label) in _sections(s))
              ChoiceChip(
                key: ValueKey('settings-section-$id'),
                avatar: Icon(icon, size: 18, color: _section == id ? kOnAccent : kMuted),
                label: Text(label), selected: _section == id,
                onSelected: (_) => setState(() {
                  _section = id;
                  _highlightTitle = null;
                }),
                selectedColor: kAccent, showCheckmark: false,
                labelStyle: TextStyle(color: _section == id ? kOnAccent : kText),
              ),
          ]),
          SizedBox(height: 22),
        ],
        if (_query.trim().isNotEmpty)
          _searchResults(s)
        else
        ConstrainedBox(
          constraints: BoxConstraints(maxWidth: 720),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // ---------------- playlists
              if (_section == 'account') _card(s.ar ? 'قوائم التشغيل' : 'Playlists', [
                Text(
                    s.ar
                        ? 'كل قائمة ليها مكتبتها ومفضلتها وسجل مشاهدتها لوحدها. كلمات السر محفوظة في خزنة الجهاز الآمنة.'
                        : "Each playlist keeps its own library, favourites and watch history. Passwords are kept in the device's secure storage.",
                    style: TextStyle(color: kMuted, fontSize: 13)),
                const SizedBox(height: 8),
                const AccountList(manage: true),
              ]),

              // ---------------- account
              if (_section == 'account') _card(s.account, [
                if (acc != null) ...[
                  _kv(s.server, acc.base),
                  _kv(s.username, acc.username),
                  if (exp != null) _kv(s.expires, _fmtDate(exp).split(' ').first),
                ],
                ValueListenableBuilder(
                  valueListenable: app.sync,
                  builder: (context, st, _) {
                    final at = app.catalog.syncedAt;
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (at != null) _kv(s.lastSync, _fmtDate(at)),
                        Text(s.ar ? 'تُراجع المكتبة كل ساعة أثناء فتح التطبيق وتُحدّث بعد 6 ساعات، ويُؤجَّل التحديث أثناء المشاهدة.' : 'The library is checked hourly and refreshed after 6 hours, deferred during playback.',
                          style: TextStyle(color: kMuted, fontSize: 12)),
                        if (st.error != null)
                          Padding(
                            padding: EdgeInsets.only(bottom: 8),
                            child: Text(st.error!,
                                style: TextStyle(color: kError, fontSize: 13)),
                          ),
                        SizedBox(height: 8),
                        Wrap(spacing: 12, runSpacing: 10, children: [
                          FilledButton.icon(
                            onPressed: st.running ? null : () async {
                              await app.refreshCatalog();
                              if (!context.mounted) return;
                              final failed = app.sync.value.error != null;
                              ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                                content: Text(failed
                                    ? (s.ar ? 'تعذّر تحديث المكتبة. راجع تفاصيل الخطأ.' : 'Library update failed. See the error details.')
                                    : (s.ar ? 'تم تحديث المكتبة والقنوات' : 'Library and channels updated')),
                              ));
                            },
                            icon: st.running
                                ? SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(strokeWidth: 2))
                                : Icon(Icons.refresh_rounded),
                            label: Text(s.refreshLibrary),
                          ),
                          OutlinedButton.icon(
                            onPressed: _confirmRemoveActivePlaylist,
                            icon: Icon(Icons.delete_outline_rounded),
                            label: Text(s.logout),
                          ),
                        ]),
                      ],
                    );
                  },
                ),
              ]),

              // ---------------- backup
              if (_section == 'account' && (Platform.isMacOS || Platform.isWindows)) _card(s.ar ? 'نسخة احتياطية' : 'Backup', [
                _desc(s.ar
                    ? 'المفضلة، "كمّل المشاهدة" وإعداداتك لكل البلايليستات في ملف واحد. الباسوردات ومفاتيح الخدمات مش بتتحفظ فيه.'
                    : 'Favourites, Continue Watching and your settings for every playlist in one file. Passwords and service keys are never saved in it.'),
                Wrap(spacing: 8, runSpacing: 8, children: [
                  FilledButton.icon(
                    onPressed: _saveBackup,
                    icon: const Icon(Icons.save_alt_rounded),
                    label: Text(s.ar ? 'احفظ نسخة' : 'Save a backup'),
                  ),
                  OutlinedButton.icon(
                    onPressed: _restoreBackup,
                    icon: const Icon(Icons.restore_rounded),
                    label: Text(s.ar ? 'استرجع من ملف' : 'Restore from file'),
                  ),
                ]),
              ]),

              // ---------------- app updates
              if (_section == 'account') _card(s.ar ? 'تحديث التطبيق' : 'App updates', [
                Text(appVersionLabel(ar: s.ar),
                    style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                const SizedBox(height: 6),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  value: Updates.instance.autoCheck,
                  onChanged: (v) => setState(() => Updates.instance.autoCheck = v),
                  title: Text(s.ar ? 'دوّر على تحديثات لما سهرة تفتح' : 'Check for updates when Sahra opens'),
                  subtitle: Text(s.ar ? 'مرة في الشهر على الأكثر، ومش وانت بتتفرج. وتقدر تدوّر يدويًا بالزرار اللي تحت أي وقت.' : 'At most once a month, never while you are watching. You can also check manually below anytime.',
                      style: TextStyle(color: kMuted, fontSize: 12.5)),
                ),
                const SizedBox(height: 8),
                Wrap(spacing: 8, runSpacing: 8, children: [
                  FilledButton.icon(
                    onPressed: _checkingUpdate ? null : _checkForUpdate,
                    icon: _checkingUpdate
                        ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.system_update_alt_rounded),
                    label: Text(s.ar ? 'دوّر على تحديث' : 'Check for updates'),
                  ),
                  OutlinedButton.icon(
                    onPressed: () async {
                      final ok = await launchUrl(Uri.parse(kReleasesPage), mode: LaunchMode.externalApplication);
                      if (!ok && context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(s.ar ? 'تعذّر فتح صفحة الإصدارات' : 'Could not open the releases page')));
                      }
                    },
                    icon: const Icon(Icons.open_in_new_rounded),
                    label: Text(s.ar ? 'صفحة الإصدارات' : 'Releases page'),
                  ),
                ]),
              ]),

              // ---------------- language
              if (_section == 'appearance') _card(s.language, [
                _desc(s.ar ? 'لغة واجهة التطبيق واتجاهها.' : 'The app interface language and direction.'),
                SegmentedButton<String>(
                  showSelectedIcon: false,
                  segments: [
                    ButtonSegment(value: 'ar', label: Text('العربية')),
                    ButtonSegment(value: 'en', label: Text('English')),
                  ],
                  selected: {app.locale.languageCode},
                  onSelectionChanged: (v) => app.setLocale(v.first),
                ),
              ]),

              // ---------------- playback
              if (_section == 'playback') _card(s.ar ? 'التشغيل' : 'Playback', [
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  value: app.db.getKv('auto_skip_intro') == '1',
                  activeColor: kAccent,
                  title: Text(s.ar ? 'تخطي المقدمة تلقائياً' : 'Skip intros automatically'),
                  subtitle: Text(
                      s.ar
                          ? 'بعد ما تدوس "تخطي المقدمة" مرة في أي مسلسل، الحلقات الجاية هتتخطاها لوحدها.'
                          : 'Once you skip an intro in a show, later episodes skip it for you.',
                      style: TextStyle(color: kMuted, fontSize: 12.5)),
                  onChanged: (v) => setState(() => app.db.setKv('auto_skip_intro', v ? '1' : null)),
                ),
                SizedBox(height: 8),
                Row(children: [
                  Expanded(child: _labelDesc(s.ar ? 'سلاسة التشغيل' : 'Smooth playback',
                      s.ar ? 'التقطيع غالبًا بيحصل لما السيرفر يبطّأ لحظة. "سلس جدًا" بيحمّل أكتر قبل ما يبدأ ويستحمل البطء ده، والبداية بتاخد ثواني زيادة.'
                           : 'Stutter usually means the server slowed for a moment. "Smoothest" buffers more first and rides it out, at the cost of a slower start.')),
                  DropdownButton<String>(
                    key: const ValueKey('buffer-mode'),
                    value: BufferMode.parse(app.db.getKv(BufferMode.kvKey)).key,
                    underline: SizedBox.shrink(),
                    items: [
                      DropdownMenuItem(value: 'fast', child: Text(s.ar ? 'بداية أسرع' : 'Fastest start')),
                      DropdownMenuItem(value: 'balanced', child: Text(s.ar ? 'متوازن' : 'Balanced')),
                      DropdownMenuItem(value: 'smooth', child: Text(s.ar ? 'سلس جدًا' : 'Smoothest')),
                    ],
                    onChanged: (v) => setState(() => app.db.setKv(BufferMode.kvKey, v == 'balanced' ? null : v)),
                  ),
                ]),
                Row(children: [
                  Expanded(child: _labelDesc(s.ar ? 'لغة الصوت المفضلة' : 'Preferred audio', s.ar ? 'بيتختار تلقائياً لو الفيلم فيه أكتر من لغة صوت.' : 'Picked automatically when a title has several audio languages.')),
                  DropdownButton<String>(
                    value: app.db.getKv('audio_lang') ?? 'ara,ar,arabic,egy',
                    underline: SizedBox.shrink(),
                    items: [
                      DropdownMenuItem(value: 'ara,ar,arabic,egy', child: Text('العربية')),
                      DropdownMenuItem(value: 'eng,en,english', child: Text('English')),
                      DropdownMenuItem(value: 'auto', child: Text(s.ar ? 'الأصلية' : 'Original')),
                    ],
                    onChanged: (v) => setState(() => app.db.setKv('audio_lang', v)),
                  ),
                ]),
                Row(children: [
                  Expanded(child: _labelDesc(s.ar ? 'الترجمة المفضلة' : 'Preferred subtitles', s.ar ? 'بيتختار تلقائياً لو فيه ترجمات مدمجة.' : 'Picked automatically when embedded subtitles exist.')),
                  DropdownButton<String>(
                    value: app.db.getKv('sub_lang') ?? 'ara,ar,arabic',
                    underline: SizedBox.shrink(),
                    items: [
                      DropdownMenuItem(value: 'ara,ar,arabic', child: Text('العربية')),
                      DropdownMenuItem(value: 'eng,en,english', child: Text('English')),
                      DropdownMenuItem(value: 'no', child: Text(s.ar ? 'بدون ترجمة' : 'Off')),
                    ],
                    onChanged: (v) => setState(() => app.db.setKv('sub_lang', v)),
                  ),
                ]),
                const SizedBox(height: 8),
                _labelDesc(s.ar ? 'حجم الترجمة' : 'Subtitle size', s.ar ? 'بيتطبق على الترجمة المدمجة والمحمّلة.' : 'Applies to embedded and downloaded subtitles.'),
                Slider(
                  value: (double.tryParse(app.db.getKv('sub_scale') ?? '') ?? 1.0).clamp(0.6, 2.0),
                  min: 0.6,
                  max: 2.0,
                  divisions: 14,
                  label: '${((double.tryParse(app.db.getKv('sub_scale') ?? '') ?? 1.0) * 100).round()}%',
                  onChanged: (v) => setState(() => app.db.setKv('sub_scale', v.toStringAsFixed(2))),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  value: app.db.getKv('sub_back') == '1',
                  title: Text(s.ar ? 'خلفية ورا الترجمة' : 'Subtitle background box'),
                  subtitle: Text(s.ar ? 'أسهل في القراءة فوق المشاهد الفاتحة.' : 'Easier to read over bright scenes.',
                      style: TextStyle(color: kMuted, fontSize: 12.5)),
                  onChanged: (v) => setState(() => app.db.setKv('sub_back', v ? '1' : null)),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  value: app.db.getKv('seek_preview') != '0',
                  title: Text(s.ar ? 'معاينة وانت بتقدّم' : 'Previews while seeking'),
                  subtitle: Text(
                      s.ar
                          ? 'صورة من الفيلم فوق شريط التقديم، ومعاينة للقناة في دليل البرامج. بتشتغل بس لو اشتراكك بيسمح بأكتر من اتصال.'
                          : 'A frame above the seek bar, and a channel preview in the TV guide. Only on accounts that allow more than one connection.',
                      style: TextStyle(color: kMuted, fontSize: 12.5)),
                  onChanged: (v) => setState(() => app.db.setKv('seek_preview', v ? null : '0')),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  value: app.db.getKv('detail_preview') != '0',
                  title: Text(s.ar ? 'معاينة صامتة في صفحة الفيلم أو المسلسل' : 'Silent previews on title pages'),
                  subtitle: Text(
                      s.ar
                          ? 'بعد ثانيتين يشتغل مقطع قصير صامت من العمل نفسه ورا العنوان، زي نتفلكس. بيقف أول ما تدوس تشغيل.'
                          : 'After a moment a short silent clip of the title plays behind the header, like Netflix. It stops as soon as you press Play.',
                      style: TextStyle(color: kMuted, fontSize: 12.5)),
                  onChanged: (v) => setState(() => app.db.setKv('detail_preview', v ? null : '0')),
                ),
              ]),

              // ---------------- smart names + manage content
              if (_section == 'appearance') _card(s.ar ? 'المحتوى' : 'Content', [
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  value: SmartNames.enabled,
                  title: Text(s.ar ? 'أسماء ذكية' : 'Smart names'),
                  subtitle: Text(
                      s.ar
                          ? 'ينضّف أسماء القنوات والأقسام (AR | ، [4K] ، FHD ، ◉) ويجمع نسخ الجودة المختلفة لنفس القناة في كارت واحد.'
                          : 'Cleans channel and category names (AR |, [4K], FHD, ◉) and groups the SD/HD/FHD/4K copies of a channel into one.',
                      style: TextStyle(color: kMuted, fontSize: 12.5)),
                  onChanged: (v) => setState(() => app.setSmartNames(v)),
                ),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute(builder: (_) => const ManageContentScreen()),
                  ),
                  icon: const Icon(Icons.reorder_rounded),
                  label: Text(s.ar ? 'ترتيب وإخفاء وتسمية الأقسام' : 'Manage content (order, hide, rename)'),
                ),
              ]),

              // ---------------- home layout
              if (_section == 'appearance') _card(s.customizeHome, [
                Text(s.ar ? 'اختار الصفوف اللي تظهر في الرئيسية ورتّبها، وخبّي الأقسام اللي مش بتستخدمها.'
                        : 'Pick and order Home rows, and hide sections you never use.',
                    style: TextStyle(color: kMuted, fontSize: 13)),
                SizedBox(height: 12),
                FilledButton.icon(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute(builder: (_) => const CustomizeHomeScreen()),
                  ),
                  icon: Icon(Icons.tune_rounded),
                  label: Text(s.customizeHome),
                ),
              ]),

              // ---------------- keyboard + tips
              if (_section == 'about' && !Platform.isAndroid && !Platform.isIOS)
                _card(s.ar ? 'الكيبورد والنصايح' : 'Keyboard and tips', [
                  Text(s.ar ? 'كل اختصارات الكيبورد في مكان واحد، ونصايح البداية لو حابب تشوفها تاني.'
                          : 'Every keyboard shortcut in one place, and the welcome tips if you want them again.',
                      style: TextStyle(color: kMuted, fontSize: 13)),
                  SizedBox(height: 12),
                  Wrap(spacing: 10, runSpacing: 10, children: [
                    FilledButton.icon(
                      onPressed: () => showShortcutsSheet(context),
                      icon: Icon(macIcon(Icons.keyboard_rounded)),
                      label: Text(s.ar ? 'اختصارات الكيبورد' : 'Keyboard shortcuts'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => showFirstRunTips(context),
                      icon: Icon(macIcon(Icons.lightbulb_outline_rounded)),
                      label: Text(s.ar ? 'نصايح البداية' : 'Welcome tips'),
                    ),
                  ]),
                ]),

              // ---------------- watch history
              if (_section == 'about')
                _card(s.ar ? 'سجل المشاهدة' : 'Watch history', [
                  FilledButton.tonalIcon(
                    onPressed: () => Navigator.of(context)
                        .push(MaterialPageRoute<void>(builder: (_) => const WatchHistoryScreen())),
                    icon: const Icon(Icons.history_rounded),
                    label: Text(s.ar ? 'اعرض سجل المشاهدة' : 'Show watch history'),
                  ),
                  SizedBox(height: 16),
                  Text(
                      s.ar
                          ? 'امسح صف متابعة المشاهدة من الرئيسية. السجل ومكان الوقوف بيفضلوا محفوظين.'
                          : 'Clear the Continue Watching row from Home. Your history and stopping points are kept.',
                      style: TextStyle(color: kMuted, fontSize: 13)),
                  SizedBox(height: 12),
                  OutlinedButton.icon(
                    onPressed: () async {
                      final ok = await showDialog<bool>(
                        context: context,
                        builder: (ctx) => AlertDialog(
                          title: Text(s.ar ? 'مسح متابعة المشاهدة؟' : 'Clear Continue Watching?'),
                          content: Text(s.ar
                              ? 'هيتشال كل اللي بدأته ولسه مخلصش من صف المتابعة.'
                              : 'Everything started but not finished leaves the Continue row.'),
                          actions: [
                            TextButton(
                                onPressed: () => Navigator.pop(ctx, false),
                                child: Text(s.ar ? 'إلغاء' : 'Cancel')),
                            FilledButton(
                                onPressed: () => Navigator.pop(ctx, true),
                                child: Text(s.ar ? 'امسح' : 'Clear')),
                          ],
                        ),
                      );
                      if (ok != true || !context.mounted) return;
                      final n = app.progress.clearContinueWatching();
                      app.bumpProgress();
                      ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
                          content: Text(s.ar
                              ? 'اتمسح $n عنوان من المتابعة'
                              : 'Cleared $n titles from Continue Watching')));
                    },
                    icon: const Icon(Icons.history_rounded),
                    label: Text(s.ar ? 'مسح متابعة المشاهدة' : 'Clear Continue Watching'),
                  ),
                ]),

              // ---------------- theme
              if (_section == 'appearance') _card(s.ar ? 'الثيم' : 'Theme', [
                _desc(s.ar ? 'ألوان التطبيق. "تلقائي" بيتبع شكل جهازك فاتح وغامق.' : 'App colours. "Match system" follows your device light/dark setting.'),
                Wrap(spacing: 14, runSpacing: 14, children: [
                  _ThemeSwatch(
                    palette: Palette.resolve(Palette.autoId, MediaQuery.platformBrightnessOf(context)),
                    label: Platform.isMacOS
                        ? (s.ar ? 'تلقائي زي الماك' : 'Match Mac')
                        : (s.ar ? 'تلقائي زي الجهاز' : 'Match system'),
                    selected: app.themeId == Palette.autoId,
                    onTap: () => app.setTheme(Palette.autoId),
                  ),
                  for (final pal in Palette.all)
                    _ThemeSwatch(
                      palette: pal,
                      label: switch (pal.id) {
                        'graphite' => s.ar ? 'جرافيت ماك' : 'Mac Graphite',
                        'light' => s.ar ? 'فاتح' : 'Light',
                        'red' => s.ar ? 'الأهلي' : 'Al Ahly',
                        'royal' => s.ar ? 'الملكي' : 'Royal',
                        'oled' => s.ar ? 'أسود OLED' : 'OLED black',
                        'midnight' => s.ar ? 'ليل سينمائي' : 'Midnight',
                        'streaming' => s.ar ? 'سينما حمراء' : 'Red Cinema',
                        'studio' => s.ar ? 'استوديو' : 'Studio',
                        _ => s.ar ? 'سهرة' : 'Sahra',
                      },
                      selected: app.themeId == pal.id,
                      onTap: () => app.setTheme(pal.id),
                    ),
                ]),
              ]),

              // ---------------- services intro + advanced disclosure
              if (_section == 'services') _card(s.ar ? 'خدمات اختيارية' : 'Optional services', [
                _desc(s.ar
                    ? 'سهرة شغالة كاملة من غير أي خدمة خارجية. الخدمات دي اختيارية وبتضيف مزامنة وصور وترجمات، ومفاتيحها بتاعتك انت وبتتحفظ على جهازك.'
                    : 'Sahra works fully without any external service. These optional services add sync, artwork and subtitles; the keys are yours and stay on this device.'),
                _serviceState(s, 'Trakt', app.trakt.connected,
                    s.ar ? 'مزامنة المشاهدة وقائمتك بين أجهزتك' : 'Syncs watched history and your list across devices'),
                _serviceState(s, 'TMDB', (app.tmdb.apiKey ?? '').isNotEmpty,
                    s.ar ? 'صور عالية الجودة ولوجو العنوان وصور الممثلين' : 'HD art, title logos and cast photos'),
                _serviceState(s, 'OpenSubtitles', (app.openSubtitlesKey ?? '').isNotEmpty,
                    s.ar ? 'بحث عن ترجمات عربي وإنجليزي من المشغّل' : 'Arabic and English subtitle search in the player'),
                if (TraktService.hasBuiltIn && !app.trakt.connected) ...[
                  const SizedBox(height: 6),
                  FilledButton.icon(
                    key: const Key('trakt-connect-builtin'),
                    icon: const Icon(Icons.link_rounded),
                    label: Text(s.traktConnect),
                    onPressed: () => _connectTrakt(null),
                  ),
                ],
                const SizedBox(height: 6),
                OutlinedButton.icon(
                  onPressed: () => setState(() => _advancedServices = !_advancedServices),
                  icon: Icon(_advancedServices ? Icons.expand_less_rounded : Icons.expand_more_rounded),
                  label: Text(s.ar ? 'الإعدادات المتقدمة (المفاتيح والربط)' : 'Advanced setup (keys and linking)'),
                ),
              ]),

              // ---------------- trakt
              if (_section == 'services' && _advancedServices) _card('Trakt', [
                if (app.trakt.connected) ...[
                  Row(children: [
                    Icon(Icons.check_circle_rounded, color: kAccent),
                    SizedBox(width: 10),
                    Expanded(
                      child: Text(
                          '${s.traktConnected}${app.trakt.username != null ? ' — ${app.trakt.username}' : ''}',
                          style: TextStyle(fontWeight: FontWeight.w700)),
                    ),
                    OutlinedButton(
                      onPressed: () => setState(app.trakt.disconnect),
                      child: Text(s.traktDisconnect),
                    ),
                  ]),
                  SizedBox(height: 10),
                  Text(s.traktScrobbleNote, style: TextStyle(color: kMuted, fontSize: 13)),
                  const SizedBox(height: 6),
                  Text(s.ar ? 'تظهر علامات المشاهدة عند فتح العمل المطابق بمعرّف TMDB، أو اسم المسلسل وسنته عند تطابقهما بوضوح، مع الاحتفاظ بالتقدم المحلي الأحدث.' : 'Watched marks are imported on opening a title with a matching TMDB ID, or a unique show title and year; newer local progress is preserved.',
                      style: TextStyle(color: kMuted, fontSize: 12)),
                  const SizedBox(height: 10),
                  OutlinedButton.icon(
                    onPressed: _traktSyncing ? null : () async {
                      setState(() => _traktSyncing = true);
                      final results = await Future.wait([
                        app.syncTraktWatched(force: true),
                        app.syncTraktWatchlist(force: true),
                      ]);
                      final ok = results[0];
                      if (!mounted) return;
                      setState(() => _traktSyncing = false);
                      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(ok
                          ? (s.ar ? 'تم تحديث سجل Trakt.' : 'Trakt watch history updated.')
                          : (s.ar ? 'تعذر تحديث سجل Trakt، حاول مرة أخرى.' : 'Could not refresh Trakt history. Try again.'))));
                    },
                    icon: const Icon(Icons.sync_rounded),
                    label: Text(s.ar ? 'مزامنة المشاهدة' : 'Sync watched history'),
                  ),
                ] else ...[
                  if (TraktService.hasBuiltIn) ...[
                    FilledButton.icon(
                      icon: const Icon(Icons.link_rounded),
                      label: Text(s.traktConnect),
                      onPressed: () => _connectTrakt(null),
                    ),
                    const SizedBox(height: 14),
                    Text(s.ar ? 'أو استخدم تطبيق Trakt بتاعك:' : 'Or use your own Trakt app:',
                        style: const TextStyle(fontWeight: FontWeight.w600)),
                    const SizedBox(height: 6),
                  ],
                  Text(
                    s.ar ? 'في إعدادات تطبيق Trakt للتطوير، أضف Redirect URI التالي، ثم أدخل Client ID. لا تحتاج Client Secret.'
                         : 'Add this Redirect URI to your Trakt development app, then enter its Client ID. No Client Secret is needed.',
                    style: TextStyle(color: kMuted, fontSize: 13, height: 1.6),
                  ),
                  SelectableText(TraktService.pkceRedirect, textDirection: TextDirection.ltr),
                  SizedBox(height: 14),
                  TextField(
                    controller: _traktId,
                    obscureText: !_showTraktId,
                    textDirection: TextDirection.ltr,
                    decoration: InputDecoration(
                      labelText: 'Client ID',
                      suffixIcon: _eyeToggle(_showTraktId, () => setState(() => _showTraktId = !_showTraktId)),
                    ),
                  ),

                  SizedBox(height: 14),
                  FilledButton.icon(
                    icon: Icon(Icons.link_rounded),
                    label: Text(s.traktConnect),
                    onPressed: () {
                      if (_traktId.text.trim().isEmpty) return;
                      _connectTrakt(_traktId.text);
                    },
                  ),
                ],
              ]),

              // ---------------- tmdb
              if (_section == 'services' && _advancedServices) _card(s.ar ? 'ترجمات أونلاين (OpenSubtitles)' : 'Online subtitles (OpenSubtitles)', [
                Text(
                    s.ar
                        ? 'حط مفتاح API مجاني من opensubtitles.com عشان تدوّر على ترجمات عربي وإنجليزي من جوه المشغّل.'
                        : 'Add a free API key from opensubtitles.com to search Arabic and English subtitles from the player.',
                    style: TextStyle(color: kMuted, fontSize: 13)),
                const SizedBox(height: 10),
                TextField(
                  controller: _osKey,
                  obscureText: !_showOsKey,
                  textDirection: TextDirection.ltr,
                  decoration: InputDecoration(
                    labelText: 'API key',
                    prefixIcon: const Icon(Icons.key_rounded),
                    suffixIcon: _eyeToggle(_showOsKey, () => setState(() => _showOsKey = !_showOsKey)),
                  ),
                  onChanged: (v) => app.openSubtitlesKey = v,
                ),
              ]),

              if (_section == 'services' && _advancedServices) _card('TMDB', [
                Text(
                  s.ar
                      ? 'مفتاح مجاني من themoviedb.org/settings/api — بيضيف صور بجودة عالية، لوجو العنوان، صور الممثلين، و"ممكن يعجبك كمان".'
                      : 'Free key from themoviedb.org/settings/api — adds HD art, title logos, cast photos and "More like this".',
                  style: TextStyle(color: kMuted, fontSize: 13, height: 1.6),
                ),
                if (TmdbService.builtInKey.isNotEmpty && !app.tmdb.usingOwnKey) ...[
                  const SizedBox(height: 8),
                  Text(s.ar ? 'شغال دلوقتي بالمفتاح المدمج في سهرة. حط مفتاحك لو عايز تستخدمه بداله.'
                          : 'Working now with the key built into Sahra. Add your own to use it instead.',
                      style: TextStyle(color: kSuccess, fontSize: 13)),
                ],
                const SizedBox(height: 6),
                Text(s.ar ? 'سهرة بتستخدم TMDB API لكن TMDB مش بيعتمدها أو يضمنها.'
                        : 'This product uses the TMDB API but is not endorsed or certified by TMDB.',
                    style: TextStyle(color: kMuted, fontSize: 12)),
                SizedBox(height: 14),
                TextField(
                  controller: _tmdbKey,
                  obscureText: !_showTmdbKey,
                  textDirection: TextDirection.ltr,
                  decoration: InputDecoration(
                    labelText: 'API Key / Read Access Token',
                    suffixIcon: _eyeToggle(_showTmdbKey, () => setState(() => _showTmdbKey = !_showTmdbKey)),
                  ),
                ),
                SizedBox(height: 14),
                Wrap(spacing: 12, runSpacing: 10, crossAxisAlignment: WrapCrossAlignment.center, children: [
                  FilledButton(
                    onPressed: () {
                      app.tmdb.setKey(_tmdbKey.text);
                      ScaffoldMessenger.of(context)
                          .showSnackBar(SnackBar(content: Text(s.save)));
                      setState(() => _tmdbStatus = null);
                    },
                    child: Text(s.save),
                  ),
                  OutlinedButton.icon(
                    onPressed: _tmdbTesting
                        ? null
                        : () async {
                            app.tmdb.setKey(_tmdbKey.text);
                            setState(() => _tmdbTesting = true);
                            final err = await app.tmdb.testConnection();
                            if (!mounted) return;
                            setState(() {
                              _tmdbTesting = false;
                              _tmdbStatus = err;
                              _tmdbOk = err == null;
                            });
                          },
                    icon: _tmdbTesting
                        ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.wifi_tethering_rounded, size: 18),
                    label: Text(s.ar ? 'اختبار الاتصال' : 'Test connection'),
                  ),
                  if (_tmdbOk != null)
                    Row(mainAxisSize: MainAxisSize.min, children: [
                      Icon(_tmdbOk! ? Icons.check_circle_rounded : Icons.error_rounded,
                          size: 20, color: _tmdbOk! ? kSuccess : kError),
                      const SizedBox(width: 6),
                      Text(
                        _tmdbOk!
                            ? (s.ar ? 'متصل ✓ — المفتاح شغال' : 'Connected ✓ — key works')
                            : (_tmdbStatus ?? ''),
                        style: TextStyle(color: _tmdbOk! ? kSuccess : kError),
                      ),
                    ]),
                ]),
              ]),


              // ---------------- guide & epg
              if (_section == 'guide') _card(s.ar ? 'دليل البرامج (EPG)' : 'TV guide (EPG)', [
                _desc(s.ar
                    ? 'مواعيد البرامج اللي بتظهر في الدليل وجنب القنوات. بتتحدّث لوحدها كل 4 ساعات للقنوات اللي بتفتحها.'
                    : 'Programme times shown in the guide and beside channels. They refresh automatically every 4 hours for channels you open.'),
                if (_epgLastFetched() case final at?) _kv(s.ar ? 'آخر تحديث للدليل' : 'Guide last updated', _fmtDate(at)),
                OutlinedButton.icon(
                  onPressed: _epgRefreshing ? null : _refreshEpg,
                  icon: _epgRefreshing
                      ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.refresh_rounded),
                  label: Text(s.ar ? 'تحديث الدليل دلوقتي' : 'Refresh guide now'),
                ),
                const SizedBox(height: 16),
                _desc(s.ar
                    ? 'لو مزوّدك مش بيبعت مواعيد لقنوات معيّنة، حط رابط دليل XMLTV تاني (ينفع ‎.xml أو ‎.xml.gz). سهرة بتطابق القنوات بالاسم وبتملّي الناقص بس.'
                    : 'If your provider sends no times for some channels, add another XMLTV guide address (.xml or .xml.gz). Sahra matches channels by name and only fills the ones that are missing.'),
                const SizedBox(height: 8),
                TextField(
                  key: const ValueKey('xmltv-url'),
                  controller: _xmltvUrl,
                  textDirection: TextDirection.ltr,
                  keyboardType: TextInputType.url,
                  decoration: InputDecoration(
                    labelText: s.ar ? 'رابط دليل XMLTV إضافي' : 'Extra XMLTV guide address',
                    hintText: 'https://…/guide.xml.gz',
                    prefixIcon: const Icon(Icons.link_rounded),
                  ),
                  onChanged: (v) => app.db.setKv(xmltvUrlKey, v.trim().isEmpty ? null : v.trim()),
                ),
              ]),
              if (_section == 'guide') _card(s.ar ? 'التنبيهات والتذكيرات' : 'Alerts and reminders', [
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  value: app.db.getKv('new_episode_alerts') != '0',
                  title: Text(s.ar ? 'تنبيه بالحلقات الجديدة' : 'New episode alerts'),
                  subtitle: Text(
                      s.ar
                          ? 'إشعار لما تنزل حلقة جديدة لمسلسل في قائمتك أو بتتابعه. المكتبة بتتحدّث كل 6 ساعات.'
                          : 'A notification when a series in My List or one you watch gets new episodes. The library refreshes every 6 hours.',
                      style: TextStyle(color: kMuted, fontSize: 12.5)),
                  onChanged: (v) => setState(() => app.db.setKv('new_episode_alerts', v ? null : '0')),
                ),
                _desc(s.ar
                    ? 'تذكيرات البرامج بتتعمل من دليل البرامج بالضغط على أي برنامج جاي، والإشعار بيوصلك قبل ما يبدأ طول ما سهرة شغالة.'
                    : 'Programme reminders are set from the TV guide by tapping an upcoming programme; you are notified before it starts while Sahra is running.'),
                if (app.prefs.reminders.isEmpty)
                  Text(s.ar ? 'مفيش تذكيرات دلوقتي.' : 'No reminders right now.',
                      style: TextStyle(color: kMuted, fontSize: 13))
                else
                  for (final r in app.prefs.reminders)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(macIcon(Icons.notifications_active_rounded), color: kAccent),
                      title: Text('${r['title'] ?? ''}'),
                      subtitle: Text(_fmtDate(DateTime.fromMillisecondsSinceEpoch((r['start'] as num?)?.toInt() ?? 0))),
                      trailing: IconButton(
                        icon: const Icon(Icons.close_rounded),
                        tooltip: s.ar ? 'إلغاء التذكير' : 'Remove reminder',
                        onPressed: () => setState(() => app.prefs.toggleReminder(
                            '${r['key']}', '${r['title'] ?? ''}',
                            DateTime.fromMillisecondsSinceEpoch((r['start'] as num?)?.toInt() ?? 0),
                            (r['channel'] as num?)?.toInt() ?? 0)),
                      ),
                    ),
              ]),

              // ---------------- about
              if (_section == 'about') _card(s.ar ? 'عن سهرة' : 'About Sahra', [
                Text(appVersionLabel(ar: s.ar),
                    style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                const SizedBox(height: 8),
                _desc(s.ar
                    ? 'مشغّل IPTV شخصي للقنوات والأفلام والمسلسلات من اشتراكك. سهرة ما فيهاش قنوات ولا اشتراكات جاهزة.'
                    : 'A personal IPTV player for the channels, movies and series in your own subscription. Sahra includes no channels or subscriptions.'),
                _desc(s.ar
                    ? 'الخصوصية: مكتبتك وسجل مشاهدتك ومفضلتك على جهازك، وكلمات سر القوائم في خزنة الجهاز الآمنة. الخدمات الاختيارية (Trakt وTMDB والترجمات) ما بتشتغلش غير لو فعّلتها بنفسك.'
                    : 'Privacy: your library, watch history and favourites stay on this device, and playlist passwords live in the secure storage. Optional services (Trakt, TMDB, subtitles) only run if you enable them.'),
              ]),

              SizedBox(height: 8),
              Center(
                child: Text(s.appName, style: TextStyle(color: kMuted, fontSize: 12)),
              ),
            ],
          ),
        ),
      ],
    );
    if (!wide) return page;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(width: 248, child: _sidebar(s)),
        VerticalDivider(width: 1, color: kStroke),
        Expanded(child: page),
      ],
    );
  }

  // ------------------------------------------------------------ sections

  List<(String, IconData, String)> _sections(S s) => [
        ('account', Icons.person_rounded, s.ar ? 'الحساب' : 'Account'),
        ('playback', Icons.play_circle_rounded, s.ar ? 'التشغيل' : 'Playback'),
        ('guide', Icons.live_tv_rounded, s.ar ? 'الدليل والتنبيهات' : 'Guide & EPG'),
        ('appearance', Icons.palette_rounded, s.ar ? 'الشكل' : 'Appearance'),
        ('services', Icons.extension_rounded, s.ar ? 'الخدمات' : 'Services'),
        ('about', Icons.info_rounded, s.ar ? 'عن سهرة' : 'About'),
      ];

  Widget _sidebar(S s) => ListView(
        padding: EdgeInsets.fromLTRB(20, TopInset.of(context) + 16, 12, 24),
        children: [
          Text(s.settings, style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w700)),
          const SizedBox(height: 14),
          _searchField(s),
          const SizedBox(height: 18),
          for (final (id, icon, label) in _sections(s))
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Material(
                color: _section == id && _query.trim().isEmpty
                    ? kAccent.withValues(alpha: 0.16)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(12),
                child: InkWell(
                  key: ValueKey('settings-section-$id'),
                  borderRadius: BorderRadius.circular(12),
                  onTap: () => setState(() {
                    _section = id;
                    _highlightTitle = null;
                    _query = '';
                    _search.clear();
                  }),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
                    child: Row(children: [
                      Icon(macIcon(icon), size: 20,
                          color: _section == id ? kAccent : kMuted),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(label,
                            style: TextStyle(
                              fontWeight: _section == id ? FontWeight.w700 : FontWeight.w500,
                              color: _section == id ? kText : kMuted,
                            )),
                      ),
                    ]),
                  ),
                ),
              ),
            ),
        ],
      );

  Widget _searchField(S s) => TextField(
        controller: _search,
        onChanged: (v) => setState(() => _query = v),
        decoration: InputDecoration(
          hintText: s.ar ? 'دوّر في الإعدادات…' : 'Search settings…',
          prefixIcon: Icon(macIcon(Icons.search_rounded), size: 20),
          suffixIcon: _query.isEmpty
              ? null
              : IconButton(
                  icon: const Icon(Icons.close_rounded, size: 18),
                  tooltip: s.ar ? 'مسح البحث' : 'Clear search',
                  onPressed: () => setState(() {
                    _query = '';
                    _search.clear();
                  }),
                ),
          filled: true,
          fillColor: kSurface,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: BorderSide(color: kStroke),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: BorderSide(color: kStroke),
          ),
          contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        ),
      );

  /// (section, card title ar, card title en, keywords ar+en, description ar, en)
  List<(String, String, String, String, String, String)> get _searchIndex => [
        ('account', 'قوائم التشغيل', 'Playlists', 'playlist account server xtream قائمة حساب سيرفر اشتراك',
            'إضافة وتبديل قوائم التشغيل', 'Add and switch playlists'),
        ('account', 'الحساب', 'Account', 'account expiry sync refresh logout remove delete حساب انتهاء تحديث خروج حذف مكتبة',
            'بيانات الاشتراك وتحديث المكتبة', 'Subscription details and library refresh'),
        ('account', 'تحديث التطبيق', 'App updates', 'update version download تحديث إصدار تنزيل',
            'تنزيل أحدث نسخة من سهرة', 'Download the latest Sahra build'),
        ('playback', 'التشغيل', 'Playback',
            'intro skip audio subtitles size preview buffer stutter smooth مقدمة صوت ترجمة حجم معاينة تخطي تقطيع سلاسة بفر',
            'تخطي المقدمة والصوت والترجمة والمعاينات', 'Intro skip, audio, subtitles and previews'),
        ('guide', 'دليل البرامج (EPG)', 'TV guide (EPG)', 'epg guide programme times xmltv دليل برامج مواعيد',
            'مواعيد البرامج وتحديث الدليل', 'Programme times and guide refresh'),
        ('guide', 'التنبيهات والتذكيرات', 'Alerts and reminders',
            'alerts reminders notifications episodes تنبيه تذكير إشعار حلقات',
            'تنبيه الحلقات الجديدة وتذكيرات البرامج', 'New-episode alerts and programme reminders'),
        ('appearance', 'اللغة', 'Language', 'language arabic english لغة عربي إنجليزي',
            'لغة الواجهة', 'Interface language'),
        ('appearance', 'المحتوى', 'Content', 'smart names categories hide rename أسماء ذكية أقسام إخفاء',
            'أسماء ذكية وترتيب الأقسام', 'Smart names and category management'),
        ('appearance', 'تخصيص الرئيسية', 'Customize home', 'home rows customize رئيسية صفوف تخصيص',
            'صفوف الشاشة الرئيسية وترتيبها', 'Home rows and their order'),
        ('appearance', 'الثيم', 'Theme', 'theme colours dark light oled ثيم ألوان غامق فاتح',
            'ألوان التطبيق', 'App colours'),
        ('services', 'خدمات اختيارية', 'Optional services',
            'trakt tmdb opensubtitles api key sync خدمات مفاتيح مزامنة ترجمات صور',
            'Trakt وTMDB وOpenSubtitles', 'Trakt, TMDB and OpenSubtitles'),
        ('about', 'الكيبورد والنصايح', 'Keyboard and tips', 'keyboard shortcuts tips كيبورد اختصارات نصايح',
            'اختصارات الكيبورد ونصايح البداية', 'Keyboard shortcuts and welcome tips'),
        ('about', 'سجل المشاهدة', 'Watch history', 'history continue watching clear سجل متابعة مسح',
            'مسح متابعة المشاهدة', 'Clear Continue Watching'),
        ('about', 'عن سهرة', 'About Sahra', 'about version privacy عن إصدار خصوصية',
            'الإصدار والخصوصية', 'Version and privacy'),
      ];

  Widget _searchResults(S s) {
    final q = _query.trim().toLowerCase();
    final hits = _searchIndex.where((e) =>
        !(e.$3 == 'Keyboard and tips' && (Platform.isAndroid || Platform.isIOS)) &&
        e.$2.toLowerCase().contains(q) ||
        e.$3.toLowerCase().contains(q) ||
        e.$4.toLowerCase().contains(q) ||
        e.$5.contains(q) ||
        e.$6.toLowerCase().contains(q)).toList();
    final sectionLabel = {for (final (id, _, label) in _sections(s)) id: label};
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 720),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(s.ar ? 'نتائج البحث' : 'Search results',
              style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
          const SizedBox(height: 14),
          if (hits.isEmpty)
            Text(s.ar ? 'مفيش إعدادات مطابقة لـ "$_query".' : 'No settings match "$_query".',
                style: TextStyle(color: kMuted))
          else
            for (final e in hits)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Material(
                  color: kSurface,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                    side: BorderSide(color: kStroke),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: ListTile(
                    title: Text(s.ar ? e.$2 : e.$3,
                        style: const TextStyle(fontWeight: FontWeight.w700)),
                    subtitle: Text(s.ar ? e.$5 : e.$6,
                        style: TextStyle(color: kMuted, fontSize: 12.5)),
                    trailing: Chip(
                      label: Text(sectionLabel[e.$1] ?? e.$1,
                          style: const TextStyle(fontSize: 11)),
                      visualDensity: VisualDensity.compact,
                    ),
                    onTap: () => setState(() {
                      _section = e.$1;
                      _highlightTitle = s.ar ? e.$2 : e.$3;
                      if (e.$1 == 'services') _advancedServices = true;
                      _query = '';
                      _search.clear();
                    }),
                  ),
                ),
              ),
        ],
      ),
    );
  }

  Widget _desc(String text) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Text(text, style: TextStyle(color: kMuted, fontSize: 13, height: 1.5)),
      );

  Widget _labelDesc(String label, String desc) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label),
            Text(desc, style: TextStyle(color: kMuted, fontSize: 12.5)),
          ],
        ),
      );

  Widget _eyeToggle(bool shown, VoidCallback onTap) => IconButton(
        icon: Icon(shown ? Icons.visibility_off_rounded : Icons.visibility_rounded, size: 20),
        tooltip: shown ? 'Hide' : 'Show',
        onPressed: onTap,
      );

  Widget _serviceState(S s, String name, bool on, String what) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(children: [
          Icon(on ? Icons.check_circle_rounded : Icons.circle_outlined,
              size: 20, color: on ? kSuccess : kMuted),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(name, style: const TextStyle(fontWeight: FontWeight.w700)),
                Text(what, style: TextStyle(color: kMuted, fontSize: 12.5)),
              ],
            ),
          ),
          Text(on ? (s.ar ? 'مفعّلة' : 'On') : (s.ar ? 'مش مفعّلة' : 'Off'),
              style: TextStyle(color: on ? kSuccess : kMuted, fontWeight: FontWeight.w600)),
        ]),
      );

  DateTime? _epgLastFetched() {
    final r = app.db.raw.select('SELECT MAX(fetched_at) AS m FROM epg_fetch');
    final m = r.isEmpty ? null : r.first['m'] as int?;
    return m == null ? null : DateTime.fromMillisecondsSinceEpoch(m);
  }

  Future<void> _refreshEpg() async {
    final s = S.of(context);
    final acc = app.account;
    if (acc == null) return;
    setState(() => _epgRefreshing = true);
    try {
      final ids = app.catalog.items(MediaKind.live, limit: 100).map((c) => c.id).toList();
      if (ids.isEmpty) throw StateError('no live channels');
      // Forget freshness for these channels so ensure() really refetches.
      app.db.raw.execute(
          'DELETE FROM epg_fetch WHERE stream_id IN (${List.filled(ids.length, '?').join(',')})',
          ids);
      await refreshEpgInBackground(app.db.path, acc, ids);
      await fillFromXmltvInBackground(app.db.path, acc, force: true);
      app.epg.invalidateCache();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(s.ar ? 'تم تحديث دليل البرامج' : 'TV guide updated')));
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(s.ar ? 'تعذّر تحديث الدليل، حاول تاني' : 'Could not refresh the guide. Try again.')));
    } finally {
      if (mounted) setState(() => _epgRefreshing = false);
    }
  }

  Widget _kv(String k, String v) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: LayoutBuilder(builder: (context, constraints) {
          if (constraints.maxWidth < 360) {
            return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(k, style: TextStyle(color: kMuted)),
              const SizedBox(height: 4),
              SelectableText(v),
            ]);
          }
          return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SizedBox(width: 130, child: Text(k, style: TextStyle(color: kMuted))),
            Expanded(child: SelectableText(v)),
          ]);
        }),
      );
}

class _TraktDialog extends StatefulWidget {
  const _TraktDialog();

  @override
  State<_TraktDialog> createState() => _TraktDialogState();
}

class _TraktDialogState extends State<_TraktDialog> {
  bool _cancelled = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    try {
      final ok = await AppState.instance.trakt.authorizePkce(cancelled: () => _cancelled || !mounted);
      if (mounted && !_cancelled) Navigator.of(context).pop(ok);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  @override
  void dispose() {
    _cancelled = true;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    return AlertDialog(
      backgroundColor: kSurface,
      title: Text(s.traktConnect),
      content: _error != null
          ? Text(_error!, style: TextStyle(color: kError))
          : Column(mainAxisSize: MainAxisSize.min, children: [
              const CircularProgressIndicator(),
              const SizedBox(height: 18),
              Text(s.ar ? 'كمّل تسجيل الدخول والموافقة في المتصفح.' : 'Complete sign-in and approval in your browser.'),
            ]),
      actions: [
        TextButton(
          onPressed: () {
            _cancelled = true;
            Navigator.of(context).pop(false);
          },
          child: Text(s.cancel),
        ),
      ],
    );
  }
}

class _ThemeSwatch extends StatelessWidget {
  final Palette palette;
  final String label;
  final bool selected;
  final VoidCallback onTap;
  const _ThemeSwatch({required this.palette, required this.label, required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        width: 150,
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: palette.surface,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: selected ? palette.accent : palette.stroke, width: selected ? 2 : 1),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              height: 72,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(10),
                color: palette.bg,
              ),
              clipBehavior: Clip.antiAlias,
              child: Stack(fit: StackFit.expand, children: [
                if (AppState.instance.catalog.featured() case final item?)
                  if ((item.backdrop ?? item.image) case final imageUrl?)
                    NetImage(imageUrl, decodeWidth: 160),
                ColoredBox(color: palette.glow.withValues(alpha: 0.68)),
                Align(
                  alignment: AlignmentDirectional.bottomStart,
                  child: Padding(
                    padding: const EdgeInsets.all(10),
                    child: Row(children: [
                if (palette.id == 'red') ...[
                  Image.asset('assets/al_ahly.png', width: 31, height: 42, fit: BoxFit.contain),
                  const SizedBox(width: 8),
                ],
                Container(width: 34, height: 8, decoration: BoxDecoration(color: palette.accent, borderRadius: BorderRadius.circular(4))),
                const SizedBox(width: 6),
                Container(width: 18, height: 8, decoration: BoxDecoration(color: palette.text.withValues(alpha: 0.7), borderRadius: BorderRadius.circular(4))),
                    ]),
                  ),
                ),
              ]),
            ),
            const SizedBox(height: 8),
            Row(children: [
              Expanded(child: Text(label, style: TextStyle(fontWeight: FontWeight.w700, color: palette.text))),
              if (selected) Icon(Icons.check_circle_rounded, color: palette.accent, size: 18),
            ]),
          ],
        ),
      ),
    );
  }
}
