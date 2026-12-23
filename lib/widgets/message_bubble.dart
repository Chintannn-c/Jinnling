import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';
import '../models/message.dart';
import '../providers/chat_provider.dart';
import '../services/tts_service.dart';
import '../theme/app_palette.dart';
import '../utils/code_parser.dart';
import 'code_block.dart';
import 'diagram_renderer.dart';
import 'file_preview_renderer.dart';

/// Reading-first chat turn widget: right-aligned subtle bubble for user turns,
/// edge-to-edge Source Serif 4 Markdown for assistant replies.
class MessageBubble extends StatefulWidget {
  final Message message;
  final bool isDark;
  final bool isStreaming;

  const MessageBubble({
    super.key,
    required this.message,
    required this.isDark,
    this.isStreaming = false,
  });

  @override
  State<MessageBubble> createState() => _MessageBubbleState();
}

class _MessageBubbleState extends State<MessageBubble>
    with SingleTickerProviderStateMixin {
  AnimationController? _entranceController;
  Animation<double>? _fadeAnimation;

  bool get _isUser => widget.message.role == 'user';

  @override
  void initState() {
    super.initState();
    if (_isUser) {
      _entranceController = AnimationController(
        vsync: this,
        duration: const Duration(milliseconds: 200),
      );
      _fadeAnimation = CurvedAnimation(
        parent: _entranceController!,
        curve: Curves.easeOutCubic,
      );
      _entranceController!.forward();
    }
  }

  @override
  void dispose() {
    _entranceController?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final disableAnimations = MediaQuery.disableAnimationsOf(context);

    if (_isUser) {
      final bubble = _UserMessageBubble(
        message: widget.message,
        isDark: widget.isDark,
        palette: palette,
      );
      if (disableAnimations || _entranceController == null) {
        return RepaintBoundary(child: bubble);
      }
      return RepaintBoundary(
        child: FadeTransition(
          opacity: _fadeAnimation!,
          child: SlideTransition(
            position: Tween<Offset>(
              begin: const Offset(0, 0.08),
              end: Offset.zero,
            ).animate(_fadeAnimation!),
            child: bubble,
          ),
        ),
      );
    }

    if (widget.isStreaming) {
      final chatProvider = context.read<ChatProvider>();
      return RepaintBoundary(
        child: ValueListenableBuilder<String>(
          valueListenable: chatProvider.streamingText,
          builder: (context, liveText, _) {
            final effectiveContent =
                liveText.isNotEmpty ? liveText : widget.message.content;
            return _AssistantTurn(
              message: widget.message.copyWith(content: effectiveContent),
              isDark: widget.isDark,
              isStreaming: true,
              palette: palette,
            );
          },
        ),
      );
    }

    return RepaintBoundary(
      child: _AssistantTurn(
        message: widget.message,
        isDark: widget.isDark,
        isStreaming: false,
        palette: palette,
      ),
    );
  }
}

class _UserMessageBubble extends StatelessWidget {
  final Message message;
  final bool isDark;
  final AppPalette palette;

  const _UserMessageBubble({
    required this.message,
    required this.isDark,
    required this.palette,
  });

