import 'package:flutter/material.dart';

import '../../core/strings.dart';
import '../../core/theme.dart';

/// "How was it?" 10-star rating for Trakt, shown after finishing a title.
Future<int?> showRatingDialog(BuildContext context, String title) {
  return showDialog<int>(context: context, builder: (_) => _RatingDialog(title: title));
}

class _RatingDialog extends StatefulWidget {
  final String title;
  const _RatingDialog({required this.title});

  @override
  State<_RatingDialog> createState() => _RatingDialogState();
}

class _RatingDialogState extends State<_RatingDialog> {
  int _value = 0;

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    return AlertDialog(
      title: Text(s.ar ? 'إيه رأيك؟' : 'How was it?'),
      content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(widget.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: TypeScale.label.copyWith(color: kMuted)),
        const SizedBox(height: Space.l),
        Directionality(
          textDirection: TextDirection.ltr,
          child: Wrap(spacing: 0, children: [
            for (var i = 1; i <= 10; i++)
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: '$i/10',
                onPressed: () => setState(() => _value = i),
                icon: Icon(i <= _value ? Icons.star_rounded : Icons.star_outline_rounded,
                    color: i <= _value ? kAccent : kMuted),
              ),
          ]),
        ),
        const SizedBox(height: Space.s),
        Text(_value == 0 ? (s.ar ? 'التقييم هيتبعت لـ Trakt' : 'Your rating is sent to Trakt') : '$_value / 10',
            style: TypeScale.caption.copyWith(color: kMuted)),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(s.ar ? 'مش دلوقتي' : 'Not now')),
        FilledButton(
          onPressed: _value == 0 ? null : () => Navigator.pop(context, _value),
          child: Text(s.ar ? 'تقييم' : 'Rate'),
        ),
      ],
    );
  }
}
