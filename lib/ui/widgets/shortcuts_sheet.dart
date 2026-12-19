import 'dart:io' show Platform;

import 'package:flutter/material.dart';

import '../../core/strings.dart';
import '../../core/theme.dart';
import '../../state/app_state.dart';
import 'mac_icons.dart';

/// One row of the shortcuts list: the keys (each a key cap) and what they do.
typedef ShortcutRow = (List<List<String>> keys, String label);

/// When set, overrides the platform check (tests).
bool? debugShortcutsMac;

bool get _mac => debugShortcutsMac ?? Platform.isMacOS;

/// Keyboard shortcuts grouped by where they work. Kept in step with the
/// bindings in app.dart (menu bar + shell), player.dart and multiview.dart.
List<(String title, List<ShortcutRow> rows)> shortcutGroups(S s) {
  final mac = _mac;
  final cmd = mac ? '⌘' : 'Ctrl';
  String t(String a, String e) => s.ar ? a : e;
  return [
    (t('في التطبيق', 'Around the app'), [
      ([[cmd, 'K'], [cmd, 'F']], t('بحث', 'Search')),
      ([[cmd, '1'], [cmd, '4']], t('الرئيسية، المسلسلات، الأفلام، البث المباشر', 'Home, Series, Movies, Live TV')),
      if (mac) ([[cmd, ',']], t('الإعدادات', 'Settings')),
      if (mac) ([['⌃', '⌘', 'F']], t('ملء الشاشة', 'Full screen')),
      ([[cmd, '/']], t('قايمة الاختصارات دي', 'This list of shortcuts')),
    ]),
    (t('أثناء المشاهدة', 'While watching'), [
      ([['Space'], ['K']], t('تشغيل أو إيقاف مؤقت', 'Play or pause')),
      ([['←'], ['→']], t('رجوع أو تقديم 10 ثواني، وفي البث: القناة اللي قبلها أو بعدها', 'Back or forward 10 seconds; on live TV, previous or next channel')),
      ([['J'], ['L']], t('رجوع أو تقديم 10 ثواني', 'Back or forward 10 seconds')),
      ([['↑'], ['↓']], t('الصوت أعلى أو أوطى', 'Volume up or down')),
      ([['M']], t('كتم الصوت', 'Mute')),
      ([['F']], t('الشاشة المختارة ملء الشاشة', 'Focused screen full screen')),
      ([['M']], t('كتم الصوت', 'Mute')),
      ([['L']], t('غيّر ترتيب الشاشات', 'Change layout')),
      ([['N']], t('الحلقة الجاية', 'Next episode')),
      ([['S']], t('تخطي المقدمة أو التتر لما يظهر الزر', 'Skip intro or credits when the button shows')),
      ([['P']], t('صورة داخل صورة', 'Picture in picture')),
      ([['Z']], t('تغيير مقاس الصورة', 'Change picture fit')),
      ([['B'], ['⇧', 'B']], t('إضاءة أعلى أو أوطى', 'Brightness up or down')),
      ([['Esc']], t('قفل القايمة، أو الخروج من ملء الشاشة، أو رجوع', 'Close a panel, leave full screen, or go back')),
    ]),
    (t('في البث المباشر', 'On live TV'), [
      ([['C']], t('قايمة القنوات', 'Channel list')),
      if (mac) ([['⌘', '↑'], ['⌘', '↓']], t('القناة اللي قبلها أو بعدها', 'Previous or next channel'))
      else ([['PgUp'], ['PgDn']], t('القناة اللي قبلها أو بعدها', 'Previous or next channel')),
      ([['⌫']], t('ارجع للقناة اللي كنت عليها', 'Back to the last channel')),
    ]),
    (t('في عرض أكتر من قناة', 'In multiview'), [
      ([['1'], ['4']], t('اختار الشاشة اللي صوتها شغال', 'Pick the screen you hear')),
      ([['F']], t('الشاشة المختارة ملء الشاشة', 'Focused screen full screen')),
      ([['M']], t('كتم الصوت', 'Mute')),
      ([['L']], t('غيّر ترتيب الشاشات', 'Change layout')),
      ([['Esc']], t('رجوع', 'Back')),
    ]),
  ];
}

/// First-run tips, shown once on desktop and again from Settings.
List<(IconData icon, String text)> firstRunTips(S s) {
  final cmd = _mac ? '⌘' : 'Ctrl';
  String t(String a, String e) => s.ar ? a : e;
  return [
    (Icons.search_rounded, t('اضغط $cmd K عشان تدور على أي فيلم أو مسلسل أو قناة.', 'Press $cmd K to find any movie, series or channel.')),
    (Icons.more_horiz_rounded, t('كليك يمين على أي بوستر يفتح قايمة فيها "قايمتي" و"اتشاف" وغيرهم.', 'Right-click any poster for My List, Mark as watched and more.')),
    (Icons.keyboard_rounded, t('$cmd 1 لحد $cmd 4 بينقلوك بين الرئيسية والمسلسلات والأفلام والبث.', '$cmd 1 to $cmd 4 jump between Home, Series, Movies and Live TV.')),
    (Icons.play_arrow_rounded, t('في المشغّل: مسافة للإيقاف، والأسهم للتقديم والصوت، وحرف F لملء الشاشة.', 'In the player: Space pauses, arrows seek and set volume, F goes full screen.')),
    (Icons.sync_rounded, t('وصّل Trakt من الإعدادات > الخدمات عشان مكان التوقف وقايمتي يبقوا واحد على كل أجهزتك.', 'Connect Trakt in Settings > Services to keep your place and My List the same on every device.')),
  ];
}

