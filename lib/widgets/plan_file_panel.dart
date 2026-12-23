import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_highlight/flutter_highlight.dart';
import 'package:flutter_highlight/themes/atom-one-dark.dart';
import 'package:flutter_highlight/themes/atom-one-light.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';
import '../models/plan_model.dart';
import '../providers/auth_provider.dart';
import '../providers/planning_provider.dart';
import '../theme/app_palette.dart';
import 'diff_viewer.dart';

/// Right-hand project file browser for Plan & Build sessions.
class PlanFilePanel extends StatefulWidget {
  const PlanFilePanel({super.key});

  @override
  State<PlanFilePanel> createState() => _PlanFilePanelState();
}

class _PlanFilePanelState extends State<PlanFilePanel> {
  bool _showDiff = false;

  String _detectLanguage(String path) {
    final lower = path.toLowerCase();
    if (lower.endsWith('.py')) return 'python';
    if (lower.endsWith('.dart')) return 'dart';
    if (lower.endsWith('.js') || lower.endsWith('.jsx')) return 'javascript';
    if (lower.endsWith('.ts') || lower.endsWith('.tsx')) return 'typescript';
    if (lower.endsWith('.json')) return 'json';
    if (lower.endsWith('.yaml') || lower.endsWith('.yml')) return 'yaml';
    if (lower.endsWith('.html')) return 'xml';
    if (lower.endsWith('.css')) return 'css';
    if (lower.endsWith('.md')) return 'markdown';
    if (lower.endsWith('.sh')) return 'bash';
    return 'plaintext';
  }

  Future<void> _downloadZip(BuildContext context, PlanningProvider pp, String planId) async {
    final token = context.read<AuthProvider>().user?.token;
    final ok = await pp.downloadProjectZip(planId, token: token);
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(ok ? 'Downloaded project ZIP.' : 'ZIP download is supported on web.'),
      ),
    );
  }

  Future<void> _downloadFile(
    BuildContext context,
    PlanningProvider pp,
    String planId,
    String path,
  ) async {
    final token = context.read<AuthProvider>().user?.token;
    final ok = await pp.downloadProjectFile(planId, path, token: token);
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(ok ? 'Downloaded $path.' : 'Use Copy on non-web platforms.'),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pp = context.watch<PlanningProvider>();
    final palette = AppPalette.of(context);
    final plan = pp.currentPlan;
    final files = pp.projectFiles;
    final selected = pp.selectedFile;

    return Container(
      decoration: BoxDecoration(
        color: palette.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: palette.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 8, 8),
            child: Row(
              children: [
                Icon(Icons.folder_outlined, size: 16, color: palette.accent),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Files (${files.length})',
                    style: GoogleFonts.inter(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: palette.text,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (plan != null && files.isNotEmpty)
                  TextButton.icon(
                    onPressed: () => _downloadZip(context, pp, plan.id),
                    icon: Icon(Icons.archive_outlined, size: 14, color: palette.accent),
                    label: Text(
                      'ZIP',
                      style: GoogleFonts.inter(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: palette.accent,
                      ),
                    ),
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                  ),
              ],
            ),
          ),
          Divider(color: palette.border, height: 1),
          if (files.isEmpty)
            Expanded(
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(
                    plan != null && plan.runState.isFinished
                        ? 'No files were generated in this plan.'
                        : 'No files generated yet.\nNothing is written before you press Run.',
                    textAlign: TextAlign.center,
                    style: GoogleFonts.inter(fontSize: 12.5, color: palette.muted),
                  ),
                ),
              ),
            )
          else ...[
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 150),
              child: ListView.builder(
                shrinkWrap: true,
                padding: const EdgeInsets.symmetric(vertical: 4),
                itemCount: files.length,
                itemBuilder: (context, idx) {
                  final f = files[idx];
                  final isSelected = selected?.path == f.path;
                  final isMod = f.badge == 'modified';
                  return InkWell(
                    onTap: () {
                      pp.selectFile(f.path);
                      setState(() => _showDiff = false);
                    },
                    child: Container(
                      color: isSelected
                          ? palette.accent.withValues(alpha: 0.12)
                          : Colors.transparent,
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                      child: Row(
                        children: [
                          Icon(
                            Icons.insert_drive_file_outlined,
                            size: 13.5,
                            color: isSelected ? palette.accent : palette.muted,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              f.path,
                              style: GoogleFonts.jetBrainsMono(
                                fontSize: 11.5,
                                color: isSelected ? palette.text : palette.muted,
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                            decoration: BoxDecoration(
                              color: (isMod ? Colors.amber : palette.accent)
                                  .withValues(alpha: 0.16),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              isMod ? 'mod' : 'new',
                              style: GoogleFonts.inter(
                                fontSize: 10,
                                fontWeight: FontWeight.w600,
                                color: isMod ? Colors.amber : palette.accent,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
            Divider(color: palette.border, height: 1),
            if (selected != null) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 6, 6, 6),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        selected.path,
                        style: GoogleFonts.jetBrainsMono(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: palette.text,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (selected.diff.isNotEmpty)
                      TextButton(
                        onPressed: () => setState(() => _showDiff = !_showDiff),
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          minimumSize: Size.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        child: Text(
                          _showDiff ? 'Code' : 'Diff',
                          style: GoogleFonts.inter(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: palette.accent,
                          ),
                        ),
                      ),
                    IconButton(
                      tooltip: 'Copy file',
                      iconSize: 15,
                      padding: const EdgeInsets.all(4),
                      constraints: const BoxConstraints(minWidth: 26, minHeight: 26),
                      icon: Icon(Icons.copy_rounded, color: palette.muted),
                      onPressed: () async {
                        await Clipboard.setData(ClipboardData(text: selected.content));
                        if (!context.mounted) return;
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(content: Text('Copied ${selected.path}.')),
                        );
                      },
                    ),
                    if (plan != null)
                      IconButton(
                        tooltip: 'Download file',
                        iconSize: 15,
                        padding: const EdgeInsets.all(4),
                        constraints: const BoxConstraints(minWidth: 26, minHeight: 26),
                        icon: Icon(Icons.download_rounded, color: palette.muted),
                        onPressed: () => _downloadFile(context, pp, plan.id, selected.path),
                      ),
                  ],
                ),
              ),
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                  child: _showDiff && selected.diff.isNotEmpty
                      ? DiffViewer(diff: selected.diff, isDark: palette.isDark)
                      : ClipRRect(
                          borderRadius: BorderRadius.circular(10),
                          child: HighlightView(
                            selected.content.isEmpty
                                ? '// Content loading…'
                                : selected.content,
                            language: _detectLanguage(selected.path),
                            theme: palette.isDark ? atomOneDarkTheme : atomOneLightTheme,
                            padding: const EdgeInsets.all(10),
                            textStyle: GoogleFonts.jetBrainsMono(fontSize: 11.5, height: 1.45),
                          ),
                        ),
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }
}
