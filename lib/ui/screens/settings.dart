import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/layout.dart';
import '../../core/strings.dart';
import '../../core/theme.dart';
import '../../data/trakt.dart';
import 'customize_home.dart';
import '../../state/app_state.dart';

class SettingsScreen extends StatefulWidget {
  SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final app = AppState.instance;
  late final _traktId = TextEditingController(text: app.trakt.clientId ?? '');
  late final _traktSecret = TextEditingController(text: app.trakt.clientSecret ?? '');
  late final _tmdbKey = TextEditingController(text: app.tmdb.apiKey ?? '');
  bool _tmdbTesting = false;
  bool? _tmdbOk;
  String? _tmdbStatus;

  @override
  void dispose() {
    _traktId.dispose();
    _traktSecret.dispose();
    _tmdbKey.dispose();
    super.dispose();
  }

  Widget _card(String title, List<Widget> children) => Container(
        margin: EdgeInsets.only(bottom: 18),
        padding: EdgeInsets.all(22),
        decoration: BoxDecoration(
          color: kSurface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: kStroke),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
            SizedBox(height: 14),
            ...children,
          ],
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
      padding: EdgeInsets.fromLTRB(32, TopInset.of(context) + 16, 32, 48),
      children: [
        Text(s.settings, style: TextStyle(fontSize: 28, fontWeight: FontWeight.w900)),
        SizedBox(height: 22),
        ConstrainedBox(
          constraints: BoxConstraints(maxWidth: 720),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // ---------------- account
              _card(s.account, [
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
                        if (st.error != null)
                          Padding(
                            padding: EdgeInsets.only(bottom: 8),
                            child: Text(st.error!,
                                style: TextStyle(color: Color(0xFFFF7A7A), fontSize: 13)),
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
              _card(s.ar ? 'تحديث التطبيق' : 'App updates', [
                Text(s.ar ? 'افتح صفحة الإصدارات لتنزيل أحدث نسخة وتثبيتها.' : 'Open the releases page to download and install the latest version.',
                    style: TextStyle(color: kMuted, fontSize: 13)),
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: () async {
                    final ok = await launchUrl(Uri.parse('https://github.com/AhmedAlsandbad/sahra/releases/latest'), mode: LaunchMode.externalApplication);
                    if (!ok && context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(s.ar ? 'تعذّر فتح صفحة الإصدارات' : 'Could not open the releases page')));
                    }
                  },
                  icon: const Icon(Icons.system_update_alt_rounded),
                  label: Text(s.ar ? 'فتح صفحة الإصدارات' : 'Open releases'),
                ),
              ]),

              // ---------------- language
              _card(s.language, [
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
              _card(s.ar ? 'التشغيل' : 'Playback', [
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
              ]),

              // ---------------- home layout
              _card(s.customizeHome, [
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

              // ---------------- theme
              _card(s.ar ? 'الثيم' : 'Theme', [
                Wrap(spacing: 14, runSpacing: 14, children: [
                  for (final pal in Palette.all)
                    _ThemeSwatch(
                      palette: pal,
                      label: switch (pal.id) {
                        'red' => s.ar ? 'الأهلي' : 'Al Ahly',
                        'royal' => s.ar ? 'الملكي' : 'Royal',
                        'oled' => s.ar ? 'أسود OLED' : 'OLED black',
                        'midnight' => s.ar ? 'ليل سينمائي' : 'Midnight',
                        'streaming' => s.ar ? 'سينما حمراء' : 'Red Cinema',
                        'studio' => s.ar ? 'استوديو' : 'Studio',
                        _ => s.ar ? 'سهرة' : 'Sahra',
                      },
                      selected: Palette.current.id == pal.id,
                      onTap: () => app.setTheme(pal.id),
                    ),
                ]),
              ]),

              // ---------------- trakt
              _card('Trakt', [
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
                ] else ...[
                  Text(s.traktHelp, style: TextStyle(color: kMuted, fontSize: 13, height: 1.6)),
                  SizedBox(height: 14),
                  TextField(
                    controller: _traktId,
                    textDirection: TextDirection.ltr,
                    decoration: InputDecoration(labelText: 'Client ID'),
                  ),
                  SizedBox(height: 10),
                  TextField(
                    controller: _traktSecret,
                    obscureText: true,
                    textDirection: TextDirection.ltr,
                    decoration: InputDecoration(labelText: 'Client Secret'),
                  ),
                  SizedBox(height: 14),
                  FilledButton.icon(
                    icon: Icon(Icons.link_rounded),
                    label: Text(s.traktConnect),
                    onPressed: () async {
                      if (_traktId.text.trim().isEmpty || _traktSecret.text.trim().isEmpty) return;
                      app.trakt.setCredentials(_traktId.text, _traktSecret.text);
                      final ok = await showDialog<bool>(
                        context: context,
                        barrierDismissible: false,
                        builder: (_) => const _TraktDialog(),
                      );
                      if (!context.mounted) return;
                      setState(() {});
                      if (ok != true) {
                        ScaffoldMessenger.of(context)
                            .showSnackBar(SnackBar(content: Text(s.traktFailed)));
                      }
                    },
                  ),
                ],
              ]),

              // ---------------- tmdb
              _card('TMDB', [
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
                          size: 20, color: _tmdbOk! ? const Color(0xFF3DDC84) : const Color(0xFFFF5A5F)),
                      const SizedBox(width: 6),
                      Text(
                        _tmdbOk!
                            ? (s.ar ? 'متصل ✓ — المفتاح شغال' : 'Connected ✓ — key works')
                            : (_tmdbStatus ?? ''),
                        style: TextStyle(color: _tmdbOk! ? const Color(0xFF3DDC84) : const Color(0xFFFF5A5F)),
                      ),
                    ]),
                ]),
              ]),

