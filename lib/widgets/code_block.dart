import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_highlight/flutter_highlight.dart';
import 'package:flutter_highlight/themes/atom-one-dark.dart';
import 'package:flutter_highlight/themes/atom-one-light.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';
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
  Timer? _copiedTimer;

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
    final bgColor = palette.codeSurface;
    final langDisplay =
        widget.language.isNotEmpty ? widget.language.toLowerCase() : 'code';
    final displayCode = widget.code.trimRight();
    final highlightTheme = Map<String, TextStyle>.from(
      widget.isDark ? atomOneDarkTheme : atomOneLightTheme,
    );
    highlightTheme['root'] = TextStyle(
      backgroundColor: Colors.transparent,
      color: palette.text,
    );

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
                Text(
                  langDisplay,
                  style: GoogleFonts.jetBrainsMono(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    color: palette.muted,
                  ),
                ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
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
                              widget.language,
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
                    // Run button (only for supported languages)
                    if ([
                      'python',
                      'javascript',
                      'js',
                      'java',
                    ].contains(widget.language.toLowerCase()))
                      IconButton(
                        onPressed: () {
                          showModalBottomSheet(
                            context: context,
                            isScrollControlled: true,
                            backgroundColor: Colors.transparent,
                            builder: (context) => CodeExecutionPanel(
                              initialCode: widget.code,
                              language: widget.language,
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
          // Lightweight code view: plain text while streaming, highlighted once closed.
          RepaintBoundary(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              child: widget.isStreaming
                  ? Text(
                      displayCode,
                      style: GoogleFonts.jetBrainsMono(
                        fontSize: 13,
                        height: 1.5,
                        color: palette.text,
                      ),
                    )
                  : HighlightView(
                      displayCode,
                      language: _mapLanguage(widget.language),
                      theme: highlightTheme,
                      padding: EdgeInsets.zero,
                      textStyle: GoogleFonts.jetBrainsMono(
                        fontSize: 13,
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
                      chatProvider.critiqueCode(widget.code, widget.language);
                    },
                  ),
                );
              },
            ),
        ],
      ),
    );
  }

  /// Map common language names to highlight.js identifiers.
  String _mapLanguage(String lang) {
    final map = {
      'c++': 'cpp',
      'c#': 'csharp',
      'shell': 'bash',
      'sh': 'bash',
      'js': 'javascript',
      'ts': 'typescript',
      'py': 'python',
      'rb': 'ruby',
    };
    return map[lang.toLowerCase()] ?? lang.toLowerCase();
  }
}
