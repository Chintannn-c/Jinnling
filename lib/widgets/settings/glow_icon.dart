import 'package:flutter/material.dart';
import '../../theme/app_palette.dart';

/// Clean icon badge using [AppPalette] surfaces and accents without neon glow.
class GlowIcon extends StatelessWidget {
  final IconData icon;
  final Color? color;
  final double size;
  final bool isActive;

  const GlowIcon({
    super.key,
    required this.icon,
    this.color,
    this.size = 20,
    this.isActive = false,
  });

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final resolvedColor = color ?? (isActive ? palette.accent : palette.muted);

    return Container(
      width: size + 16,
      height: size + 16,
      decoration: BoxDecoration(
        color: isActive ? palette.accentSoft : palette.chipSurface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: isActive
              ? palette.accent.withValues(alpha: 0.35)
              : palette.border,
          width: 1,
        ),
      ),
      alignment: Alignment.center,
      child: Icon(
        icon,
        color: isActive ? palette.accent : resolvedColor,
        size: size,
      ),
    );
  }
}
