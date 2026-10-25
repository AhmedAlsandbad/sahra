import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/strings.dart';
import '../../core/theme.dart';
import '../../data/trakt.dart';
import '../../state/app_state.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final app = AppState.instance;
  late final _traktId = TextEditingController(text: app.trakt.clientId ?? '');
  late final _traktSecret = TextEditingController(text: app.trakt.clientSecret ?? '');
  late final _tmdbKey = TextEditingController(text: app.tmdb.apiKey ?? '');

  @override
  void dispose() {
    _traktId.dispose();
    _traktSecret.dispose();
    _tmdbKey.dispose();
    super.dispose();
  }

  Widget _card(String title, List<Widget> children) => Container(
        margin: const EdgeInsets.only(bottom: 18),
        padding: const EdgeInsets.all(22),
        decoration: BoxDecoration(
          color: kSurface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: kStroke),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
            const SizedBox(height: 14),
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
      padding: const EdgeInsets.fromLTRB(32, 32, 32, 48),
      children: [
        Text(s.settings, style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w900)),
        const SizedBox(height: 22),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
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
                            padding: const EdgeInsets.only(bottom: 8),
                            child: Text(st.error!,
                                style: const TextStyle(color: Color(0xFFFF7A7A), fontSize: 13)),
                          ),
                        const SizedBox(height: 8),
                        Wrap(spacing: 12, runSpacing: 10, children: [
                          FilledButton.icon(
                            onPressed: st.running ? null : app.refreshCatalog,
                            icon: st.running
                                ? const SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(strokeWidth: 2))
                                : const Icon(Icons.refresh_rounded),
                            label: Text(s.refreshLibrary),
                          ),
                          OutlinedButton.icon(
                            onPressed: app.logout,
                            icon: const Icon(Icons.logout_rounded),
                            label: Text(s.logout),
                          ),
                        ]),
                      ],
                    );
                  },
                ),
              ]),

              // ---------------- language
              _card(s.language, [
                SegmentedButton<String>(
                  showSelectedIcon: false,
                  segments: const [
                    ButtonSegment(value: 'ar', label: Text('العربية')),
                    ButtonSegment(value: 'en', label: Text('English')),
                  ],
                  selected: {app.locale.languageCode},
                  onSelectionChanged: (v) => app.setLocale(v.first),
                ),
              ]),

              // ---------------- trakt
              _card('Trakt', [
                if (app.trakt.connected) ...[
                  Row(children: [
                    const Icon(Icons.check_circle_rounded, color: kAccent),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                          '${s.traktConnected}${app.trakt.username != null ? ' — ${app.trakt.username}' : ''}',
                          style: const TextStyle(fontWeight: FontWeight.w700)),
                    ),
                    OutlinedButton(
                      onPressed: () => setState(app.trakt.disconnect),
                      child: Text(s.traktDisconnect),
                    ),
                  ]),
                  const SizedBox(height: 10),
                  Text(s.traktScrobbleNote, style: const TextStyle(color: kMuted, fontSize: 13)),
                ] else ...[
                  Text(s.traktHelp, style: const TextStyle(color: kMuted, fontSize: 13, height: 1.6)),
                  const SizedBox(height: 14),
                  TextField(
                    controller: _traktId,
                    textDirection: TextDirection.ltr,
                    decoration: const InputDecoration(labelText: 'Client ID'),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: _traktSecret,
                    obscureText: true,
                    textDirection: TextDirection.ltr,
                    decoration: const InputDecoration(labelText: 'Client Secret'),
                  ),
                  const SizedBox(height: 14),
                  FilledButton.icon(
                    icon: const Icon(Icons.link_rounded),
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
                  style: const TextStyle(color: kMuted, fontSize: 13, height: 1.6),
                ),
                const SizedBox(height: 14),
                TextField(
                  controller: _tmdbKey,
                  obscureText: true,
                  textDirection: TextDirection.ltr,
                  decoration: const InputDecoration(labelText: 'API Key / Read Access Token'),
                ),
                const SizedBox(height: 14),
                FilledButton(
                  onPressed: () {
                    app.tmdb.setKey(_tmdbKey.text);
                    ScaffoldMessenger.of(context)
                        .showSnackBar(SnackBar(content: Text(s.save)));
                    setState(() {});
                  },
                  child: Text(s.save),
                ),
              ]),

              const SizedBox(height: 8),
              const Center(
                child: Text('Sahra 0.1.0', style: TextStyle(color: kMuted, fontSize: 12)),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _kv(String k, String v) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(width: 130, child: Text(k, style: const TextStyle(color: kMuted))),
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
            ? Text(_error!, style: const TextStyle(color: Color(0xFFFF7A7A)))
            : _code == null
                ? const SizedBox(
                    height: 80, child: Center(child: CircularProgressIndicator(color: kAccent)))
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(s.traktEnterCode, textAlign: TextAlign.center),
                      const SizedBox(height: 10),
                      SelectableText(_code!.verificationUrl,
                          style: const TextStyle(color: kMuted)),
                      const SizedBox(height: 16),
                      SelectableText(
                        _code!.userCode,
                        style: const TextStyle(
                            fontSize: 38, fontWeight: FontWeight.w900, letterSpacing: 6, color: kAccent),
                      ),
                      const SizedBox(height: 16),
                      FilledButton.icon(
                        icon: const Icon(Icons.open_in_new_rounded),
                        label: Text(s.openLink),
                        onPressed: () => launchUrl(Uri.parse(_code!.verificationUrl),
                            mode: LaunchMode.externalApplication),
                      ),
                      const SizedBox(height: 14),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2)),
                          const SizedBox(width: 10),
                          Text(s.waiting, style: const TextStyle(color: kMuted)),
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