  Future<void> _showEditDialog(BuildContext context) async {
    final cp = context.read<ChatProvider>();
    final msgIdx = cp.messages.indexWhere((m) => m.messageId == message.messageId);
    final hasLaterMessages = msgIdx != -1 &&
        cp.messages.sublist(msgIdx + 1).any((m) => m.role == 'user');

    final ctrl = TextEditingController(text: message.content);
    final updated = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: palette.surface,
        title: Text(
          'Edit message',
          style: GoogleFonts.inter(
            fontSize: 16,
            fontWeight: FontWeight.w600,
            color: palette.text,
          ),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (hasLaterMessages) ...[
              Text(
                'Editing this message will remove its reply and all later messages.',
                style: GoogleFonts.inter(fontSize: 12.5, color: palette.danger),
              ),
              const SizedBox(height: 10),
            ],
            TextField(
              controller: ctrl,
              autofocus: true,
              minLines: 1,
              maxLines: 6,
              style: GoogleFonts.inter(color: palette.text, fontSize: 14),
              decoration: InputDecoration(
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text('Cancel', style: GoogleFonts.inter(color: palette.muted)),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(ctx).pop(ctrl.text.trim()),
            style: ElevatedButton.styleFrom(
              backgroundColor: palette.buttonBg,
              foregroundColor: palette.buttonFg,
            ),
            child: const Text('Save & Regenerate'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (updated != null &&
        updated.isNotEmpty &&
        updated != message.content.trim() &&
        context.mounted) {
      final ok = await context.read<ChatProvider>().editUserMessage(message.messageId, updated);
      if (!ok && context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not update message')),
        );
      }
    }
  }

  Future<void> _confirmUnsend(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: palette.surface,
        title: Text(
          'Unsend message?',
          style: GoogleFonts.inter(
            fontSize: 16,
            fontWeight: FontWeight.w600,
            color: palette.text,
          ),
        ),
        content: Text(
          'This will remove this message, its AI reply, and every later message in the conversation.',
          style: GoogleFonts.inter(fontSize: 13.5, color: palette.muted),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text('Cancel', style: GoogleFonts.inter(color: palette.muted)),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            style: ElevatedButton.styleFrom(
              backgroundColor: palette.danger,
              foregroundColor: Colors.white,
            ),
            child: const Text('Unsend'),
          ),
        ],
      ),
    );
    if (confirmed == true && context.mounted) {
      final ok = await context.read<ChatProvider>().unsendMessage(message.messageId);
      if (!ok && context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not unsend message')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final maxBubbleWidth = constraints.maxWidth * 0.80;
        return Align(
          alignment: Alignment.centerRight,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            mainAxisSize: MainAxisSize.min,
            children: [
              ConstrainedBox(
                constraints: BoxConstraints(maxWidth: maxBubbleWidth),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                  decoration: BoxDecoration(
                    color: palette.userBubble,
                    borderRadius: BorderRadius.circular(18),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (message.fileId != null) ...[
                        FilePreviewRenderer(
                          fileId: message.fileId!,
                          isDark: isDark,
                        ),
                        if (message.content.trim().isNotEmpty)
                          const SizedBox(height: 10),
                      ],
                      if (message.content.trim().isNotEmpty)
                        SelectionArea(
                          child: Text(
                            message.content,
                            style: GoogleFonts.inter(
                              fontSize: 15,
                              height: 1.5,
                              color: palette.text,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 2),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (message.edited) ...[
                    Text(
                      'Edited',
                      style: GoogleFonts.inter(
                        fontSize: 11,
                        fontStyle: FontStyle.italic,
                        color: palette.muted,
                      ),
                    ),
                    const SizedBox(width: 6),
                  ],
                  IconButton(
                    tooltip: 'Copy',
                    icon: Icon(Icons.copy_rounded, size: 15, color: palette.muted),
                    padding: const EdgeInsets.all(6),
                    constraints: const BoxConstraints(),
                    onPressed: () {
                      Clipboard.setData(ClipboardData(text: message.content));
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('Copied to clipboard')),
                      );
                    },
                  ),
                  if (message.content.trim().isNotEmpty)
                    IconButton(
                      tooltip: 'Edit',
                      icon: Icon(Icons.edit_outlined, size: 15, color: palette.muted),
                      padding: const EdgeInsets.all(6),
                      constraints: const BoxConstraints(),
                      onPressed: () => _showEditDialog(context),
                    ),
                  IconButton(
                    tooltip: 'Unsend',
                    icon: Icon(Icons.delete_outline_rounded, size: 15, color: palette.muted),
                    padding: const EdgeInsets.all(6),
                    constraints: const BoxConstraints(),
                    onPressed: () => _confirmUnsend(context),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}

class _AssistantTurn extends StatefulWidget {
  final Message message;
  final bool isDark;
  final bool isStreaming;
  final AppPalette palette;

  const _AssistantTurn({
    required this.message,
    required this.isDark,
    required this.isStreaming,
    required this.palette,
  });

  @override
  State<_AssistantTurn> createState() => _AssistantTurnState();
}

class _AssistantTurnState extends State<_AssistantTurn> {
  String _bufferedText = '';
  final Map<String, Widget> _segmentCache = {};

  @override
  void initState() {
    super.initState();
    _bufferedText = widget.message.content;
  }

  @override
  void didUpdateWidget(covariant _AssistantTurn oldWidget) {
    super.didUpdateWidget(oldWidget);
    // ChatProvider already batches streamingText every 50ms — apply immediately
    // here to avoid double-buffering lag.
    _bufferedText = widget.message.content;
  }

  @override
  void dispose() {
    super.dispose();
  }

  String _purify(String raw) {
    return raw
        .split('\n')
        .where(
          (line) =>
              !line.contains('Model: AI Orchestrator') &&
              !line.startsWith('[Error:'),
        )
        .join('\n')
        .trimRight();
  }

  /// Closes incomplete inline Markdown tokens during streaming so partial bold,
  /// italics, inline code, or links never corrupt rendered paragraphs.
  String _sanitizeInlineMarkdown(String text) {
    var out = text;
    if (out.isEmpty) return out;

    final boldCount = RegExp(r'\*\*').allMatches(out).length;
    if (boldCount.isOdd) {
      out = '$out**';
    }

    final backtickCount =
        RegExp(r'(?<!`)`(?!`)').allMatches(out).length;
    if (backtickCount.isOdd) {
      out = '$out`';
    }

    return out;
  }

  MarkdownStyleSheet _buildStyleSheet(AppPalette palette) {
    final bodyStyle = GoogleFonts.sourceSerif4(
      fontSize: 16,
      height: 1.6,
      color: palette.text,
    );
    final uiMuted = GoogleFonts.inter(
      fontSize: 14,
      height: 1.5,
      color: palette.muted,
    );

    return MarkdownStyleSheet(
      p: bodyStyle,
      pPadding: EdgeInsets.zero,
      blockSpacing: 16,
      h1: GoogleFonts.sourceSerif4(
        fontSize: 24,
        height: 1.35,
        fontWeight: FontWeight.w700,
        color: palette.text,
      ),
      h2: GoogleFonts.sourceSerif4(
        fontSize: 20,
        height: 1.4,
        fontWeight: FontWeight.w700,
        color: palette.text,
      ),
      h3: GoogleFonts.sourceSerif4(
        fontSize: 18,
        height: 1.45,
        fontWeight: FontWeight.w600,
        color: palette.text,
      ),
      h4: GoogleFonts.sourceSerif4(
        fontSize: 16,
        height: 1.5,
        fontWeight: FontWeight.w600,
        color: palette.text,
      ),
      listBullet: bodyStyle,
      strong: bodyStyle.copyWith(fontWeight: FontWeight.w700),
      em: bodyStyle.copyWith(fontStyle: FontStyle.italic),
      a: bodyStyle.copyWith(
        color: palette.accent,
        decoration: TextDecoration.underline,
        decorationColor: palette.accent.withValues(alpha: 0.6),
      ),
      code: GoogleFonts.jetBrainsMono(
        fontSize: 13.5,
        height: 1.45,
        color: palette.text,
        backgroundColor: palette.inlineCodeBg,
      ),
      blockquote: bodyStyle.copyWith(color: palette.muted),
      blockquotePadding: const EdgeInsets.fromLTRB(14, 6, 8, 6),
      blockquoteDecoration: BoxDecoration(
        border: Border(
          left: BorderSide(color: palette.border, width: 3),
        ),
      ),
      tableHead: uiMuted.copyWith(
        fontWeight: FontWeight.w600,
        color: palette.text,
      ),
      tableBody: GoogleFonts.inter(
        fontSize: 14,
        height: 1.45,
        color: palette.text,
      ),
      tableBorder: TableBorder.all(color: palette.border, width: 1),
      tableColumnWidth: const IntrinsicColumnWidth(),
      tableCellsPadding: const EdgeInsets.symmetric(
        horizontal: 12,
        vertical: 8,
      ),
      horizontalRuleDecoration: BoxDecoration(
        border: Border(
          top: BorderSide(color: palette.border, width: 1),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = widget.palette;
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final displayText = _purify(
      widget.isStreaming ? _bufferedText : widget.message.content,
    );
    final isThinking =
        widget.isStreaming && displayText.trim().isEmpty && !widget.message.isError;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (isThinking)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _BrandMark(palette: palette),
                const SizedBox(width: 10),
                ThreePulsingDots(color: palette.muted),
                const SizedBox(width: 10),
                Text(
                  'Thinking',
                  style: GoogleFonts.inter(
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                    color: palette.muted,
                  ),
                ),
              ],
            ),
          )
        else ...[
          Align(
            alignment: Alignment.centerLeft,
            child: _BrandMark(palette: palette),
          ),
          const SizedBox(height: 10),
          widget.isStreaming
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: _buildSegments(
                    context,
                    displayText,
                    palette,
                    disableAnimations,
                  ),
                )
              : SelectionArea(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: _buildSegments(
                      context,
                      displayText,
                      palette,
                      disableAnimations,
                    ),
                  ),
                ),
          if (widget.message.isError && !widget.isStreaming)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(
                  onPressed: () =>
                      context.read<ChatProvider>().retryMessage(widget.message),
                  icon: Icon(
                    Icons.refresh_rounded,
                    size: 16,
                    color: palette.accent,
                  ),
                  label: Text(
                    'Retry',
                    style: GoogleFonts.inter(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: palette.accent,
                    ),
                  ),
                  style: OutlinedButton.styleFrom(
                    side: BorderSide(color: palette.border),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(20),
                    ),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 8,
                    ),
                  ),
                ),
              ),
            ),
          if (!widget.isStreaming && !widget.message.isError && displayText.trim().isNotEmpty)
            _PostStreamActionBar(
              message: widget.message,
              palette: palette,
              disableAnimations: disableAnimations,
            ),
        ],
      ],
    );
  }

