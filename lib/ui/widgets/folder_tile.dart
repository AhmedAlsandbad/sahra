import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/theme.dart';
import 'mac_icons.dart';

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
                  : (_hover ? kFg.withValues(alpha: 0.05) : Colors.transparent),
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
                child: Icon(macIcon(widget.icon), size: 17, color: a ? kOnAccent : kMuted),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(widget.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14,
                      color: a || _hover ? kText : kText.withValues(alpha: 0.8),
                      fontWeight: a ? FontWeight.w700 : FontWeight.w600,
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
                      style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: a ? kText : kMuted)),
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

/// Full-width grid with the folder list as a slide-in drawer: it opens from
/// the folder button, and hides itself after a pick or a tap outside.
class FolderDrawerLayout extends StatelessWidget {
  final bool open;
  final VoidCallback onClose;
  final Widget panel;
  final Widget child;
  const FolderDrawerLayout({
    super.key,
    required this.open,
    required this.onClose,
    required this.panel,
    required this.child,
  });

  static const _width = 320.0;

  @override
  Widget build(BuildContext context) {
    final drawerWidth = (MediaQuery.sizeOf(context).width * 0.88).clamp(0.0, _width);
    return CallbackShortcuts(
      bindings: {if (open) const SingleActivator(LogicalKeyboardKey.escape): onClose},
      child: Stack(children: [
        Positioned.fill(child: child),
        Positioned.fill(
          child: IgnorePointer(
            ignoring: !open,
            child: AnimatedOpacity(
              opacity: open ? 1 : 0,
              duration: const Duration(milliseconds: 200),
              child: GestureDetector(
                onTap: onClose,
                child: const ColoredBox(color: Color(0x8C000000)),
              ),
            ),
          ),
        ),
        AnimatedPositionedDirectional(
          duration: const Duration(milliseconds: 240),
          curve: Curves.easeOutCubic,
          top: 0,
          bottom: 0,
          start: open ? 0 : -drawerWidth - 20,
          width: drawerWidth,
          // Closed means closed: off-screen alone still left the panel
          // tappable at the edge, in the semantics tree for screen
          // readers, and reachable by Tab.
          child: IgnorePointer(
            ignoring: !open,
            child: ExcludeSemantics(
              excluding: !open,
              child: ExcludeFocus(
                excluding: !open,
                child: RepaintBoundary(child: Focus(autofocus: open, child: panel)),
              ),
            ),
          ),
        ),
      ]),
    );
  }
}

/// Header button that shows the current folder and opens the drawer.
class FolderButton extends StatelessWidget {
  final String label;
  final VoidCallback onTap;
  const FolderButton({super.key, required this.label, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsetsDirectional.fromSTEB(12, 6, 10, 6),
          decoration: BoxDecoration(
            color: kSurface2.withValues(alpha: 0.75),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: kStroke),
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.grid_view_rounded, size: 20, color: kAccent),
            const SizedBox(width: 10),
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: (MediaQuery.sizeOf(context).width - 130).clamp(80.0, 360.0)),
              child: Text(label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
            ),
            const SizedBox(width: 6),
            Icon(Icons.keyboard_arrow_down_rounded, size: 26, color: kMuted),
          ]),
        ),
      ),
    );
  }
}
