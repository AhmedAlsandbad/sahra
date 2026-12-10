import 'package:flutter/widgets.dart';

final _rtl = RegExp(r'[֐-ࣿיִ-﷿ﹰ-﻿]');
final _ltr = RegExp(r'[A-Za-zÀ-ɏͰ-ϿЀ-ӿ]');

/// Direction of the first strong (letter) character in [text], or null if
/// it has none (digits / symbols only).
TextDirection? contentDirection(String text) {
  for (final r in text.runes) {
    final ch = String.fromCharCode(r);
    if (_rtl.hasMatch(ch)) return TextDirection.rtl;
    if (_ltr.hasMatch(ch)) return TextDirection.ltr;
  }
  return null;
}

/// Text from the provider or TMDB (titles, plots, programme names), whose
/// language may differ from the UI's. It is laid out in its own direction
/// (so punctuation and "…" land on the right side) but aligned to the
/// surrounding layout's start edge.
class BidiText extends StatelessWidget {
  final String text;
  final TextStyle? style;
  final int? maxLines;
  final TextOverflow? overflow;
  final TextAlign? textAlign;

  const BidiText(this.text, {super.key, this.style, this.maxLines, this.overflow, this.textAlign});

  @override
  Widget build(BuildContext context) {
    final ambient = Directionality.of(context);
    return Text(
      text,
      style: style,
      maxLines: maxLines,
      overflow: overflow,
      textDirection: contentDirection(text) ?? ambient,
      textAlign: textAlign ?? (ambient == TextDirection.rtl ? TextAlign.right : TextAlign.left),
    );
  }
}
