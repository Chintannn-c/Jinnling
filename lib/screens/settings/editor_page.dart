import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';
import '../../providers/settings_provider.dart';
import '../../theme/app_palette.dart';
import '../../widgets/code_editor.dart';
import '../../widgets/design/app_primitives.dart';
import '../../widgets/settings/settings_slider.dart';
import '../../widgets/settings/settings_toggle.dart';

class EditorPage extends StatefulWidget {
  const EditorPage({super.key});

  @override
  State<EditorPage> createState() => _EditorPageState();
}

class _EditorPageState extends State<EditorPage> {
  static const _fonts = SettingsProvider.editorFonts;
  static const _previewLanguages = ['dart', 'python', 'javascript', 'json', 'bash'];

  static const _samples = {
    'dart': '''void main() {
  final jinn = Jinnling();
  jinn.initialize();

  for (var i = 0; i < 3; i++) {
    jinn.generate(prompt: i);
  }
}''',
    'python': '''def greet(name: str) -> str:
    return f"Hello, {name}!"

if __name__ == "__main__":
    print(greet("Jinnling"))''',
    'javascript': r'''function greet(name) {
  return `Hello, ${name}!`;
}

console.log(greet('Jinnling'));''',
    'json': '{\n  "name": "jinnling",\n  "version": "1.0.0"\n}',
    'bash': '#!/usr/bin/env bash\necho "Hello from Jinnling"',
  };

  String _previewLang = 'dart';
  String _previewCode = _samples['dart']!;
  final ValueNotifier<({int line, int col})> _cursor =
      ValueNotifier((line: 1, col: 1));

  @override
  void dispose() {
    _cursor.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final sp = context.watch<SettingsProvider>();
    final fontIndex = sp.selectedFont.clamp(0, _fonts.length - 1);
    final lintSupported = CodeEditor.supportsLinting(_previewLang);
    final formatSupported = CodeEditor.supportsFormatting(_previewLang);
    final lintReason = CodeEditor.lintUnsupportedReason(_previewLang);
    final formatReason = CodeEditor.formatUnsupportedReason(_previewLang);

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
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                  decoration: BoxDecoration(
                    color: palette.chipSurface,
                    borderRadius: const BorderRadius.vertical(top: Radius.circular(12)),
                    border: Border(bottom: BorderSide(color: palette.border)),
                  ),
                  child: Row(
                    children: [
                      DropdownButtonHideUnderline(
                        child: DropdownButton<String>(
                          value: _previewLang,
                          isDense: true,
                          dropdownColor: palette.surface,
                          style: GoogleFonts.jetBrainsMono(fontSize: 12, color: palette.text),
                          items: _previewLanguages
                              .map((l) => DropdownMenuItem(value: l, child: Text('preview.$l')))
                              .toList(),
                          onChanged: (next) {
                            if (next == null) return;
                            setState(() {
                              _previewLang = next;
                              _previewCode = _samples[next] ?? '';
                            });
                          },
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: ValueListenableBuilder<({int line, int col})>(
                          valueListenable: _cursor,
                          builder: (context, pos, _) => Text(
                            'Ln ${pos.line}, Col ${pos.col} · ${_fonts[fontIndex]}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.right,
                            style: GoogleFonts.inter(
                              fontSize: 11,
                              fontWeight: FontWeight.w500,
                              color: palette.accent,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                ClipRect(
                  child: CodeEditor(
                    code: _previewCode,
                    language: _previewLang,
                    height: 240,
                    draftKey: 'editor_preview_$_previewLang',
                    onChanged: (v) => _previewCode = v,
                    onCursorChanged: (ln, col) {
                      final cur = _cursor.value;
                      if (ln != cur.line || col != cur.col) {
                        _cursor.value = (line: ln, col: col);
                      }
                    },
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
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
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
            subtitle: 'Save 1s after typing stops, on leave, or when backgrounded',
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
            subtitle: 'Enable monaco-vim keybindings with status bar',
            icon: Icons.terminal_rounded,
            value: sp.vimMode,
            onChanged: (v) => sp.updateEditorSettings(vimMode: v),
            accentColor: palette.accent,
          ),
          SettingsToggle(
            label: 'Inline suggestions',
            subtitle: 'Ghost-text completions from server AI (Tab to accept)',
            icon: Icons.tune_rounded,
            value: sp.aiSuggestions,
            onChanged: (v) => sp.updateEditorSettings(aiSuggestions: v),
            accentColor: palette.accent,
          ),
          Opacity(
            opacity: lintSupported ? 1.0 : 0.55,
            child: IgnorePointer(
              ignoring: !lintSupported,
              child: SettingsToggle(
                label: 'Live linting',
                subtitle: lintSupported
                    ? 'Monaco diagnostics (JS/TS/JSON/HTML/CSS) & backend (Python/Dart)'
                    : lintReason!,
                icon: Icons.bug_report_outlined,
                value: lintSupported && sp.linting,
                onChanged: (v) => sp.updateEditorSettings(linting: v),
                accentColor: palette.accent,
              ),
            ),
          ),
          Opacity(
            opacity: formatSupported ? 1.0 : 0.55,
            child: IgnorePointer(
              ignoring: !formatSupported,
              child: SettingsToggle(
                label: 'Format on save',
                subtitle: formatSupported
                    ? 'Format via Monaco or backend before saving'
                    : formatReason!,
                icon: Icons.code_rounded,
                value: formatSupported && sp.formatOnSave,
                onChanged: (v) => sp.updateEditorSettings(formatOnSave: v),
                accentColor: palette.accent,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
