import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_highlight/flutter_highlight.dart';
import 'package:flutter_highlight/themes/atom-one-dark.dart';
import 'package:flutter_highlight/themes/atom-one-light.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';
import '../config/languages.dart';
import '../providers/chat_provider.dart';
import '../theme/app_palette.dart';
import 'code_execution_panel.dart';
import 'critic_card.dart';

/// Lightweight syntax-highlighted chat code block (Monaco is reserved for editable views).
class CodeBlock extends StatefulWidget {
  final String code;
  final String language;
  final bool isDark;
  final bool isStreaming;

  const CodeBlock({
    super.key,
    required this.code,
    required this.language,
    this.isDark = true,
    this.isStreaming = false,
  });

  @override
  State<CodeBlock> createState() => _CodeBlockState();
}

class _CodeBlockState extends State<CodeBlock> {
  bool _showCritique = false;
  bool _copied = false;
  bool? _wrapOverride;
  String? _languageOverride;
  Timer? _copiedTimer;

  String get _activeLanguage => _languageOverride ?? widget.language;

  @override
  void didUpdateWidget(covariant CodeBlock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.language != widget.language) {
      _languageOverride = null;
    }
  }

  static final Map<int, Map<String, TextStyle>> _themeCache = {};

  static Map<String, TextStyle> _resolveHighlightTheme(bool isDark, Color textColor) {
    final key = (isDark ? 1 : 0) ^ (textColor.toARGB32() << 1);
    return _themeCache.putIfAbsent(key, () {
      final map = Map<String, TextStyle>.from(
        isDark ? atomOneDarkTheme : atomOneLightTheme,
      );
      map['root'] = TextStyle(
        backgroundColor: Colors.transparent,
        color: textColor,
      );
      return map;
    });
  }

  @override
  void dispose() {
    _copiedTimer?.cancel();
    super.dispose();
  }

  void _handleCopy() {
    Clipboard.setData(ClipboardData(text: widget.code));
    _copiedTimer?.cancel();
    setState(() => _copied = true);
    _copiedTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final isNarrow = MediaQuery.sizeOf(context).width < 600;
    final wrapLines = _wrapOverride ?? isNarrow;
    final codeFontSize = isNarrow ? 11.5 : 13.0;
    final codePadding = isNarrow
        ? const EdgeInsets.symmetric(horizontal: 10, vertical: 10)
        : const EdgeInsets.symmetric(horizontal: 14, vertical: 12);
    final bgColor = palette.codeSurface;
    final activeLang = _activeLanguage;
    final langDisplay = AppLanguages.displayName(activeLang);
    final displayCode = widget.code.trimRight();
    final highlightTheme = _resolveHighlightTheme(widget.isDark, palette.text);

    return Container(
      margin: const EdgeInsets.symmetric(vertical: 12),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: palette.border),
      ),
      clipBehavior: Clip.hardEdge,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Header bar with language label and copy button
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            decoration: BoxDecoration(
              color: palette.codeHeaderBg,
              border: Border(bottom: BorderSide(color: palette.border)),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                PopupMenuButton<String>(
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
                            fontWeight: AppLanguages.find(activeLang)?.id == lang.id
                                ? FontWeight.w600
                                : FontWeight.w400,
                            color: AppLanguages.find(activeLang)?.id == lang.id
                                ? palette.accent
                                : palette.text,
                          ),
                        ),
                      ),
                  ],
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        langDisplay,
                        style: GoogleFonts.jetBrainsMono(
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                          color: palette.muted,
                        ),
                      ),
                      Icon(
                        Icons.arrow_drop_down_rounded,
                        size: 16,
                        color: palette.muted,
                      ),
                    ],
                  ),
                ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // Wrap / Horizontal scroll toggle
                    IconButton(
                      onPressed: () => setState(() => _wrapOverride = !wrapLines),
                      icon: Icon(
                        Icons.wrap_text_rounded,
                        size: 16,
                        color: wrapLines ? palette.accent : palette.muted,
                      ),
                      tooltip: wrapLines ? 'Disable word wrap' : 'Fit code to screen',
                      constraints: const BoxConstraints(),
                      padding: const EdgeInsets.all(6),
                    ),
                    // AI Critique button
                    IconButton(
                      onPressed: () {
                        setState(() {
                          _showCritique = !_showCritique;
                        });
                        if (_showCritique) {
                          final chatProvider = context.read<ChatProvider>();
                          if (chatProvider.getCritique(widget.code) == null) {
                            chatProvider.critiqueCode(
                              widget.code,
                              activeLang,
                            );
                          }
                        }
                      },
                      icon: const Icon(Icons.rate_review_outlined, size: 16),
                      tooltip: 'AI Critic Review',
                      constraints: const BoxConstraints(),
                      padding: const EdgeInsets.all(6),
                      color: _showCritique ? palette.accent : palette.muted,
                    ),
                    // Run button (strictly matches backend sandbox support)
                    if (AppLanguages.canExecute(activeLang))
                      IconButton(
                        onPressed: () {
                          showModalBottomSheet(
                            context: context,
                            isScrollControlled: true,
                            backgroundColor: Colors.transparent,
                            builder: (context) => CodeExecutionPanel(
                              initialCode: widget.code,
                              language: activeLang,
                            ),
                          );
                        },
                        icon: const Icon(Icons.play_arrow_rounded, size: 18),
                        tooltip: 'Run Code',
                        constraints: const BoxConstraints(),
                        padding: const EdgeInsets.all(6),
                        color: palette.accent,
                      ),
                    const SizedBox(width: 4),
                    Material(
                      color: Colors.transparent,
                      child: InkWell(
                        borderRadius: BorderRadius.circular(6),
                        onTap: _handleCopy,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                _copied
                                    ? Icons.check_rounded
                                    : Icons.copy_rounded,
                                size: 14,
                                color: _copied ? palette.accent : palette.muted,
                              ),
                              const SizedBox(width: 5),
                              Text(
                                _copied ? 'Copied' : 'Copy',
                                style: GoogleFonts.inter(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w500,
                                  color: _copied ? palette.accent : palette.muted,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          // Lightweight code view: fits narrow screens with word wrap by default;
          // plain text while streaming, highlighted once closed.
          RepaintBoundary(
            child: wrapLines
                ? Padding(
                    padding: codePadding,
                    child: widget.isStreaming
                        ? Text(
                            displayCode,
                            softWrap: true,
                            style: GoogleFonts.jetBrainsMono(
                              fontSize: codeFontSize,
                              height: 1.45,
                              color: palette.text,
                            ),
                          )
                        : HighlightView(
                            displayCode,
                            language: AppLanguages.highlightId(activeLang),
                            theme: highlightTheme,
                            padding: EdgeInsets.zero,
                            textStyle: GoogleFonts.jetBrainsMono(
                              fontSize: codeFontSize,
                              height: 1.45,
                            ),
                          ),
                  )
                : SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    padding: codePadding,
                    child: widget.isStreaming
                        ? Text(
                            displayCode,
                            style: GoogleFonts.jetBrainsMono(
                              fontSize: codeFontSize,
                              height: 1.5,
                              color: palette.text,
                            ),
                          )
                        : HighlightView(
                            displayCode,
                            language: AppLanguages.highlightId(activeLang),
                            theme: highlightTheme,
                            padding: EdgeInsets.zero,
                            textStyle: GoogleFonts.jetBrainsMono(
                              fontSize: codeFontSize,
                              height: 1.5,
                            ),
                          ),
                  ),
          ),
          // Critique Card section
          if (_showCritique)
            Consumer<ChatProvider>(
              builder: (context, chatProvider, child) {
                final critique = chatProvider.getCritique(widget.code);
                final isLoading = chatProvider.isCritiquing(widget.code);
                
                if (critique == null && !isLoading) {
                  return const SizedBox.shrink();
                }
                
                return Padding(
                  padding: const EdgeInsets.only(left: 12, right: 12, bottom: 12),
                  child: CriticCard(
                    critique: critique ?? {},
                    isLoading: isLoading,
                    onReanalyze: () {
                      chatProvider.critiqueCode(widget.code, activeLang);
                    },
                  ),
                );
              },
            ),
        ],
      ),
    );
  }
}
