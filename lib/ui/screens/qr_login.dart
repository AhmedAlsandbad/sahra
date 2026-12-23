import 'dart:async';
import 'dart:io' show InternetAddress;

import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../core/login_input.dart';
import '../../core/strings.dart';
import '../../core/theme.dart';
import '../../data/accounts.dart';
import '../../data/models.dart';
import '../../data/qr_pairing.dart';
import '../../state/app_state.dart';
import '../widgets/ui_kit.dart';

enum _Phase { loading, ready, noNetwork, failed, expired, locked, success }

/// "Add by QR": shows a one-time QR code; scanning it with a phone on
/// the same Wi-Fi opens a form (served by [QrPairingServer]) for the
/// playlist details, which then go through [AppState.login] exactly
/// like the manual form.
class QrLoginScreen extends StatefulWidget {
  /// Pushed over the "Add playlist" form: on success that form goes too.
  /// (Signing in already pops to the first route; this is belt and
  /// braces for if that ever changes.)
  final bool addMode;

  const QrLoginScreen({super.key, this.addMode = false});

  @override
  State<QrLoginScreen> createState() => _QrLoginScreenState();
}

class _QrLoginScreenState extends State<QrLoginScreen> {
  QrPairingServer? _server;
  Timer? _tick;
  _Phase _phase = _Phase.loading;
  bool _submitting = false;
  bool _starting = false;
  bool _disposedDuringSubmit = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_start());
  }

  @override
  void dispose() {
    _tick?.cancel();
    if (_submitting) {
      // Signing in pops this screen (AppState.login pops to the first
      // route) while the phone is still waiting for its answer. The
      // server must live long enough to send that answer; it tears
      // itself down right after (success, or closeAfter on failure),
      // so nothing is left listening.
      _disposedDuringSubmit = true;
    } else {
      unawaited(_server?.close() ?? Future<void>.value());
    }
    super.dispose();
  }

  Future<void> _start() async {
    // Re-entry guard: double-tapping Try again (or a tap racing
    // initState) must not start two pairing servers and leak one.
    if (_starting) return;
    _starting = true;
    try {
      await _startOnce();
    } finally {
      _starting = false;
    }
  }

  Future<void> _startOnce() async {
    final old = _server;
    _server = null;
    _tick?.cancel();
    if (old != null) await old.close();
    if (!mounted) return;
    setState(() {
      _phase = _Phase.loading;
      _error = null;
      _submitting = false;
    });
    try {
      final ip = await findLanIpv4();
      if (!mounted) return;
      if (ip == null) {
        setState(() => _phase = _Phase.noNetwork);
        return;
      }
      final server = await QrPairingServer.start(
        onSubmit: _onSubmit,
        address: InternetAddress(ip),
        hostForUrl: ip,
      );
      if (!mounted) {
        await server.close();
        return;
      }
      _server = server;
      setState(() => _phase = _Phase.ready);
      _tick = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted && _phase == _Phase.ready) setState(() {});
      });
      unawaited(server.done.then((end) {
        if (identical(_server, server)) _onDone(end);
      }));
    } catch (_) {
      if (mounted) setState(() => _phase = _Phase.failed);
    }
  }

  void _onDone(QrPairingEnd end) {
    _tick?.cancel();
    if (!mounted) return;
    switch (end) {
      case QrPairingEnd.success:
        setState(() => _phase = _Phase.success);
        // Signing in normally popped us already; if we are somehow
        // still here, leave like the manual add form does.
        unawaited(Future<void>.delayed(const Duration(milliseconds: 700), () {
          if (!mounted) return;
          final nav = Navigator.of(context);
          if (nav.canPop()) nav.pop();
          if (widget.addMode && nav.canPop()) nav.pop();
        }));
      case QrPairingEnd.expired:
        if (_phase == _Phase.ready) setState(() => _phase = _Phase.expired);
      case QrPairingEnd.locked:
        if (_phase == _Phase.ready) setState(() => _phase = _Phase.locked);
      case QrPairingEnd.cancelled:
        break;
    }
  }

  /// Credentials arrived from the phone: same path as the manual form,
  /// including the duplicate and secure-store questions. The outcome
  /// is what the phone is told; the specific error stays on this screen.
  Future<QrSubmitOutcome> _onSubmit(QrPairingPayload payload) async {
    if (mounted) {
      setState(() {
        _submitting = true;
        _error = null;
      });
    }
    try {
      // Same duplicate warning as the manual form: continuing updates
      // the saved playlist's password instead of adding a second copy.
      final existing =
          AppState.instance.accounts.find(payload.server, payload.username);
      if (existing != null) {
        if (!mounted) return _goneFailure();
        if (await askDuplicatePlaylist(context, existing.name) != true) {
          if (mounted) {
            final ar = S.of(context).ar;
            setState(() => _error = ar
                ? 'ما كملناش عشان القائمة دي موجودة أصلًا. اللي على الموبايل يقدر يجرّب تاني.'
                : 'Stopped because this playlist is already saved. The phone can try again.');
          }
          return QrSubmitOutcome.failure(
            errorAr: 'القائمة دي موجودة أصلًا على الجهاز ده، فما ضفناهاش تاني.',
            errorEn:
                'This playlist is already saved on this device, so it was not added again.',
            closeAfter: _disposedDuringSubmit,
          );
        }
        if (!mounted) return _goneFailure();
      }
      await _login(payload, allowUnsaved: false);
      return const QrSubmitOutcome.success();
    } on SecureStoreUnavailable {
      if (!mounted) return _goneFailure();
      final agreed = await _askContinueUnsaved();
      if (agreed != true) {
        if (mounted) {
          final ar = S.of(context).ar;
          setState(() => _error = ar
              ? 'ما كملناش عشان الباسورد مش هيتحفظ بأمان. اللي على الموبايل يقدر يجرّب تاني.'
              : "Stopped because the password can't be saved securely. The phone can try again.");
        }
        return QrSubmitOutcome.failure(
          errorAr: 'ما كملناش عشان الباسورد مش هيتحفظ بأمان على الجهاز ده.',
          errorEn:
              "Stopped because the password can't be saved securely on this device.",
          closeAfter: _disposedDuringSubmit,
        );
      }
      try {
        await _login(payload, allowUnsaved: true);
        return const QrSubmitOutcome.success();
      } catch (e) {
        return _failure(e);
      }
    } catch (e) {
      return _failure(e);
    } finally {
      _submitting = false;
      if (mounted) setState(() {});
    }
  }

  Future<void> _login(QrPairingPayload payload, {required bool allowUnsaved}) {
    return AppState.instance.login(
      Account(
          server: payload.server,
          username: payload.username,
          password: payload.password),
      name: payload.name,
      allowUnsaved: allowUnsaved,
    );
  }

  QrSubmitOutcome _failure(Object e) {
    if (mounted) {
      // Same specific, actionable text as the manual form — never a
      // raw exception dump (it can carry the provider URL).
      setState(() => _error = describeLoginError(e, ar: S.of(context).ar));
    }
    return QrSubmitOutcome.failure(closeAfter: _disposedDuringSubmit);
  }

  QrSubmitOutcome _goneFailure() =>
      const QrSubmitOutcome.failure(closeAfter: true);

  /// Same question as the manual form (login.dart): never fall back to
  /// saving the password as plain text.
  Future<bool?> _askContinueUnsaved() {
    final ar = S.of(context).ar;
    return showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        key: const Key('secure-store-unavailable'),
        icon: const Icon(Icons.lock_outline_rounded),
        title: Text(ar
            ? 'مش هقدر أحفظ الباسورد بأمان'
            : "Can't save the password securely"),
        content: Text(ar
            ? 'التخزين الآمن على الجهاز ده مش شغال، فسهرة مش هتحفظ الباسورد. تقدر تكمل من غير حفظ، وهتكتبه تاني أول ما تفتح سهرة المرة الجاية.'
            : "This device's secure storage isn't working, so Sahra won't save the password. You can go on without saving it and type it again the next time you open Sahra."),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(ar ? 'إلغاء' : 'Cancel')),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(ar ? 'كمّل من غير حفظ' : 'Continue without saving'),
          ),
        ],
      ),
    );
  }

  String _countdown() {
    final left = _server?.remaining ?? Duration.zero;
    final m = left.inMinutes;
    final s = left.inSeconds % 60;
    return '$m:${s.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final ar = s.ar;
    return PopScope(
      // While the phone's details are being checked, leaving would
      // strand it mid-answer; the check is short (and signing in pops
      // this screen itself on success).
      canPop: !_submitting && _phase != _Phase.success,
      child: Scaffold(
        extendBodyBehindAppBar: true,
        appBar: AppBar(backgroundColor: Colors.transparent, elevation: 0),
        body: Container(
          decoration: BoxDecoration(
            gradient: RadialGradient(
              center: const Alignment(0, -0.6),
              radius: 1.2,
              colors: [Palette.current.glow, kBg],
            ),
          ),
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 460),
                child: Glass(
                  padding: const EdgeInsets.fromLTRB(28, 32, 28, 20),
                  radius: BorderRadius.circular(Radii.xl),
                  opacity: 0.6,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(ar ? 'الإضافة برمز QR' : 'Add by QR',
                          style: const TextStyle(
                              fontSize: 20, fontWeight: FontWeight.w700)),
                      const SizedBox(height: 4),
                      Text(
                          ar
                              ? 'امسح الرمز بكاميرا موبايلك واكتب بيانات اشتراكك هناك'
                              : 'Scan the code with your phone camera and type your subscription details there',
                          style: TextStyle(color: kMuted)),
                      const SizedBox(height: 20),
                      ..._body(ar),
                      const SizedBox(height: 16),
                      OutlinedButton(
                        onPressed: _submitting || _phase == _Phase.success
                            ? null
                            : () => Navigator.of(context).maybePop(),
                        child: Text(ar ? 'إلغاء' : 'Cancel'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _body(bool ar) {
    switch (_phase) {
      case _Phase.loading:
        return [
          const Center(
            child: Padding(
              padding: EdgeInsets.symmetric(vertical: 48),
              child: CircularProgressIndicator(),
            ),
          ),
          Text(ar ? 'بنجهّز الرمز…' : 'Preparing the code…',
              textAlign: TextAlign.center, style: TextStyle(color: kMuted)),
        ];
      case _Phase.noNetwork:
        return _message(
          ar,
          icon: Icons.wifi_off_rounded,
          title: ar ? 'مش لاقيين شبكة محلية' : 'No local network found',
          body: ar
              ? 'الإضافة برمز QR محتاجة الجهاز ده والموبايل على نفس شبكة الواي فاي. وصّل الجهاز بالواي فاي وجرّب تاني، أو اكتب البيانات بنفسك من الشاشة اللي فاتت.'
              : 'Add by QR needs this device and your phone on the same Wi-Fi. Connect this device to Wi-Fi and try again, or type the details yourself on the previous screen.',
        );
      case _Phase.failed:
        return _message(
          ar,
          icon: Icons.qr_code_2_rounded,
          title: ar ? 'ما عرفناش نبدأ' : "Couldn't start",
          body: ar
              ? 'حصلت مشكلة واحنا بنجهّز الرمز. جرّب تاني، أو اكتب البيانات بنفسك من الشاشة اللي فاتت.'
              : 'Something went wrong preparing the code. Try again, or type the details yourself on the previous screen.',
        );
      case _Phase.expired:
        return _message(
          ar,
          icon: Icons.timer_off_outlined,
          title: ar ? 'الرمز انتهى' : 'Code expired',
          body: ar
              ? 'الرمز بيشتغل ٥ دقايق بس. اعمل رمز جديد وامسحه بموبايلك.'
              : 'Codes last 5 minutes. Make a new one and scan it with your phone.',
        );
      case _Phase.locked:
        return _message(
          ar,
          icon: Icons.lock_outline_rounded,
          title: ar ? 'محاولات كتير' : 'Too many attempts',
          body: ar
              ? 'وقفنا الرمز ده بعد محاولات كتير ما نجحتش. اعمل رمز جديد لو عايز تحاول تاني.'
              : 'This code was stopped after too many failed attempts. Make a new one to try again.',
        );
      case _Phase.success:
        return [
          Icon(Icons.check_circle_rounded, size: 64, color: kSuccess),
          const SizedBox(height: 12),
          Text(ar ? 'تم الاتصال' : 'Connected',
              textAlign: TextAlign.center,
              style:
                  const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
        ];
      case _Phase.ready:
        final server = _server!;
        final left = server.remaining;
        return [
          Center(
            child: Opacity(
              opacity: _submitting ? 0.45 : 1,
              child: Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(Radii.l),
                ),
                child: QrImageView(
                  data: server.url.toString(),
                  version: QrVersions.auto,
                  size: 232,
                  padding: EdgeInsets.zero,
                  backgroundColor: Colors.white,
                  semanticsLabel:
                      ar ? 'رمز QR للإضافة' : 'QR code to add a playlist',
                ),
              ),
            ),
          ),
          const SizedBox(height: 14),
          if (_submitting)
            Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2.4)),
              const SizedBox(width: 10),
              Flexible(
                child: Text(
                    ar
                        ? 'بنراجع البيانات اللي وصلت من الموبايل…'
                        : 'Checking the details from your phone…',
                    style: TextStyle(color: kMuted)),
              ),
            ])
          else
            Text(
              ar
                  ? 'الرمز ينتهي بعد ${_countdown()}'
                  : 'Code expires in ${_countdown()}',
              textAlign: TextAlign.center,
              style: TextStyle(
                  color: left.inSeconds < 60 ? kError : kMuted,
                  fontWeight: FontWeight.w600),
            ),
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(_error!, style: TextStyle(color: kError)),
          ],
          const SizedBox(height: 16),
          _note(
              Icons.wifi_rounded,
              ar
                  ? 'الموبايل والجهاز ده لازم يكونوا على نفس شبكة الواي فاي اللي واثق فيها.'
                  : 'Your phone and this device must be on the same Wi-Fi network you trust.'),
          // Windows Firewall asks the first time Sahra listens on the
          // network; a "no" there blocks the phone without any error here.
          if (defaultTargetPlatform == TargetPlatform.windows)
            _note(
                Icons.shield_outlined,
                ar
                    ? 'لو Windows سألك تسمح لسهرة على الشبكة، اختار "شبكات خاصة" ودوس سماح، وإلا الموبايل مش هيوصل.'
                    : 'If Windows asks whether to allow Sahra on networks, pick private networks and choose Allow, or your phone won\'t reach it.'),
          _note(
              Icons.timer_outlined,
              ar
                  ? 'الرابط ينتهي بعد ٥ دقايق وبيشتغل مرة واحدة.'
                  : 'The link expires in 5 minutes and works once.'),
          _note(
              Icons.smartphone_rounded,
              ar
                  ? 'امسح الرمز بموبايلك انت بس، وما تبعتش الرابط لحد.'
                  : 'Only scan it with your own phone, and don\'t share the link.'),
          const SizedBox(height: 12),
          Directionality(
            textDirection: TextDirection.ltr,
            child: SelectableText(server.url.toString(),
                textAlign: TextAlign.center,
                style: TextStyle(color: kMuted, fontSize: 12)),
          ),
        ];
    }
  }

  List<Widget> _message(bool ar,
      {required IconData icon, required String title, required String body}) {
    return [
      Icon(icon, size: 56, color: kAccent),
      const SizedBox(height: 12),
      Text(title,
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
      const SizedBox(height: 8),
      Text(body, textAlign: TextAlign.center, style: TextStyle(color: kMuted)),
      const SizedBox(height: 20),
      FilledButton(
        onPressed: _starting ? null : () => unawaited(_start()),
        child: Text(ar ? 'حاول تاني' : 'Try again',
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
      ),
    ];
  }

  Widget _note(IconData icon, String text) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(icon, size: 18, color: kAccent),
        const SizedBox(width: 10),
        Expanded(
            child: Text(text, style: TextStyle(color: kMuted, height: 1.45))),
      ]),
    );
  }
}
