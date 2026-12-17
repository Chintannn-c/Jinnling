import 'package:flutter/material.dart';
import '../../theme/app_palette.dart';
import '../design/app_primitives.dart';

/// Calm card surface aligned with [AppPalette] (replaces legacy blur/glow card).
class GlassCard extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry? padding;
  final EdgeInsetsGeometry? margin;
  final double borderRadius;
  final double blur;
  final Color? glowColor;
  final double glowIntensity;
  final bool showBorder;
  final VoidCallback? onTap;

  const GlassCard({
    super.key,
    required this.child,
    this.padding,
    this.margin,
    this.borderRadius = 16,
    this.blur = 0,
    this.glowColor,
    this.glowIntensity = 0,
    this.showBorder = true,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return AppCard(
      padding: padding ?? const EdgeInsets.all(16),
      margin: margin,
      radius: borderRadius,
      onTap: onTap,
      borderColor: showBorder ? palette.border : Colors.transparent,
      child: child,
    );
  }
}
