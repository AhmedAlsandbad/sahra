import 'package:flutter/widgets.dart';

/// Direction of the first strong (letter) character in [text], or null if
/// it has none (digits / symbols only).
///
/// Plain code-unit range checks (this runs per title/programme in build):
/// RTL = Hebrew/Arabic blocks U+0590–U+08FF plus presentation forms
/// U+FB1D–U+FDFF and U+FE70–U+FEFF; LTR = Latin U+0041–U+005A/U+0061–U+007A
/// and U+00C0–U+024F, Greek U+0370–U+03FF, Cyrillic U+0400–U+04FF.
/// Surrogate halves fall in none of these ranges, so astral characters are
/// skipped exactly as with the old per-rune regex.
TextDirection? contentDirection(String text) {
  for (final c in text.codeUnits) {
    if ((c >= 0x0590 && c <= 0x08FF) ||
        (c >= 0xFB1D && c <= 0xFDFF) ||
        (c >= 0xFE70 && c <= 0xFEFF)) {
      return TextDirection.rtl;
    }
    if ((c >= 0x41 && c <= 0x5A) ||
        (c >= 0x61 && c <= 0x7A) ||
        (c >= 0x00C0 && c <= 0x024F) ||
        (c >= 0x0370 && c <= 0x03FF) ||
        (c >= 0x0400 && c <= 0x04FF)) {
      return TextDirection.ltr;
    }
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
