import 'package:flutter/material.dart';

import '../../core/strings.dart';
import '../../core/theme.dart';
import '../../data/accounts.dart';
import '../../data/models.dart';
import '../widgets/ui_kit.dart';
import '../../state/app_state.dart';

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

  Future<void> _submit() async {
    final s = S.of(context);
    final edit = widget.edit;
    if (_server.text.trim().isEmpty || _user.text.trim().isEmpty) return;
    if (_pass.text.isEmpty && edit == null) return;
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
        await app.editAccount(renamed, credentials: creds);
        if (mounted && nav.canPop()) nav.pop();
      } else {
        await app.login(
          Account(server: _server.text.trim(), username: _user.text.trim(), password: _pass.text),
          name: _name.text,
        );
        // Adding switches to the new playlist, which already closes this route.
        if (mounted && nav.canPop()) nav.pop();
      }
    } catch (e) {
      if (mounted) setState(() => _error = '${s.loginFailed}\n$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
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
                        width: 72,
                        height: 72,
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
                        style: TextStyle(fontSize: 36, fontWeight: FontWeight.w900)),
                    SizedBox(height: 28),
                    Text(
                        widget.edit != null
                            ? (s.ar ? 'تعديل القائمة' : 'Edit playlist')
                            : widget.addMode
                                ? (s.ar ? 'إضافة قائمة جديدة' : 'Add a playlist')
                                : s.loginTitle,
                        style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
                    SizedBox(height: 4),
                    Text(s.loginSubtitle, style: TextStyle(color: kMuted)),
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
                        prefixIcon: Icon(Icons.person_outline),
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
                        prefixIcon: Icon(Icons.lock_outline),
                        suffixIcon: IconButton(
                          icon: Icon(_obscure ? Icons.visibility_off : Icons.visibility),
                          onPressed: () => setState(() => _obscure = !_obscure),
                        ),
                      ),
                    ),
                    if (_error != null) ...[
                      SizedBox(height: 12),
                      Text(_error!, style: TextStyle(color: Color(0xFFFF7A7A))),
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
                              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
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