const _tipsKey = 'first_run_tips_seen';

/// Shows the first-run tips once per install on Mac and Windows.
Future<void> maybeShowFirstRunTips(BuildContext context) async {
  if (!(Platform.isMacOS || Platform.isWindows)) return;
  final global = AppState.instance.accounts.global;
  if (global.getKv(_tipsKey) == '1') return;
  global.setKv(_tipsKey, '1');
  await showFirstRunTips(context);
}

Future<void> showFirstRunTips(BuildContext context) {
  return showDialog<void>(
    context: context,
    builder: (dialog) {
      final s = S.of(dialog);
      return AlertDialog(
        backgroundColor: kSurface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        title: Text(s.ar ? 'أهلاً بيك في سهرة' : 'Welcome to Sahra',
            style: const TextStyle(fontWeight: FontWeight.w700)),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            for (final (icon, text) in firstRunTips(s))
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Icon(macIcon(icon), size: 20, color: kAccent),
                  const SizedBox(width: 12),
                  Expanded(child: Text(text, style: TextStyle(color: kText, fontSize: 14, height: 1.4))),
                ]),
              ),
          ]),
        ),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.pop(dialog);
              showShortcutsSheet(context);
            },
            child: Text(s.ar ? 'كل الاختصارات' : 'All shortcuts'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog),
            child: Text(s.ar ? 'يلا نبدأ' : "Let's go"),
          ),
        ],
      );
    },
  );
}

bool _sheetOpen = false;

/// The keyboard shortcuts list (⌘/ or Ctrl+/, Help menu, Settings).
Future<void> showShortcutsSheet(BuildContext context) async {
  if (_sheetOpen) return;
  _sheetOpen = true;
  try {
    await showDialog<void>(
      context: context,
      builder: (dialog) => const ShortcutsPanel(),
    );
  } finally {
    _sheetOpen = false;
  }
}

class ShortcutsPanel extends StatelessWidget {
  const ShortcutsPanel({super.key});

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final size = MediaQuery.sizeOf(context);
    return Dialog(
      backgroundColor: kSurface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      insetPadding: EdgeInsets.symmetric(horizontal: size.width < 600 ? 12 : 40, vertical: 32),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: 620, maxHeight: size.height * 0.86),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(24, 18, 12, 6),
            child: Row(children: [
              Expanded(
                child: Text(s.ar ? 'اختصارات الكيبورد' : 'Keyboard shortcuts',
                    style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
              ),
              IconButton(
                tooltip: s.ar ? 'قفل' : 'Close',
                onPressed: () => Navigator.pop(context),
                icon: Icon(macIcon(Icons.close_rounded), color: kMuted),
              ),
            ]),
          ),
          Flexible(
            child: ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.fromLTRB(24, 4, 24, 22),
              children: [
                for (final (title, rows) in shortcutGroups(s)) ...[
                  Padding(
                    padding: const EdgeInsets.only(top: 12, bottom: 6),
                    child: Text(title,
                        style: TextStyle(color: kMuted, fontSize: 13, fontWeight: FontWeight.w600)),
                  ),
                  for (final (keys, label) in rows)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 5),
                      child: Row(children: [
                        Expanded(child: Text(label, style: TextStyle(color: kText, fontSize: 14))),
                        const SizedBox(width: 12),
                        _Keys(keys),
                      ]),
                    ),
                ],
              ],
            ),
          ),
        ]),
      ),
    );
  }
}

class _Keys extends StatelessWidget {
  final List<List<String>> combos;
  const _Keys(this.combos);

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    // Key combos read left to right in both languages.
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        for (final (i, combo) in combos.indexed) ...[
          if (i > 0)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Text(s.ar ? 'أو' : 'or', style: TextStyle(color: kMuted, fontSize: 12)),
            ),
          for (final k in combo)
            Container(
              margin: const EdgeInsets.symmetric(horizontal: 2),
              constraints: const BoxConstraints(minWidth: 28),
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
              decoration: BoxDecoration(
                color: kSurface2,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: kStroke),
              ),
              alignment: Alignment.center,
              child: Text(k, style: TextStyle(color: kText, fontSize: 13, fontWeight: FontWeight.w600)),
            ),
        ],
      ]),
    );
  }
}