  List<Widget> _buildSegments(
    BuildContext context,
    String text,
    AppPalette palette,
    bool disableAnimations,
  ) {
    final segments = CodeParser.parse(text);
    final styleSheet = _buildStyleSheet(palette);
    final widgets = <Widget>[];

    for (int i = 0; i < segments.length; i++) {
      final segment = segments[i];
      final isTrailing = i == segments.length - 1;
      final cacheKey =
          '${widget.message.messageId}_${i}_${segment.isCode}_${segment.isDiagram}_${segment.language}_${segment.content.length}_${widget.isDark}';
      Widget child;

      if (!isTrailing && _segmentCache.containsKey(cacheKey)) {
        child = _segmentCache[cacheKey]!;
      } else if (segment.isDiagram && !kIsWeb && !widget.isStreaming) {
        child = Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: DiagramRenderer(
            diagramCode: segment.content,
            isStreaming: widget.isStreaming,
            agentColor: palette.accent,
          ),
        );
      } else if (segment.isCode || segment.isDiagram) {
        child = CodeBlock(
          key: ValueKey('code_${widget.message.messageId}_$i'),
          code: segment.content,
          language: segment.isDiagram ? 'mermaid' : segment.language,
          isDark: widget.isDark,
          isStreaming: widget.isStreaming && isTrailing,
        );
        if (!isTrailing) _segmentCache[cacheKey] = child;
      } else {
        final safeMarkdown = (widget.isStreaming && isTrailing)
            ? _sanitizeInlineMarkdown(segment.content)
            : segment.content;
        child = _FadeOnAppear(
          key: ValueKey('md_${widget.message.messageId}_$i'),
          animate: widget.isStreaming && isTrailing && !disableAnimations,
          child: MarkdownBody(
            data: safeMarkdown,
            selectable: false,
            styleSheet: styleSheet,
            onTapLink: (_, href, _) async {
              if (href == null) return;
              final uri = Uri.tryParse(href);
              if (uri != null) {
                await launchUrl(uri, mode: LaunchMode.externalApplication);
              }
            },
          ),
        );
        if (!isTrailing) _segmentCache[cacheKey] = child;
      }

      widgets.add(child);
      if (i < segments.length - 1) {
        widgets.add(const SizedBox(height: 12));
      }
    }

