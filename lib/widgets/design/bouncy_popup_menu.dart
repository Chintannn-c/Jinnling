import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../theme/app_palette.dart';
import '../../theme/motion.dart';

/// Smooth bouncy spring entrance for any floating overlay menu (e.g. `OverlayPortal`).
class BouncyPopoverTransition extends StatelessWidget {
  const BouncyPopoverTransition({
    super.key,
    required this.child,
    this.alignment = Alignment.bottomLeft,
    this.slideOffset = const Offset(0, 0.08),
    this.duration = AppMotion.bouncy,
  });

  final Widget child;
  final Alignment alignment;
  final Offset slideOffset;
  final Duration duration;

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.disableAnimationsOf(context)) return child;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0.0, end: 1.0),
      duration: duration,
      curve: AppMotion.bounce,
      child: child,
      builder: (_, value, built) {
        final opacity = value.clamp(0.0, 1.0);
        final scale = 0.84 + 0.16 * value;
        return Opacity(
          opacity: opacity,
          child: Transform.translate(
            offset: Offset(
              slideOffset.dx * (1 - value) * 100,
              slideOffset.dy * (1 - value) * 100,
            ),
            child: Transform.scale(
              scale: scale,
              alignment: alignment,
              child: built,
            ),
          ),
        );
      },
    );
  }
}

class BouncyMenuItem<T> {
  const BouncyMenuItem({
    required this.value,
    required this.label,
    this.icon,
    this.leading,
    this.selected = false,
    this.enabled = true,
    this.destructive = false,
    this.mono = false,
  });

  final T value;
  final String label;
  final IconData? icon;
  final Widget? leading;
  final bool selected;
  final bool enabled;
  final bool destructive;
  final bool mono;
}

/// Reusable bouncy anchored popup menu replacing `PopupMenuButton<T>`.
class BouncyPopupMenu<T> extends StatefulWidget {
  const BouncyPopupMenu({
    super.key,
    required this.items,
    required this.onSelected,
    this.builder,
    this.icon,
    this.tooltip,
    this.enabled = true,
    this.openAbove = false,
    this.minWidth = 172,
    this.maxWidth = 280,
    this.alignEnd = false,
    this.borderRadius = 14,
  });

  final List<BouncyMenuItem<T>> items;
  final ValueChanged<T> onSelected;
  final Widget Function(BuildContext context, bool isOpen)? builder;
  final Widget? icon;
  final String? tooltip;
  final bool enabled;
  final bool openAbove;
  final double minWidth;
  final double maxWidth;
  final bool alignEnd;
  final double borderRadius;

  @override
  State<BouncyPopupMenu<T>> createState() => _BouncyPopupMenuState<T>();
}

class _BouncyPopupMenuState<T> extends State<BouncyPopupMenu<T>> {
  final GlobalKey _triggerKey = GlobalKey();
  bool _open = false;
  bool _pressed = false;

  Future<void> _showMenu() async {
    if (!widget.enabled || _open || widget.items.isEmpty) return;
    final box = _triggerKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null) return;
    final pos = box.localToGlobal(Offset.zero);
    final size = box.size;
    final screen = MediaQuery.sizeOf(context);
    final disableAnim = MediaQuery.disableAnimationsOf(context);
    final palette = AppPalette.of(context);

    final estimatedWidth = widget.minWidth.clamp(120.0, screen.width - 24);
    final double left = widget.alignEnd
        ? (pos.dx + size.width - estimatedWidth).clamp(12.0, screen.width - estimatedWidth - 12)
        : pos.dx.clamp(12.0, (screen.width - estimatedWidth - 12).clamp(12.0, screen.width));
    final double? top = widget.openAbove ? null : pos.dy + size.height + 6;
    final double? bottom = widget.openAbove ? screen.height - pos.dy + 6 : null;
    final Alignment scaleOrigin = widget.openAbove
        ? (widget.alignEnd ? Alignment.bottomRight : Alignment.bottomLeft)
        : (widget.alignEnd ? Alignment.topRight : Alignment.topLeft);