              SizedBox(height: 8),
              Center(
                child: Text('Sahra 0.7.0', style: TextStyle(color: kMuted, fontSize: 12)),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _kv(String k, String v) => Padding(
        padding: EdgeInsets.only(bottom: 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(width: 130, child: Text(k, style: TextStyle(color: kMuted))),
            Expanded(child: SelectableText(v)),
          ],
        ),
      );
}

class _TraktDialog extends StatefulWidget {
  const _TraktDialog();

  @override
  State<_TraktDialog> createState() => _TraktDialogState();
}

class _TraktDialogState extends State<_TraktDialog> {
  final trakt = AppState.instance.trakt;
  DeviceCode? _code;
  String? _error;
  bool _cancelled = false;

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    try {
      final code = await trakt.requestDeviceCode();
      if (!mounted) return;
      setState(() => _code = code);
      final ok = await trakt.pollForToken(code, cancelled: () => _cancelled || !mounted);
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
      content: SizedBox(
        width: 380,
        child: _error != null
            ? Text(_error!, style: TextStyle(color: Color(0xFFFF7A7A)))
            : _code == null
                ? SizedBox(
                    height: 80, child: Center(child: CircularProgressIndicator(color: kAccent)))
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(s.traktEnterCode, textAlign: TextAlign.center),
                      SizedBox(height: 10),
                      SelectableText(_code!.verificationUrl,
                          style: TextStyle(color: kMuted)),
                      SizedBox(height: 16),
                      SelectableText(
                        _code!.userCode,
                        style: TextStyle(
                            fontSize: 38, fontWeight: FontWeight.w900, letterSpacing: 6, color: kAccent),
                      ),
                      SizedBox(height: 16),
                      FilledButton.icon(
                        icon: Icon(Icons.open_in_new_rounded),
                        label: Text(s.openLink),
                        onPressed: () => launchUrl(Uri.parse(_code!.verificationUrl),
                            mode: LaunchMode.externalApplication),
                      ),
                      SizedBox(height: 14),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2)),
                          SizedBox(width: 10),
                          Text(s.waiting, style: TextStyle(color: kMuted)),
                        ],
                      ),
                    ],
                  ),
      ),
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
              height: 64,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(10),
                image: DecorationImage(
                  image: AssetImage(palette.id == 'red' ? 'assets/theme_stadium.png' : palette.id == 'studio' ? 'assets/theme_studio.png' : 'assets/theme_cinema.png'),
                  fit: BoxFit.cover,
                  colorFilter: ColorFilter.mode(palette.bg.withValues(alpha: 0.35), BlendMode.darken),
                ),
              ),
              padding: const EdgeInsets.all(10),
              alignment: AlignmentDirectional.bottomStart,
              child: Row(children: [
                if (palette.id == 'red') ...[
                  Image.asset('assets/al_ahly.png', width: 31, height: 42, fit: BoxFit.contain),
                  const SizedBox(width: 8),
                ],
                Container(width: 34, height: 8, decoration: BoxDecoration(color: palette.accent, borderRadius: BorderRadius.circular(4))),
                const SizedBox(width: 6),
                Container(width: 18, height: 8, decoration: BoxDecoration(color: Colors.white70, borderRadius: BorderRadius.circular(4))),
              ]),
            ),
            const SizedBox(height: 8),
            Row(children: [
              Expanded(child: Text(label, style: const TextStyle(fontWeight: FontWeight.w800))),
              if (selected) Icon(Icons.check_circle_rounded, color: palette.accent, size: 18),
            ]),
          ],
        ),
      ),
    );
  }
}
