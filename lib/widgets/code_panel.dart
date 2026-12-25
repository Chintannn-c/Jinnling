import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'code_editor.dart';
import 'code_execution_panel.dart';
import '../config/languages.dart';
import '../providers/chat_provider.dart';
import '../theme/app_palette.dart';
import '../utils/file_download_helper.dart';

class CodePanel extends StatefulWidget {
  final String code;
  final String language;
  final bool isDark;

  const CodePanel({
    super.key,
    required this.code,
    required this.language,
    required this.isDark,
  });

  @override
  State<CodePanel> createState() => _CodePanelState();
}

class _CodePanelState extends State<CodePanel> {
  WebViewController? _webController;
  bool _isPreviewReady = false;
  String? _languageOverride;

  String get _activeLanguage => _languageOverride ?? widget.language;

  @override
  void initState() {
    super.initState();
    _initPreview();
  }

  @override
  void didUpdateWidget(CodePanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.code != widget.code || oldWidget.isDark != widget.isDark) {
      _initPreview();
    }
    if (oldWidget.language != widget.language) {
      _languageOverride = null;
    }
  }

  void _initPreview() {
    if (kIsWeb) return;
    try {
      final hasHTML = widget.code.contains('<html>') ||
          widget.code.contains('<!DOCTYPE html>') ||
          widget.language.toLowerCase() == 'html';

      if (hasHTML && widget.code.trim().isNotEmpty) {
        _webController = WebViewController()
          ..setJavaScriptMode(JavaScriptMode.disabled)
          ..setNavigationDelegate(
            NavigationDelegate(
              onNavigationRequest: (request) {
                final url = request.url;
                if (url == 'about:blank' || url.startsWith('data:')) {
                  return NavigationDecision.navigate;
                }
                return NavigationDecision.prevent;
              },
            ),
          )
          ..setBackgroundColor(widget.isDark ? AppPalette.dark.bg : AppPalette.light.surface)
          ..loadHtmlString(widget.code);
        _isPreviewReady = true;
      } else {
        _isPreviewReady = false;
      }
    } catch (_) {
      _isPreviewReady = false;
    }
  }

  String _getFileExtension(String lang) => AppLanguages.primaryExtension(lang);

  Future<void> _handleDownload(BuildContext context) async {
    try {
      final ext = _getFileExtension(_activeLanguage);
      final fileName = 'genie_export_${DateTime.now().millisecondsSinceEpoch}.$ext';
      if (kIsWeb) {
        final ok = await triggerBrowserDownload(
          Uint8List.fromList(utf8.encode(widget.code)),
          fileName,
          'text/plain;charset=utf-8',
        );
        if (!context.mounted) return;
        if (ok) {
          _showSnackBar(context, 'File download started ($fileName).');
        } else {
          throw Exception('Browser download unavailable.');
        }
      } else {
        // Use system temp + native share sheet so Android/iOS sandboxed FS works.
        final file = File('${Directory.systemTemp.path}${Platform.pathSeparator}$fileName');
        await file.writeAsString(widget.code);
        if (!context.mounted) return;
        await SharePlus.instance.share(
          ShareParams(
            files: [XFile(file.path, name: fileName, mimeType: 'text/plain')],
          ),
        );
      }
    } catch (e) {
      if (!context.mounted) return;
      _showSnackBar(context, 'Save failed: $e', isError: true);
    }
  }

  void _showSnackBar(BuildContext context, String msg, {bool isError = false}) {
    final palette = AppPalette.of(context);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg, style: GoogleFonts.inter(fontWeight: FontWeight.w500)),
        backgroundColor: isError ? palette.danger : palette.surface,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cp = context.watch<ChatProvider>();
    final palette = AppPalette.of(context);

    if (widget.code.isEmpty && !cp.isWebMode) {
      return Container(
        width: 400,
        color: palette.background,
        child: Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(Icons.code_rounded, size: 40, color: palette.muted),
              const SizedBox(height: 12),
              Text(
                'No code generated yet',
                style: GoogleFonts.inter(
                  color: palette.muted,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Container(
      width: 500,
      decoration: BoxDecoration(
        color: palette.surface,
        border: Border(left: BorderSide(color: palette.border)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildHeader(context, palette),
          if (!cp.isWebMode) _buildActionBar(context, cp, palette),
          Expanded(
            child: cp.isWebMode
                ? _buildWebView(context, palette)
                : _buildCodeArea(palette),
          ),
        ],
      ),
    );
  }

  Widget _buildCodeArea(AppPalette palette) {
    return CodeEditor(
      code: widget.code,
      language: _activeLanguage,
      isDark: widget.isDark,
      draftKey: 'code_panel_$_activeLanguage',
    );
  }

  Widget _buildWebView(BuildContext context, AppPalette palette) {
    if (kIsWeb) {
      return Padding(
        padding: const EdgeInsets.all(24),
        child: Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(Icons.web_rounded, size: 40, color: palette.accent),
              const SizedBox(height: 14),
              Text(
                'Web preview',
                style: GoogleFonts.inter(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                  color: palette.text,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'Live preview runs on native devices. Copy or download the HTML to open in a browser.',
                textAlign: TextAlign.center,
                style: GoogleFonts.inter(fontSize: 13, color: palette.muted),
              ),
            ],
          ),
        ),
      );
    }

    if (_isPreviewReady && _webController != null) {
      return WebViewWidget(
        controller: _webController!,
        gestureRecognizers: const {
          Factory<OneSequenceGestureRecognizer>(EagerGestureRecognizer.new),
        },
      );
    }

    return Padding(
      padding: const EdgeInsets.all(20),
      child: Column(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            decoration: BoxDecoration(
              color: palette.chipSurface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: palette.border),
            ),
            child: Row(
              children: [
                Icon(Icons.lock_outline, size: 14, color: palette.accent),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Preview target not connected',
                    style: GoogleFonts.inter(fontSize: 12, color: palette.muted),
                  ),
                ),
                Icon(Icons.refresh_rounded, size: 15, color: palette.muted),
              ],
            ),
          ),
          const SizedBox(height: 24),
          Expanded(
            child: Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Container(
                    width: 64,
                    height: 64,
                    decoration: BoxDecoration(
                      color: palette.chipSurface,
                      shape: BoxShape.circle,
                      border: Border.all(color: palette.border),
                    ),
                    child: Icon(Icons.web_rounded, size: 30, color: palette.accent),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    'HTML preview not loaded',
                    style: GoogleFonts.inter(
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                      color: palette.text,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Generate valid HTML to preview it inside the sandbox.',
                    textAlign: TextAlign.center,
                    style: GoogleFonts.inter(fontSize: 13, color: palette.muted),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHeader(BuildContext context, AppPalette palette) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      color: palette.chipSurface,
      child: Row(
        children: [
          Icon(Icons.terminal_rounded, size: 17, color: palette.muted),
          const SizedBox(width: 8),
          Flexible(
            child: PopupMenuButton<String>(
              tooltip: 'Change language',
              color: palette.surface,
              onSelected: (id) {
                setState(() => _languageOverride = id);
                context.read<ChatProvider>().setLanguage(id);
              },
              itemBuilder: (_) => [
                for (final lang in AppLanguages.all)
                  PopupMenuItem<String>(
                    value: lang.id,
                    height: 36,
                    child: Text(
                      lang.name,
                      style: GoogleFonts.inter(
                        fontSize: 12.5,
                        fontWeight: AppLanguages.find(_activeLanguage)?.id == lang.id
                            ? FontWeight.w600
                            : FontWeight.w400,
                        color: AppLanguages.find(_activeLanguage)?.id == lang.id
                            ? palette.accent
                            : palette.text,
                      ),
                    ),
                  ),
              ],
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(
                      AppLanguages.displayName(_activeLanguage),
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.jetBrainsMono(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: palette.text,
                      ),
                    ),
                  ),
                  Icon(Icons.arrow_drop_down_rounded, size: 16, color: palette.muted),
                ],
              ),
            ),
          ),
          const Spacer(),
          IconButton(
            icon: Icon(Icons.download_rounded, size: 18, color: palette.muted),
            onPressed: () => _handleDownload(context),
            tooltip: 'Download file',
          ),
          IconButton(
            icon: Icon(Icons.copy_rounded, size: 18, color: palette.muted),
            onPressed: () {
              Clipboard.setData(ClipboardData(text: widget.code));
              _showSnackBar(context, 'Code copied to clipboard.');
            },
            tooltip: 'Copy code',
          ),
        ],
      ),
    );
  }

  Widget _buildActionBar(
    BuildContext context,
    ChatProvider cp,
    AppPalette palette,
  ) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: palette.surface,
        border: Border(bottom: BorderSide(color: palette.border)),
      ),
      child: Row(
        children: [
          if (AppLanguages.canExecute(_activeLanguage)) ...[
            _buildActionChip(
              palette: palette,
              label: 'Run',
              icon: Icons.play_arrow_rounded,
              color: palette.accent,
              onTap: () => _showExecutionPanel(context),
            ),
            const SizedBox(width: 8),
          ],
          _buildActionChip(
            palette: palette,
            label: 'Fix',
            icon: Icons.bug_report_outlined,
            color: palette.danger,
            onTap: () => cp.fixCode(widget.code, _activeLanguage),
          ),
        ],
      ),
    );
  }

  void _showExecutionPanel(BuildContext context) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) =>
          CodeExecutionPanel(initialCode: widget.code, language: _activeLanguage),
    );
  }

  Widget _buildActionChip({
    required AppPalette palette,
    required String label,
    required IconData icon,
    required Color color,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 15, color: color),
            const SizedBox(width: 5),
            Text(
              label,
              style: GoogleFonts.inter(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: color,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
