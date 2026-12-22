import 'dart:io' show Platform;

import 'package:flutter/material.dart';

import '../../core/app_version.dart';
import '../../core/strings.dart';
import '../../core/theme.dart';
import '../../core/update_check.dart';
import '../../state/updates.dart';

/// "A new version of Sahra is ready" with Install / Skip / Later.
Future<void> showUpdateDialog(BuildContext context, UpdateInfo info) =>
    // Not barrier-dismissible: while a download/install is running a
    // stray tap outside must not strand it; Skip/Later cover idle.
    showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _UpdateDialog(info));

class _UpdateDialog extends StatefulWidget {
  final UpdateInfo info;
  const _UpdateDialog(this.info);

  @override
  State<_UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<_UpdateDialog> {
  bool _busy = false;
  bool _failed = false;

  Future<void> _install() async {
    if (_busy) return; // single-flight (Updates.install guards too)
    setState(() {
      _busy = true;
      _failed = false;
    });
    final ok = await Updates.instance.install(widget.info);
    if (!mounted) return;
    if (!ok) {
      setState(() {
        _busy = false;
        _failed = true;
      });
      return;
    }
    // An in-app install closes (and on macOS relaunches) Sahra itself;
    // a browser download just closes this dialog.
    if (!Updates.instance.installWillRestart) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final ar = S.of(context).ar;
    final info = widget.info;
    final mac = Platform.isMacOS;
    // In-app download (progress bar, Sahra restarts) vs browser hand-off:
    // derived from the actual file + checksum + platform path, so an
    // Atom-fallback update (no SHA-256) never promises an in-app
    // install it cannot do.
    final inApp = updateInstallsInApp(
      info,
      isWindows: Platform.isWindows,
      isMacOS: mac,
      macCanSelfInstall: mac && Updates.instance.macCanSelfInstall,
    );
    // Mac browser path is the DMG only when the release carries one;
    // otherwise install() opens the releases page.
    final macDmg = mac && !inApp && info.fallbackUrl != null;
    final current = kAppBuild.trim();
    final name = info.name;
    final hint = TextStyle(color: Theme.of(context).hintColor, fontSize: 13.5, height: 1.4);
    return PopScope(
      // Back/Escape must not dismiss mid-download/install either.
      canPop: !_busy,
      child: AlertDialog(
      title: Text(ar ? 'نسخة جديدة من سهرة' : 'A new version of Sahra'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(ar
                  ? 'بيلد ${info.build}${name == null ? '' : ' ($name)'} جاهز${current.isEmpty ? '' : '، وانت على بيلد $current'}.'
                  : 'Build ${info.build}${name == null ? '' : ' ($name)'} is ready${current.isEmpty ? '' : '. You have build $current'}.'),
              if (info.notes != null) ...[
                const SizedBox(height: 12),
                Text(ar ? 'إيه الجديد' : "What's new",
                    style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5)),
                const SizedBox(height: 4),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 150),
                  child: SingleChildScrollView(
                    child: SelectableText(info.notes!, style: hint),
                  ),
                ),
              ],
              const SizedBox(height: 10),
              Text(
                inApp
                    ? (mac
                        ? (ar
                            ? 'هيتنزّل هنا، وسهرة هتقفل وتفتح تاني بالنسخة الجديدة. بياناتك وبلايليستاتك هتفضل زي ما هي.'
                            : 'It downloads here, then Sahra closes and reopens as the new version. Your playlists and data stay as they are.')
                        : (ar
                            ? 'هيتنزّل هنا، وسهرة هتقفل عشان المثبّت يكمّل. بياناتك وبلايليستاتك هتفضل زي ما هي.'
                            : 'It downloads here, then Sahra closes so the installer can finish. Your playlists and data stay as they are.'))
                    : macDmg
                        ? (ar
                            ? 'هيتنزّل في المتصفح. افتحه واسحب سهرة لـ Applications مكان القديمة، وبياناتك وبلايليستاتك هتفضل زي ما هي.'
                            : 'It downloads in your browser. Open it and drag Sahra into Applications over the old one. Your playlists and data stay as they are.')
                        : (ar
                            ? 'صفحة الإصدارات هتفتح في المتصفح عشان تنزّل النسخة الجديدة من هناك.'
                            : 'The releases page opens in your browser so you can download the new version from there.'),
                style: hint,
              ),
              if (_busy && inApp) ...[
                const SizedBox(height: 14),
                ValueListenableBuilder<double?>(
                  valueListenable: Updates.instance.progress,
                  builder: (_, v, __) => LinearProgressIndicator(value: v),
                ),
              ],
              if (_failed) ...[
                const SizedBox(height: 12),
                Text(
                    Updates.instance.lastError == UpdateError.checksum
                        ? (ar
                            ? 'الملف اللي نزل مش مطابق للنسخة المنشورة، فما شغلتهوش. جرّب تاني أو افتح صفحة الإصدارات.'
                            : "The downloaded file didn't match the published one, so it wasn't run. Try again or open the releases page.")
                        : (ar
                            ? 'التنزيل ما كملش. جرّب تاني أو افتح صفحة الإصدارات.'
                            : "The download didn't finish. Try again or open the releases page."),
                    style: TextStyle(color: kError, fontSize: 13)),
              ],
            ]),
      ),
      actions: [
        TextButton(
          onPressed: _busy
              ? null
              : () {
                  Updates.instance.skip(info);
                  Navigator.of(context).pop();
                },
          child: Text(ar ? 'تخطّي النسخة دي' : 'Skip this version'),
        ),
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: Text(ar ? 'بعدين' : 'Later'),
        ),
        FilledButton.icon(
          onPressed: _busy ? null : _install,
          icon: const Icon(Icons.system_update_alt_rounded),
          label: Text(ar ? 'نزّل التحديث' : 'Download update'),
        ),
      ],
      ),
    );
  }
}
