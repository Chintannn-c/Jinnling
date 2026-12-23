import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';
import '../../providers/settings_provider.dart';
import '../../providers/theme_provider.dart';
import '../../services/haptic_service.dart';
import '../../theme/app_palette.dart';
import '../../widgets/design/app_primitives.dart';
import '../../widgets/settings/settings_slider.dart';
import '../../widgets/settings/settings_toggle.dart';

class AppearancePage extends StatelessWidget {
  const AppearancePage({super.key});

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final tp = context.watch<ThemeProvider>();
    final sp = context.watch<SettingsProvider>();

    final options = [
      (
        mode: ThemeMode.system,
        label: 'System',
        subtitle: 'Match OS theme',
        icon: Icons.brightness_auto_outlined,
        swatchBg: palette.isDark ? AppPalette.dark.bg : AppPalette.light.bg,
        swatchAccent: palette.accent,
        legacyIndex: 0,
      ),
      (
        mode: ThemeMode.light,
        label: 'Light',
        subtitle: 'Soft lime surface',
        icon: Icons.light_mode_outlined,
        swatchBg: AppPalette.light.bg,
        swatchAccent: AppPalette.light.accent,
        legacyIndex: 4,
      ),
      (
        mode: ThemeMode.dark,
        label: 'Dark',
        subtitle: 'True black OLED',
        icon: Icons.dark_mode_outlined,
        swatchBg: AppPalette.dark.bg,
        swatchAccent: AppPalette.dark.accent,
        legacyIndex: 0,
      ),
    ];

    return AppScaffold(
      title: 'Appearance',
      maxWidth: 760,
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
        children: [
          const AppSectionLabel(
            'Theme mode',
            padding: EdgeInsets.fromLTRB(4, 8, 4, 10),
          ),
          LayoutBuilder(
            builder: (context, constraints) {
              final narrow = constraints.maxWidth < 480;
              final cards = [
                for (final opt in options)
                  _ThemeModeCard(
                    label: opt.label,
                    subtitle: opt.subtitle,
                    icon: opt.icon,
                    swatchBg: opt.swatchBg,
                    swatchAccent: opt.swatchAccent,
                    selected: tp.themeMode == opt.mode,
                    onTap: () {
                      tp.setThemeMode(opt.mode);
                      sp.updateAppearanceSettings(
                        selectedTheme: opt.legacyIndex,
                      );
                    },
                  ),
              ];

              if (narrow) {
                return Column(
                  children: [
                    for (int i = 0; i < cards.length; i++) ...[
                      cards[i],
                      if (i < cards.length - 1) const SizedBox(height: 10),
                    ],
                  ],
                );
              }
              return Row(
                children: [
                  for (int i = 0; i < cards.length; i++) ...[
                    Expanded(child: cards[i]),
                    if (i < cards.length - 1) const SizedBox(width: 10),
                  ],
                ],
              );
            },
          ),

          const AppSectionLabel('Motion & accessibility'),
          SettingsSlider(
            label: 'Animation speed',
            subtitle: 'Adjusts UI transition speed',
            icon: Icons.speed_rounded,
            value: sp.animationSpeed,
            min: 0,
            max: 1,
            divisions: 10,
            onChanged: (v) => sp.updateAppearanceSettings(animationSpeed: v),
            valueLabel: (v) =>
                v <= 0.3 ? 'Slow' : (v >= 0.7 ? 'Fast' : 'Normal'),
            accentColor: palette.accent,
          ),
          SettingsToggle(
            label: 'Reduce motion',
            subtitle: 'Use simple fades instead of slides',
            icon: Icons.accessibility_new_rounded,
            value: sp.reduceMotion,
            onChanged: (v) => sp.updateAppearanceSettings(reduceMotion: v),
            accentColor: palette.accent,
          ),
          if (HapticService.instance.isSupportedPlatform)
            SettingsToggle(
              label: 'Haptic feedback',
              subtitle: 'Subtle vibration while replies stream',
              icon: Icons.vibration_rounded,
              value: sp.hapticsEnabled,
              onChanged: (v) => sp.updateAppearanceSettings(hapticsEnabled: v),
              accentColor: palette.accent,
            ),
        ],
      ),
    );
  }
}

class _ThemeModeCard extends StatelessWidget {
  final String label;
  final String subtitle;
  final IconData icon;
  final Color swatchBg;
  final Color swatchAccent;
  final bool selected;
  final VoidCallback onTap;

  const _ThemeModeCard({
    required this.label,
    required this.subtitle,
    required this.icon,
    required this.swatchBg,
    required this.swatchAccent,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return AppCard(
      onTap: onTap,
      padding: const EdgeInsets.all(14),
      borderColor: selected ? palette.accent : palette.border,
      elevated: selected,
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: swatchBg,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: selected ? swatchAccent : palette.border,
                width: selected ? 1.5 : 1,
              ),
            ),
            child: Icon(icon, size: 18, color: swatchAccent),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: GoogleFonts.inter(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: palette.text,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: GoogleFonts.inter(
                    fontSize: 11,
                    color: palette.muted,
                  ),
                ),
              ],
            ),
          ),
          if (selected)
            Icon(Icons.check_circle_rounded, size: 18, color: palette.accent),
        ],
      ),
    );
  }
}
