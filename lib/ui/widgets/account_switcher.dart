import 'package:flutter/material.dart';

import '../../core/strings.dart';
import '../../core/theme.dart';
import '../../data/accounts.dart';
import '../../state/app_state.dart';
import '../screens/login.dart';

const _avatarColors = [
  Color(0xFF6C8CFF),
  Color(0xFFFF8A65),
  Color(0xFF4DD0A7),
  Color(0xFFE57EC9),
  Color(0xFFFFC857),
  Color(0xFF7FD1F2),
  Color(0xFFB49CFF),
  Color(0xFFFF6B81),
];

Color accountColor(String id) {
  var h = 0;
  for (final c in id.codeUnits) {
    h = (h * 31 + c) & 0x7fffffff;
  }
  return _avatarColors[h % _avatarColors.length];
}

/// Round avatar with the playlist's initials on its own colour.
class AccountAvatar extends StatelessWidget {
  final AccountInfo info;
  final double size;
  final bool active;
  const AccountAvatar({super.key, required this.info, this.size = 36, this.active = false});

  @override
  Widget build(BuildContext context) {
    final c = accountColor(info.id);
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [c, Color.lerp(c, Colors.black, 0.35)!],
        ),
        border: Border.all(color: active ? kAccent : Colors.white.withValues(alpha: 0.18), width: active ? 2 : 1),
        boxShadow: active ? [BoxShadow(color: kAccent.withValues(alpha: 0.35), blurRadius: 12)] : null,
      ),
      child: Text(
        info.initials,
        textDirection: TextDirection.ltr,
        style: TextStyle(color: kText, fontWeight: FontWeight.w700, fontSize: size * 0.38, height: 1),
      ),
    );
  }
}

String accountSubtitle(AccountInfo a) {
  final host = Uri.tryParse(a.server.startsWith('http') ? a.server : 'http://${a.server}')?.host ?? a.server;
  return '${a.username} · $host';
}

void openAddPlaylist(BuildContext context) {
  Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => LoginScreen(addMode: true)));
}

/// Quick switcher: a sheet listing playlists, with "Add playlist".
Future<void> showAccountSwitcher(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    backgroundColor: kSurface,
    builder: (sheet) => SafeArea(child: AccountList(onDone: () => Navigator.pop(sheet))),
  );
}

/// Playlists with switch / rename / edit / remove. Used by the quick
/// switcher and the settings page ([manage] adds the edit actions).
class AccountList extends StatelessWidget {
  final bool manage;
  final VoidCallback? onDone;
  const AccountList({super.key, this.manage = false, this.onDone});

  Future<void> _rename(BuildContext context, AccountInfo a) async {
    final s = S.of(context);
    final c = TextEditingController(text: a.name);
    final name = await showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text(s.ar ? 'تغيير الاسم' : 'Rename playlist'),
        content: TextField(controller: c, autofocus: true, onSubmitted: (v) => Navigator.pop(d, v)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d), child: Text(s.ar ? 'إلغاء' : 'Cancel')),
          FilledButton(onPressed: () => Navigator.pop(d, c.text), child: Text(s.ar ? 'حفظ' : 'Save')),
        ],
      ),
    );
    c.dispose();
    if (name == null || name.trim().isEmpty) return;
    await AppState.instance.editAccount(a.copyWith(name: name.trim()));
  }

  Future<void> _remove(BuildContext context, AccountInfo a) async {
    final s = S.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text(s.ar ? 'حذف "${a.name}"؟' : 'Remove "${a.name}"?'),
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
    if (ok == true) await AppState.instance.removeAccount(a.id);
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final app = AppState.instance;
    return ListenableBuilder(
      listenable: app,
      builder: (context, _) {
        final list = app.accounts.accounts;
        final activeId = app.activeAccount?.id;
        // Own Material so ListTile ink shows on coloured cards.
        return Material(
          type: MaterialType.transparency,
          child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!manage)
              Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(20, 0, 20, 8),
                child: Text(s.ar ? 'قوائم التشغيل' : 'Playlists',
                    style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
              ),
            for (final a in list)
              ListTile(
                contentPadding: EdgeInsetsDirectional.only(start: manage ? 0 : 20, end: manage ? 0 : 12),
                leading: Opacity(
                    opacity: a.paused && a.id != activeId ? 0.45 : 1,
                    child: AccountAvatar(info: a, active: a.id == activeId, size: 40)),
                title: Text(a.name, maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w700)),
                // Isolated LTR run, aligned with the title in both directions.
                subtitle: Text('\u2066${accountSubtitle(a)}\u2069',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: kMuted, fontSize: 12.5)),
                trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                  if (manage && list.length > 1)
                    Tooltip(
                      message: s.ar
                          ? 'لما تقفلها، محتواها مش هيظهر في البحث والرئيسية لحد ما تشغلها تاني'
                          : "When off, its titles stay out of search and Home until you turn it back on",
                      child: Switch(
                        key: ValueKey('playlist-on-${a.id}'),
                        value: !a.paused,
                        activeColor: kAccent,
                        onChanged: (on) async {
                          final ok = await app.setPlaylistPaused(a.id, !on);
                          if (!ok && context.mounted) {
                            ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
                                content: Text(s.ar
                                    ? 'لازم قائمة واحدة على الأقل تفضل شغالة'
                                    : 'At least one playlist has to stay on')));
                          }
                        },
                      ),
                    ),
                  if (a.paused && a.id != activeId)
                    Padding(
                      padding: const EdgeInsetsDirectional.only(end: 6),
                      child: Text(s.ar ? 'موقوفة' : 'Off', style: TextStyle(color: kMuted, fontSize: 12)),
                    ),
                  if (a.id == activeId)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                      decoration: BoxDecoration(
                        color: kAccent.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(color: kAccent.withValues(alpha: 0.5)),
                      ),
                      child: Text(s.ar ? 'نشطة' : 'Active',
                          style: TextStyle(color: kAccent, fontSize: 12, fontWeight: FontWeight.w600)),
                    )
                  else if (manage)
                    TextButton(
                      onPressed: () => app.switchAccount(a.id),
                      child: Text(s.ar ? 'تبديل' : 'Switch'),
                    ),
                  if (manage)
                    PopupMenuButton<String>(
                      tooltip: s.ar ? 'خيارات' : 'Options',
                      onSelected: (v) {
                        switch (v) {
                          case 'rename':
                            _rename(context, a);
                          case 'edit':
                            Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => LoginScreen(edit: a)));
                          case 'remove':
                            _remove(context, a);
                        }
                      },
                      itemBuilder: (_) => [
                        PopupMenuItem(value: 'rename', child: Text(s.ar ? 'تغيير الاسم' : 'Rename')),
                        PopupMenuItem(value: 'edit', child: Text(s.ar ? 'تعديل البيانات' : 'Edit details')),
                        PopupMenuItem(value: 'remove', child: Text(s.ar ? 'حذف' : 'Remove')),
                      ],
                    ),
                ]),
                onTap: a.id == activeId
                    ? null
                    : () {
                        onDone?.call();
                        app.switchAccount(a.id);
                      },
              ),
            Padding(
              padding: EdgeInsetsDirectional.fromSTEB(manage ? 0 : 16, 8, manage ? 0 : 16, 8),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: OutlinedButton.icon(
                  onPressed: () {
                    onDone?.call();
                    openAddPlaylist(context);
                  },
                  icon: const Icon(Icons.add_rounded),
                  label: Text(s.ar ? 'إضافة قائمة' : 'Add playlist'),
                ),
              ),
            ),
          ],
          ),
        );
      },
    );
  }
}
