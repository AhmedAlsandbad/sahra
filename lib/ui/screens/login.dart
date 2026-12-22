import 'package:flutter/material.dart';

import '../../core/login_input.dart';
import '../../core/strings.dart';
import '../../core/theme.dart';
import '../../data/accounts.dart';
import '../../data/models.dart';
import '../widgets/ui_kit.dart';
import '../../state/app_state.dart';
import 'qr_login.dart';

/// Sign-in for the first playlist, and the "Add playlist" / "Edit
/// playlist" form (pushed as a route) once one exists.
class LoginScreen extends StatefulWidget {
  /// Pushed from settings / the switcher: show a back button.
  final bool addMode;

  /// Edit an existing playlist (leave the password empty to keep it).
  final AccountInfo? edit;

  LoginScreen({super.key, this.addMode = false, this.edit});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _server = TextEditingController();
  final _user = TextEditingController();
  final _pass = TextEditingController();
  late final _name = TextEditingController(text: widget.edit?.name ?? '');
  bool _busy = false;
  bool _obscure = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    final e = widget.edit;
    if (e != null) {
      _server.text = e.server;
      _user.text = e.username;
    }
  }

  @override
  void dispose() {
    _name.dispose();
    _server.dispose();
    _user.dispose();
    _pass.dispose();
    super.dispose();
  }

  Future<void> _submit({bool allowUnsaved = false}) async {
    final s = S.of(context);
    final edit = widget.edit;
    // A pasted get.php link fills username/password by itself.
    final parsed = parseLoginInput(_server.text, _user.text, _pass.text);
    if (parsed.extracted) {
      _server.text = parsed.server;
      _user.text = parsed.username;
      _pass.text = parsed.password;
    }
    final serverError = validateServer(parsed.server, ar: s.ar);
    if (serverError != null) {
      setState(() => _error = serverError);
      return;
    }
    if (parsed.username.isEmpty) {
      setState(() => _error = s.ar ? 'اكتب اسم المستخدم.' : 'Enter the username.');
      return;
    }
    if (parsed.password.isEmpty && edit == null) {
      setState(() => _error = s.ar ? 'اكتب كلمة المرور.' : 'Enter the password.');
      return;
    }
    // Same server + username already saved: say so instead of a mystery
    // duplicate; continuing updates its password and switches to it.
    if (edit == null && !allowUnsaved) {
      final existing = AppState.instance.accounts.find(parsed.server, parsed.username);
      if (existing != null && await _askDuplicate(existing.name) != true) return;
      if (!mounted) return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final app = AppState.instance;
    final nav = Navigator.of(context);
    try {
      if (edit != null) {
        final renamed = edit.copyWith(name: _name.text.trim().isEmpty ? edit.name : _name.text.trim());
        final changed = _server.text.trim() != edit.server || _user.text.trim() != edit.username || _pass.text.isNotEmpty;
        Account? creds;
        if (changed) {
          final old = await app.accounts.credentials(edit.id);
          creds = Account(
            server: _server.text.trim(),
            username: _user.text.trim(),
            password: _pass.text.isNotEmpty ? _pass.text : (old?.password ?? ''),
          );
        }
        await app.editAccount(renamed, credentials: creds, allowUnsaved: allowUnsaved);
        if (mounted && nav.canPop()) nav.pop();
      } else {
        await app.login(
          Account(server: parsed.server, username: parsed.username, password: parsed.password),
          name: _name.text,
          allowUnsaved: allowUnsaved,
        );
        // Adding switches to the new playlist, which already closes this route.
        if (mounted && nav.canPop()) nav.pop();
      }
    } on SecureStoreUnavailable {
      if (!mounted) return;
      setState(() => _busy = false);
      if (await _askContinueUnsaved() == true && mounted) await _submit(allowUnsaved: true);
    } catch (e) {
      if (mounted) setState(() => _error = describeLoginError(e, ar: s.ar));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<bool?> _askDuplicate(String name) {
    final ar = S.of(context).ar;
    return showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: const Icon(Icons.playlist_add_check_rounded),
        title: Text(ar ? 'القائمة دي موجودة أصلًا' : 'This playlist is already saved'),
        content: Text(ar
            ? '«$name» بنفس السيرفر واسم المستخدم موجودة. لو كملت، سهرة هتحدّث كلمة المرور وتنقلك ليها بدل ما تعمل نسخة تانية.'
            : '"$name" with the same server and username already exists. Continuing updates its password and switches to it instead of adding a duplicate.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(ar ? 'إلغاء' : 'Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(ar ? 'حدّث وكمّل' : 'Update and continue')),
        ],
      ),
    );
  }

  /// The secure store refused the password: never fall back to saving it
  /// as plain text. Let the person choose to go on for this run only.
  Future<bool?> _askContinueUnsaved() {
    final ar = S.of(context).ar;
    return showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        key: const Key('secure-store-unavailable'),
        icon: const Icon(Icons.lock_outline_rounded),
        title: Text(ar ? 'مش هقدر أحفظ الباسورد بأمان' : "Can't save the password securely"),
        content: Text(ar
            ? 'التخزين الآمن على الجهاز ده مش شغال، فسهرة مش هتحفظ الباسورد. تقدر تكمل من غير حفظ، وهتكتبه تاني أول ما تفتح سهرة المرة الجاية.'
            : "This device's secure storage isn't working, so Sahra won't save the password. You can go on without saving it and type it again the next time you open Sahra."),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(ar ? 'إلغاء' : 'Cancel')),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(ar ? 'كمّل من غير حفظ' : 'Continue without saving'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final app = AppState.instance;
    final routed = widget.addMode || widget.edit != null;
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: routed ? AppBar(backgroundColor: Colors.transparent, elevation: 0) : null,
      body: Container(
        decoration: BoxDecoration(
          gradient: RadialGradient(
            center: Alignment(0, -0.6),
            radius: 1.2,
            colors: [Palette.current.glow, kBg],
          ),
        ),
        child: Center(
          child: SingleChildScrollView(
            padding: EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: 460),
              child: Glass(
                padding: const EdgeInsets.fromLTRB(28, 32, 28, 20),
                radius: BorderRadius.circular(Radii.xl),
                opacity: 0.6,
                child: AutofillGroup(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Center(
                      child: Container(
                        width: routed ? 48 : 72,
                        height: routed ? 48 : 72,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(20),
                          boxShadow: Elevation.glow(kAccent),
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: Image.asset('assets/sahra_brand.png', fit: BoxFit.cover, cacheWidth: 216),
                      ),
                    ),
                    SizedBox(height: 16),
                    Text(s.appName,
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: routed ? 24 : 36, fontWeight: FontWeight.w700)),
                    SizedBox(height: routed ? 14 : 28),
                    Text(
                        widget.edit != null
                            ? (s.ar ? 'تعديل القائمة' : 'Edit playlist')
                            : widget.addMode
                                ? (s.ar ? 'إضافة قائمة جديدة' : 'Add a playlist')
                                : s.loginTitle,
                        style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
                    SizedBox(height: 4),
                    Text(s.loginSubtitle, style: TextStyle(color: kMuted)),
                    if (widget.edit == null) ...[
                      SizedBox(height: 16),
                      FilledButton.tonalIcon(
                        key: const Key('qr-login-button'),
                        onPressed: _busy
                            ? null
                            : () => Navigator.of(context).push(MaterialPageRoute<void>(
                                builder: (_) => QrLoginScreen(addMode: widget.addMode))),
                        icon: Icon(Icons.qr_code_2_rounded),
                        label: Text(s.ar ? 'الإضافة برمز QR من الموبايل' : 'Add by QR from your phone',
                            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                      ),
                      SizedBox(height: 6),
                      Row(children: [
                        Expanded(child: Divider()),
                        Padding(
                          padding: EdgeInsets.symmetric(horizontal: 10),
                          child: Text(s.ar ? 'أو يدويًا' : 'or manually', style: TextStyle(color: kMuted, fontSize: 12)),
                        ),
                        Expanded(child: Divider()),
                      ]),
                    ],
                    SizedBox(height: 20),
                    if (routed) ...[
                      TextField(
                        controller: _name,
                        decoration: InputDecoration(
                          labelText: s.ar ? 'اسم القائمة (اختياري)' : 'Playlist name (optional)',
                          prefixIcon: Icon(Icons.label_outline_rounded),
                        ),
                      ),
                      SizedBox(height: 12),
                    ],
                    TextField(
                      controller: _server,
                      keyboardType: TextInputType.url,
                      textDirection: TextDirection.ltr,
                      decoration: InputDecoration(
                        labelText: s.server,
                        hintText: 'http://example.com:8080',
                        helperText: s.ar ? 'تقدر تلزق رابط الاشتراك الكامل هنا' : 'You can paste your full subscription link here',
                        prefixIcon: Icon(Icons.dns_outlined),
                      ),
                    ),
                    SizedBox(height: 12),
                    TextField(
                      controller: _user,
                      textDirection: TextDirection.ltr,
                      autofillHints: [AutofillHints.username],
                      decoration: InputDecoration(
                        labelText: s.username,
                        prefixIcon: Icon(Icons.person_outline_rounded),
                      ),
                    ),
                    SizedBox(height: 12),
                    TextField(
                      controller: _pass,
                      obscureText: _obscure,
                      textDirection: TextDirection.ltr,
                      autofillHints: [AutofillHints.password],
                      onSubmitted: (_) => _submit(),
                      decoration: InputDecoration(
                        labelText: s.password,
                        helperText: widget.edit != null
                            ? (s.ar ? 'سيبها فاضية عشان تفضل زي ما هي' : 'Leave empty to keep the current password')
                            : null,
                        prefixIcon: Icon(Icons.lock_outline_rounded),
                        suffixIcon: IconButton(
                          icon: Icon(_obscure ? Icons.visibility_off_rounded : Icons.visibility_rounded),
                          onPressed: () => setState(() => _obscure = !_obscure),
                        ),
                      ),
                    ),
                    if (_error != null) ...[
                      SizedBox(height: 12),
                      Container(
                        padding: EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: kError.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Icon(Icons.error_outline_rounded, color: kError, size: 20),
                          SizedBox(width: 8),
                          Expanded(child: Text(_error!, style: TextStyle(color: kError))),
                        ]),
                      ),
                    ],
                    SizedBox(height: 20),
                    FilledButton(
                      onPressed: _busy ? null : _submit,
                      child: _busy
                          ? SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(strokeWidth: 2.4))
                          : Text(widget.edit != null ? (s.ar ? 'حفظ' : 'Save') : s.connect,
                              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                    ),
                    SizedBox(height: 16),
                    if (!routed)
                    Center(
                      child: TextButton(
                        onPressed: () =>
                            app.setLocale(app.locale.languageCode == 'ar' ? 'en' : 'ar'),
                        child: Text(app.locale.languageCode == 'ar' ? 'English' : 'العربية'),
                      ),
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
}
