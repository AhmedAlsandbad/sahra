import 'dart:async';

import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/layout.dart';
import '../../core/strings.dart';
import '../../core/app_version.dart';
import '../../core/theme.dart';
import '../../data/trakt.dart';
import 'customize_home.dart';
import 'manage_content.dart';
import '../../core/smart_names.dart';
import '../widgets/account_switcher.dart';
import '../widgets/cached_image.dart';
import '../../state/app_state.dart';
import '../widgets/smooth_scroll.dart';
import '../widgets/shortcuts_sheet.dart';
import '../widgets/mac_icons.dart';

class SettingsScreen extends StatefulWidget {
  SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final _sc = SmoothScrollController();
  final app = AppState.instance;
  late final _traktId = TextEditingController(text: app.trakt.clientId ?? '');
  late final _tmdbKey = TextEditingController(text: app.tmdb.apiKey ?? '');
  late final _osKey = TextEditingController(text: app.openSubtitlesKey ?? '');
  String _section = 'account';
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
            side: BorderSide(color: kStroke),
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

    return ListView(
      controller: _sc,
      padding: EdgeInsets.fromLTRB(
          MediaQuery.sizeOf(context).width < 600 ? 18 : 32,
          TopInset.of(context) + 16,
          MediaQuery.sizeOf(context).width < 600 ? 18 : 32, 48),
      children: [
        Text(s.settings, style: TextStyle(fontSize: 28, fontWeight: FontWeight.w700)),
        SizedBox(height: 14),
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final (id, icon, label) in [
            ('account', Icons.person_rounded, s.ar ? 'الحساب' : 'Account'),
            ('playback', Icons.play_circle_rounded, s.ar ? 'التشغيل' : 'Playback'),
            ('appearance', Icons.palette_rounded, s.ar ? 'الشكل' : 'Appearance'),
            ('services', Icons.extension_rounded, s.ar ? 'الخدمات' : 'Services'),
          ])
            ChoiceChip(
              avatar: Icon(icon, size: 18, color: _section == id ? kOnAccent : kMuted),
              label: Text(label), selected: _section == id,
              onSelected: (_) => setState(() => _section = id),
              selectedColor: kAccent, showCheckmark: false,
              labelStyle: TextStyle(color: _section == id ? kOnAccent : kText),
            ),
        ]),
        SizedBox(height: 22),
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
                            onPressed: app.logout,
                            icon: Icon(Icons.logout_rounded),
                            label: Text(s.logout),
                          ),
                        ]),
                      ],
                    );
                  },
                ),
              ]),

              // ---------------- app updates
              if (_section == 'account') _card(s.ar ? 'تحديث التطبيق' : 'App updates', [
                Text(appVersionLabel(ar: s.ar),
                    style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                const SizedBox(height: 6),
                Text(
                    s.ar
                        ? 'نزّل نسخة جهازك من صفحة الإصدارات. لو GitHub طلب تسجيل الدخول، استخدم حساب عنده صلاحية الوصول للمشروع.'
                        : 'Download the build for your device from the releases page. If GitHub asks you to sign in, use an account with access to the project.',
                    style: TextStyle(color: kMuted, fontSize: 13)),
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: () async {
                    final ok = await launchUrl(
                      Uri.parse('https://github.com/AhmedAlsandbad/sahra/releases'),
                      mode: LaunchMode.externalApplication,
                    );
                    if (!ok && context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(s.ar ? 'تعذّر فتح صفحة الإصدارات' : 'Could not open the releases page')));
                    }
                  },
                  icon: const Icon(Icons.system_update_alt_rounded),
                  label: Text(s.ar ? 'فتح صفحة الإصدارات' : 'Open releases'),
                ),
              ]),

              // ---------------- language
              if (_section == 'appearance') _card(s.language, [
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
                  Expanded(child: Text(s.ar ? 'لغة الصوت المفضلة' : 'Preferred audio')),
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
                  Expanded(child: Text(s.ar ? 'الترجمة المفضلة' : 'Preferred subtitles')),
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
                Text(s.ar ? 'حجم الترجمة' : 'Subtitle size'),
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
                  value: app.db.getKv('new_episode_alerts') != '0',
                  title: Text(s.ar ? 'تنبيه بالحلقات الجديدة' : 'New episode alerts'),
                  subtitle: Text(
                      s.ar
                          ? 'إشعار لما تنزل حلقة جديدة لمسلسل في قائمتك أو بتتابعه. المكتبة بتتحدّث كل 6 ساعات.'
                          : 'A notification when a series in My List or one you watch gets new episodes. The library refreshes every 6 hours.',
                      style: TextStyle(color: kMuted, fontSize: 12.5)),
                  onChanged: (v) => setState(() => app.db.setKv('new_episode_alerts', v ? null : '0')),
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
              if (_section == 'appearance' && !Platform.isAndroid && !Platform.isIOS)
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

              // ---------------- theme
              if (_section == 'appearance') _card(s.ar ? 'الثيم' : 'Theme', [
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

              // ---------------- trakt
              if (_section == 'services') _card('Trakt', [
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
                  Text(
                    s.ar ? 'في إعدادات تطبيق Trakt للتطوير، أضف Redirect URI التالي، ثم أدخل Client ID. لا تحتاج Client Secret.'
                         : 'Add this Redirect URI to your Trakt development app, then enter its Client ID. No Client Secret is needed.',
                    style: TextStyle(color: kMuted, fontSize: 13, height: 1.6),
                  ),
                  SelectableText(TraktService.pkceRedirect, textDirection: TextDirection.ltr),
                  SizedBox(height: 14),
                  TextField(
                    controller: _traktId,
                    textDirection: TextDirection.ltr,
                    decoration: InputDecoration(labelText: 'Client ID'),
                  ),

                  SizedBox(height: 14),
                  FilledButton.icon(
                    icon: Icon(Icons.link_rounded),
                    label: Text(s.traktConnect),
                    onPressed: () async {
                      if (_traktId.text.trim().isEmpty) return;
                      app.trakt.setClientId(_traktId.text);
                      final ok = await showDialog<bool>(
                        context: context,
                        barrierDismissible: false,
                        builder: (_) => const _TraktDialog(),
                      );
                      if (!context.mounted) return;
                      setState(() {});
                      if (ok == true) {
                        unawaited(app.syncTraktWatched(force: true));
                        unawaited(app.syncTraktWatchlist(force: true));
                      }
                      if (ok != true) {
                        ScaffoldMessenger.of(context)
                            .showSnackBar(SnackBar(content: Text(s.traktFailed)));
                      }
                    },
                  ),
                ],
              ]),

              // ---------------- tmdb
              if (_section == 'services') _card(s.ar ? 'ترجمات أونلاين (OpenSubtitles)' : 'Online subtitles (OpenSubtitles)', [
                Text(
                    s.ar
                        ? 'حط مفتاح API مجاني من opensubtitles.com عشان تدوّر على ترجمات عربي وإنجليزي من جوه المشغّل.'
                        : 'Add a free API key from opensubtitles.com to search Arabic and English subtitles from the player.',
                    style: TextStyle(color: kMuted, fontSize: 13)),
                const SizedBox(height: 10),
                TextField(
                  controller: _osKey,
                  textDirection: TextDirection.ltr,
                  decoration: InputDecoration(labelText: 'API key', prefixIcon: const Icon(Icons.key_rounded)),
                  onChanged: (v) => app.openSubtitlesKey = v,
                ),
              ]),

              if (_section == 'services') _card('TMDB', [
                Text(
                  s.ar
                      ? 'مفتاح مجاني من themoviedb.org/settings/api — بيضيف صور بجودة عالية، لوجو العنوان، صور الممثلين، و"ممكن يعجبك كمان".'
                      : 'Free key from themoviedb.org/settings/api — adds HD art, title logos, cast photos and "More like this".',
                  style: TextStyle(color: kMuted, fontSize: 13, height: 1.6),
                ),
                SizedBox(height: 14),
                TextField(
                  controller: _tmdbKey,
                  obscureText: true,
                  textDirection: TextDirection.ltr,
                  decoration: InputDecoration(labelText: 'API Key / Read Access Token'),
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

              SizedBox(height: 8),
              Center(
                child: Text(s.appName, style: TextStyle(color: kMuted, fontSize: 12)),
              ),
            ],
          ),
        ),
      ],
    );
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
          ? Text(_error!, style: const TextStyle(color: kError))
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
