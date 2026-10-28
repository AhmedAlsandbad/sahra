import 'package:flutter/material.dart';

import '../../core/theme.dart';

/// Sidebar folder row: rounded, with an accent bar on the active item and the
/// item count in a small pill.
class FolderTile extends StatefulWidget {
  final String label;
  final IconData icon;
  final int? count;
  final bool active;
  final VoidCallback onTap;

  const FolderTile({
    super.key,
    required this.label,
    required this.icon,
    required this.active,
    required this.onTap,
    this.count,
  });

  @override
  State<FolderTile> createState() => _FolderTileState();
}

class _FolderTileState extends State<FolderTile> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final a = widget.active;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: InkWell(
          // No ink: avoids repainting the page layer on every hover.
          splashFactory: NoSplash.splashFactory,
          hoverColor: Colors.transparent,
          highlightColor: Colors.transparent,
          focusColor: Colors.transparent,
          borderRadius: BorderRadius.circular(12),
          onFocusChange: (focused) => setState(() => _hover = focused),
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            padding: const EdgeInsetsDirectional.fromSTEB(0, 10, 12, 10),
            decoration: BoxDecoration(
              color: a
                  ? kAccent.withValues(alpha: 0.14)
                  : (_hover ? Colors.white.withValues(alpha: 0.05) : Colors.transparent),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Row(children: [
              AnimatedContainer(
                duration: const Duration(milliseconds: 160),
                width: 4,
                height: 22,
                margin: const EdgeInsetsDirectional.only(end: 10),
                decoration: BoxDecoration(
                  color: a ? kAccent : Colors.transparent,
                  borderRadius: const BorderRadiusDirectional.horizontal(end: Radius.circular(4))
                      .resolve(Directionality.of(context)),
                ),
              ),
              Container(
                width: 30,
                height: 30,
                decoration: BoxDecoration(
                  color: a ? kAccent : kSurface2,
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Icon(widget.icon, size: 17, color: a ? kOnAccent : kMuted),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(widget.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14,
                      color: a || _hover ? Colors.white : const Color(0xCCFFFFFF),
                      fontWeight: a ? FontWeight.w800 : FontWeight.w600,
                    )),
              ),
              if (widget.count != null)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(
                    color: a ? kAccent.withValues(alpha: 0.25) : kSurface2,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text('${widget.count}',
                      style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: a ? Colors.white : kMuted)),
                ),
            ]),
          ),
        ),
      ),
    );
  }
}

/// Rounded glassy panel that hosts the folder list.
class SidePanel extends StatelessWidget {
  final Widget child;
  const SidePanel({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsetsDirectional.fromSTEB(16, 8, 8, 16),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [kSurface2.withValues(alpha: 0.96), kSurface.withValues(alpha: 0.88)],
        ),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: kStroke.withValues(alpha: 0.8)),
      ),
      clipBehavior: Clip.antiAlias,
      child: child,
    );
  }
}