    return widgets;
  }
}

class _FadeOnAppear extends StatefulWidget {
  final Widget child;
  final bool animate;

  const _FadeOnAppear({
    super.key,
    required this.child,
    required this.animate,
  });

  @override
  State<_FadeOnAppear> createState() => _FadeOnAppearState();
}

class _FadeOnAppearState extends State<_FadeOnAppear>
    with SingleTickerProviderStateMixin {
  AnimationController? _controller;

  @override
  void initState() {
    super.initState();
    if (widget.animate) {
      _controller = AnimationController(
        vsync: this,
        duration: const Duration(milliseconds: 150),
      )..forward();
    }
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_controller == null) return widget.child;
    return FadeTransition(opacity: _controller!, child: widget.child);
  }
}

class _BrandMark extends StatelessWidget {
  final AppPalette palette;
  const _BrandMark({required this.palette});

  @override
  Widget build(BuildContext context) {
    return Image.asset(
      'assets/icon/jinnling_adaptive_foreground.png',
      width: 24,
      height: 24,
      cacheWidth: 72,
      cacheHeight: 72,
      fit: BoxFit.contain,
      errorBuilder: (_, _, _) => Icon(
        Icons.auto_awesome_rounded,
        size: 14,
        color: palette.accent,
      ),
    );
  }
}

class _PostStreamActionBar extends StatefulWidget {
  final Message message;
  final AppPalette palette;
  final bool disableAnimations;

  const _PostStreamActionBar({
    required this.message,
    required this.palette,
    required this.disableAnimations,
  });

  @override
  State<_PostStreamActionBar> createState() => _PostStreamActionBarState();
}

class _PostStreamActionBarState extends State<_PostStreamActionBar> {
  bool _copied = false;
  Timer? _copiedTimer;