    setState(() => _open = true);
    HapticFeedback.selectionClick();
    final picked = await showGeneralDialog<T>(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'Dismiss menu',
      barrierColor: Colors.transparent,
      transitionDuration: AppMotion.duration(context, AppMotion.bouncy),
      pageBuilder: (ctx, _, _) => Stack(
        children: [
          Positioned(
            left: left,
            top: top,
            bottom: bottom,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                minWidth: widget.minWidth,
                maxWidth: (screen.width - left - 12).clamp(widget.minWidth, widget.maxWidth),
              ),
              child: Material(
                color: palette.surface,
                elevation: 10,
                shadowColor: Colors.black.withValues(alpha: palette.isDark ? 0.45 : 0.14),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(widget.borderRadius),
                  side: BorderSide(color: palette.border),
                ),
                clipBehavior: Clip.antiAlias,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (int i = 0; i < widget.items.length; i++)
                        _buildRow(ctx, palette, widget.items[i], i, disableAnim),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
      transitionBuilder: (_, anim, _, child) {
        if (disableAnim) return child;
        final slideIn = Tween<Offset>(
          begin: Offset(0, widget.openAbove ? 0.06 : -0.06),
          end: Offset.zero,
        ).chain(CurveTween(curve: AppMotion.bounce));
        final slideOut = Tween<Offset>(
          begin: Offset.zero,
          end: Offset(0, widget.openAbove ? 0.06 : -0.06),
        ).chain(CurveTween(curve: AppMotion.exit));
        final scaleIn = Tween<double>(begin: 0.84, end: 1.0)
            .chain(CurveTween(curve: AppMotion.bounce));
        final scaleOut = Tween<double>(begin: 1.0, end: 0.88)
            .chain(CurveTween(curve: AppMotion.exit));
        final fadeIn = Tween<double>(begin: 0.0, end: 1.0)
            .chain(CurveTween(curve: const Interval(0.0, 0.7, curve: AppMotion.gentle)));
        final fadeOut = Tween<double>(begin: 1.0, end: 0.0)
            .chain(CurveTween(curve: AppMotion.exit));
        return DualTransitionBuilder(
          animation: anim,
          forwardBuilder: (_, a, c) => FadeTransition(
            opacity: fadeIn.animate(a),
            child: SlideTransition(
              position: slideIn.animate(a),
              child: ScaleTransition(
                scale: scaleIn.animate(a),
                alignment: scaleOrigin,
                child: c,
              ),
            ),
          ),
          reverseBuilder: (_, a, c) => FadeTransition(
            opacity: fadeOut.animate(a),
            child: SlideTransition(
              position: slideOut.animate(a),
              child: ScaleTransition(
                scale: scaleOut.animate(a),
                alignment: scaleOrigin,
                child: c,
              ),
            ),
          ),
          child: child,
        );
      },
    );
    if (!mounted) return;
    setState(() => _open = false);
    if (picked != null) {
      HapticFeedback.selectionClick();
      widget.onSelected(picked);
    }
  }

  Widget _buildRow(
    BuildContext ctx,
    AppPalette palette,
    BouncyMenuItem<T> item,
    int index,
    bool disableAnim,
  ) {
    final fg = !item.enabled
        ? palette.muted
        : (item.destructive ? palette.danger : palette.text);
    final showChecks = widget.items.any((e) => e.selected);
    final row = InkWell(
      onTap: item.enabled ? () => Navigator.of(ctx).pop(item.value) : null,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (item.leading != null) ...[
              item.leading!,
              const SizedBox(width: 10),
            ] else if (item.icon != null) ...[
              Icon(
                item.icon,
                size: 17,
                color: item.destructive
                    ? palette.danger
                    : (item.selected ? palette.accent : palette.muted),
              ),
              const SizedBox(width: 10),
            ],
            Expanded(
              child: Text(
                item.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: item.mono
                    ? GoogleFonts.jetBrainsMono(
                        fontSize: 12.5,
                        fontWeight:
                            item.selected ? FontWeight.w600 : FontWeight.w400,
                        color: fg,
                      )
                    : GoogleFonts.inter(
                        fontSize: 13.5,
                        fontWeight:
                            item.selected ? FontWeight.w600 : FontWeight.w500,
                        color: fg,
                      ),
              ),
            ),
            if (showChecks) ...[
              const SizedBox(width: 10),
              Icon(
                Icons.check_rounded,
                size: 16,
                color: item.selected ? palette.accent : Colors.transparent,
              ),
            ],
          ],
        ),
      ),
    );
    return row;
  }

  @override
  Widget build(BuildContext context) {
    final triggerContent = widget.builder != null
        ? widget.builder!(context, _open)
        : Padding(
            padding: const EdgeInsets.all(6),
            child: widget.icon ?? const Icon(Icons.more_horiz_rounded, size: 18),
          );

    Widget trigger = GestureDetector(
      key: _triggerKey,
      behavior: HitTestBehavior.opaque,
      onTapDown: widget.enabled ? (_) => setState(() => _pressed = true) : null,
      onTapUp: widget.enabled ? (_) => setState(() => _pressed = false) : null,
      onTapCancel: () {
        if (_pressed) setState(() => _pressed = false);
      },
      onTap: _showMenu,
      child: AnimatedScale(
        scale: _pressed ? 0.94 : 1.0,
        duration: AppMotion.duration(context, AppMotion.press),
        curve: AppMotion.standard,
        child: triggerContent,
      ),
    );

    if (widget.tooltip != null && widget.tooltip!.isNotEmpty) {
      trigger = Tooltip(message: widget.tooltip!, child: trigger);
    }
    return trigger;
  }
}
