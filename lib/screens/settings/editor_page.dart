import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';
import '../../providers/settings_provider.dart';
import '../../theme/app_palette.dart';
import '../../widgets/design/app_primitives.dart';
import '../../widgets/settings/settings_slider.dart';
import '../../widgets/settings/settings_toggle.dart';

class EditorPage extends StatelessWidget {
  const EditorPage({super.key});

  static const _fonts = [
    'JetBrains Mono',
    'Fira Code',
    'Cascadia Code',
    'SF Mono',
    'Source Code Pro',
  ];

  static const _codePreview = '''void main() {
  final genie = CodeGenie();
  genie.initialize();

  for (var i = 0; i < 3; i++) {
    genie.generate(prompt: i);
  }
}''';

  TextStyle _previewStyle(String fontName, double fontSize, Color color) {
    try {
      return GoogleFonts.getFont(
        fontName,
        fontSize: fontSize,
        height: 1.6,
        color: color,
      );
    } catch (_) {
      return GoogleFonts.jetBrainsMono(
        fontSize: fontSize,
        height: 1.6,
        color: color,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final sp = context.watch<SettingsProvider>();
    final fontIndex = sp.selectedFont.clamp(0, _fonts.length - 1);

    return AppScaffold(
      title: 'Code Editor',
      maxWidth: 760,
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
        children: [
          AppCard(
            padding: EdgeInsets.zero,
            radius: 12,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  decoration: BoxDecoration(
                    color: palette.chipSurface,
                    borderRadius:
                        const BorderRadius.vertical(top: Radius.circular(12)),
                    border: Border(
                      bottom: BorderSide(color: palette.border),
                    ),
                  ),
                  child: Row(
                    children: [
                      Text(
                        'main.dart',
                        style: GoogleFonts.jetBrainsMono(
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                          color: palette.muted,
                        ),
                      ),
                      const Spacer(),
                      Text(
                        _fonts[fontIndex],
                        style: GoogleFonts.inter(
                          fontSize: 11,
                          fontWeight: FontWeight.w500,
                          color: palette.accent,
                        ),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(
                    _codePreview,
                    style: _previewStyle(
                      _fonts[fontIndex],
                      sp.fontSize,
                      palette.text,
                    ),
                  ),
                ),
              ],
            ),
          ),

          const AppSectionLabel('Font family'),
          SizedBox(
            height: 40,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: _fonts.length,
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemBuilder: (context, index) {
                final active = fontIndex == index;
                return InkWell(
                  onTap: () => sp.updateEditorSettings(selectedFont: index),
                  borderRadius: BorderRadius.circular(12),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: active ? palette.accentSoft : palette.surface,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: active ? palette.accent : palette.border,
                      ),
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      _fonts[index],
                      style: GoogleFonts.jetBrainsMono(
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                        color: active ? palette.accent : palette.muted,
                      ),
                    ),
                  ),
                );
              },
            ),
          ),

          const AppSectionLabel('Controls'),
          SettingsSlider(
            label: 'Font size',
            icon: Icons.format_size_rounded,
            value: sp.fontSize,
            min: 10,
            max: 24,
            divisions: 14,
            onChanged: (v) => sp.updateEditorSettings(fontSize: v),
            valueLabel: (v) => '${v.toInt()}px',
            accentColor: palette.accent,
          ),
          SettingsSlider(
            label: 'Tab size',
            icon: Icons.space_bar_rounded,
            value: sp.tabSize.toDouble(),
            min: 2,
            max: 8,
            divisions: 3,
            onChanged: (v) => sp.updateEditorSettings(tabSize: v.toInt()),
            valueLabel: (v) => '${v.toInt()} spaces',
            accentColor: palette.accent,
          ),
          SettingsToggle(
            label: 'Auto save',
            subtitle: 'Save files automatically',
            icon: Icons.save_outlined,
            value: sp.autoSave,
            onChanged: (v) => sp.updateEditorSettings(autoSave: v),
            accentColor: palette.accent,
          ),
          SettingsToggle(
            label: 'Word wrap',
            subtitle: 'Wrap long lines inside the editor',
            icon: Icons.wrap_text_rounded,
            value: sp.wordWrap,
            onChanged: (v) => sp.updateEditorSettings(wordWrap: v),
            accentColor: palette.accent,
          ),
          SettingsToggle(
            label: 'Minimap',
            subtitle: 'Show code overview strip',
            icon: Icons.map_outlined,
            value: sp.minimap,
            onChanged: (v) => sp.updateEditorSettings(minimap: v),
            accentColor: palette.accent,
          ),
          SettingsToggle(
            label: 'Vim mode',
            subtitle: 'Enable vim keybindings',
            icon: Icons.terminal_rounded,
            value: sp.vimMode,
            onChanged: (v) => sp.updateEditorSettings(vimMode: v),
            accentColor: palette.accent,
          ),
          SettingsToggle(
            label: 'Inline suggestions',
            subtitle: 'AI code completions as you type',
            icon: Icons.auto_fix_high_outlined,
            value: sp.aiSuggestions,
            onChanged: (v) => sp.updateEditorSettings(aiSuggestions: v),
            accentColor: palette.accent,
          ),
          SettingsToggle(
            label: 'Live linting',
            subtitle: 'Real-time analyzer diagnostics',
            icon: Icons.bug_report_outlined,
            value: sp.linting,
            onChanged: (v) => sp.updateEditorSettings(linting: v),
            accentColor: palette.accent,
          ),
          SettingsToggle(
            label: 'Format on save',
            subtitle: 'Run formatter automatically when saving',
            icon: Icons.auto_fix_normal_outlined,
            value: sp.formatOnSave,
            onChanged: (v) => sp.updateEditorSettings(formatOnSave: v),
            accentColor: palette.accent,
          ),
        ],
      ),
    );
  }
}