  @override
  void dispose() {
    _copiedTimer?.cancel();
    super.dispose();
  }

  void _copyMessage() {
    Clipboard.setData(ClipboardData(text: widget.message.content));
    _copiedTimer?.cancel();
    setState(() => _copied = true);
    _copiedTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final palette = widget.palette;
    final feedback = widget.message.feedback;
    final cp = context.read<ChatProvider>();

    return AnimatedOpacity(
      opacity: 1,
      duration: widget.disableAnimations
          ? Duration.zero
          : const Duration(milliseconds: 150),
      child: Padding(
        padding: const EdgeInsets.only(top: 10),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _ActionButton(
              icon: _copied ? Icons.check_rounded : Icons.copy_rounded,
              tooltip: _copied ? 'Copied' : 'Copy response',
              color: _copied ? palette.accent : palette.muted,
              onPressed: _copyMessage,
            ),
            _ActionButton(
              icon: Icons.share_outlined,
              tooltip: 'Share response',
              color: palette.muted,
              onPressed: () {
                Clipboard.setData(
                  ClipboardData(text: '${widget.message.content}\n\n— Shared from Jinnling'),
                );
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Copied response for sharing')),
                );
              },
            ),
            ValueListenableBuilder<String?>(
              valueListenable: TtsService.instance.speakingMessageId,
              builder: (context, speakingId, _) {
                final isSpeaking = speakingId == widget.message.messageId;
                return _ActionButton(
                  icon: isSpeaking
                      ? Icons.stop_circle_outlined
                      : Icons.volume_up_outlined,
                  tooltip: isSpeaking ? 'Stop reading' : 'Read aloud',
                  color: isSpeaking ? palette.accent : palette.muted,
                  onPressed: () => TtsService.instance.toggleSpeak(
                    widget.message.messageId,
                    widget.message.content,
                  ),
                );
              },
            ),
            _ActionButton(
              icon: Icons.refresh_rounded,
              tooltip: 'Retry',
              color: palette.muted,
              onPressed: () => cp.retryMessage(widget.message),
            ),
            _ActionButton(
              icon: feedback == 1
                  ? Icons.thumb_up_rounded
                  : Icons.thumb_up_outlined,
              tooltip: 'Helpful',
              color: feedback == 1 ? palette.accent : palette.muted,
              onPressed: () =>
                  cp.setMessageFeedback(widget.message.messageId, 1),
            ),
            _ActionButton(
              icon: feedback == -1
                  ? Icons.thumb_down_rounded
                  : Icons.thumb_down_outlined,
              tooltip: 'Not helpful',
              color: feedback == -1 ? palette.accent : palette.muted,
              onPressed: () =>
                  cp.setMessageFeedback(widget.message.messageId, -1),
            ),
          ],
        ),
      ),
    );
  }
}

class _ActionButton extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final Color color;
  final VoidCallback onPressed;

  const _ActionButton({
    required this.icon,
    required this.tooltip,
    required this.color,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    return IconButton(
      icon: Icon(icon, size: 16, color: color),
      tooltip: tooltip,
      onPressed: onPressed,
      constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
      padding: const EdgeInsets.all(6),
      splashRadius: 16,
    );
  }
}

/// Three soft pulsing dots on a 1.2 s loop respecting reduce-motion settings.
class ThreePulsingDots extends StatefulWidget {
  final Color color;
  const ThreePulsingDots({super.key, required this.color});

  @override
  State<ThreePulsingDots> createState() => _ThreePulsingDotsState();
}

class _ThreePulsingDotsState extends State<ThreePulsingDots>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1200),
    )..repeat();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller.stop();
    } else if (!_controller.isAnimating) {
      _controller.repeat();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    if (disableAnimations) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: List.generate(3, (_) {
          return Container(
            width: 6,
            height: 6,
            margin: const EdgeInsets.symmetric(horizontal: 2.5),
            decoration: BoxDecoration(
              color: widget.color.withValues(alpha: 0.65),
              shape: BoxShape.circle,
            ),
          );
        }),
      );
    }

    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: List.generate(3, (index) {
            final phase = (_controller.value - index * 0.18) % 1.0;
            final alpha = 0.25 + 0.65 * (0.5 + 0.5 * math.sin(phase * 2 * math.pi));
            return Container(
              width: 6,
              height: 6,
              margin: const EdgeInsets.symmetric(horizontal: 2.5),
              decoration: BoxDecoration(
                color: widget.color.withValues(alpha: alpha),
                shape: BoxShape.circle,
              ),
            );
          }),
        );
      },
    );
  }
}
