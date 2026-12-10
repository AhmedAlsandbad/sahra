import 'package:flutter/material.dart';

import '../../core/theme.dart';

/// Small, non-blocking "Reconnecting… (n)" indicator for live streams, with
/// an optional "Retry now" button.
class ReconnectChip extends StatelessWidget {
  final int attempt;
  final bool ar;
  final VoidCallback? onRetry;
  const ReconnectChip({super.key, required this.attempt, required this.ar, this.onRetry});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: kSurface.withValues(alpha: 0.88),
      borderRadius: BorderRadius.circular(22),
      child: Padding(
        padding: EdgeInsetsDirectional.fromSTEB(16, 8, onRetry == null ? 18 : 8, 8),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(strokeWidth: 2.2, color: kAccent),
          ),
          const SizedBox(width: 10),
          Flexible(
            child: Text(
              ar ? 'بنعيد الاتصال… ($attempt)' : 'Reconnecting… ($attempt)',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
            ),
          ),
          if (onRetry != null) ...[
            const SizedBox(width: 6),
            TextButton(onPressed: onRetry, child: Text(ar ? 'حاول تاني' : 'Retry now')),
          ],
        ]),
      ),
    );
  }
}
