import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';
import '../config/api_config.dart';
import '../models/message.dart';
import '../models/stream_chunk.dart';
import '../providers/auth_provider.dart';
import '../providers/chat_provider.dart';
import '../services/tts_service.dart';
import '../theme/app_palette.dart';
import '../theme/motion.dart';
import '../utils/code_parser.dart';
import 'code_block.dart';
import 'deep_process_view.dart';
import 'diagram_renderer.dart';
import 'file_preview_renderer.dart';
import 'plan_activity_view.dart';
import 'thinking_indicator.dart';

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
        duration: AppMotion.quick,
      );
      _fadeAnimation = CurvedAnimation(
        parent: _entranceController!,
        curve: AppMotion.standard,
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
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ValueListenableBuilder<Map<String, dynamic>?>(
              valueListenable: chatProvider.activeWebSearchStatus,
              builder: (_, ws, _) => ws == null
                  ? const SizedBox.shrink()
                  : _WebSearchBanner(status: ws, palette: palette),
            ),
            ValueListenableBuilder<List<Map<String, String>>>(
              valueListenable: chatProvider.activeAgentStatuses,
              builder: (_, roles, _) => Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (roles.isNotEmpty)
                    DeepProcessView(
                      roles: roles,
                      liveRoles: chatProvider.activeAgentStatuses,
                      isStreaming: true,
                    ),
                  ValueListenableBuilder<String>(
                    valueListenable: chatProvider.streamingText,
                    builder: (context, liveText, _) {
                      final effectiveContent =
                          liveText.isNotEmpty ? liveText : widget.message.content;
                      return _AssistantTurn(
                        message: widget.message,
                        contentOverride: effectiveContent,
                        isDark: widget.isDark,
                        isStreaming: true,
                        palette: palette,
                        suppressThinking: roles.isNotEmpty,
                      );
                    },
                  ),
                ],
              ),
            ),
          ],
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

class _UserMessageBubble extends StatefulWidget {
  final Message message;
  final bool isDark;
  final AppPalette palette;

  const _UserMessageBubble({
    required this.message,
    required this.isDark,
    required this.palette,
  });

  @override
  State<_UserMessageBubble> createState() => _UserMessageBubbleState();
}

class _UserMessageBubbleState extends State<_UserMessageBubble> {
  static const int _collapsedMaxLines = 6;
  static const int _longCharThreshold = 420;
  bool _isExpanded = false;

  Message get message => widget.message;
  bool get isDark => widget.isDark;
  AppPalette get palette => widget.palette;

  bool _isLongMessage(TextStyle style, double maxTextWidth) {
    final text = message.content.trim();
    if (text.isEmpty) return false;
    if (text.length > _longCharThreshold) return true;
    if ('\n'.allMatches(text).length >= _collapsedMaxLines) return true;
    if (maxTextWidth <= 0) return false;
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      maxLines: _collapsedMaxLines,
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: maxTextWidth);
    final exceeded = painter.didExceedMaxLines;
    painter.dispose();
    return exceeded;
  }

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
      final ok = await cp.editUserMessage(message.messageId, updated);
      if (!ok && context.mounted && cp.errorMessage == null) {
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
      final cp = context.read<ChatProvider>();
      final ok = await cp.unsendMessage(message.messageId);
      if (!ok && context.mounted && cp.errorMessage == null) {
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
                        Builder(
                          builder: (context) {
                            final textStyle = GoogleFonts.inter(
                              fontSize: 15,
                              height: 1.5,
                              color: palette.text,
                            );
                            final isLong = _isLongMessage(
                              textStyle,
                              maxBubbleWidth - 32,
                            );
                            final showCollapsed = isLong && !_isExpanded;
                            return Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Stack(
                                  children: [
                                    Text(
                                      message.content,
                                      maxLines: showCollapsed
                                          ? _collapsedMaxLines
                                          : null,
                                      overflow: showCollapsed
                                          ? TextOverflow.clip
                                          : TextOverflow.visible,
                                      style: textStyle,
                                    ),
                                    if (showCollapsed)
                                      Positioned(
                                        left: 0,
                                        right: 0,
                                        bottom: 0,
                                        height: 28,
                                        child: IgnorePointer(
                                          child: DecoratedBox(
                                            decoration: BoxDecoration(
                                              gradient: LinearGradient(
                                                begin: Alignment.topCenter,
                                                end: Alignment.bottomCenter,
                                                colors: [
                                                  palette.userBubble
                                                      .withValues(alpha: 0),
                                                  palette.userBubble,
                                                ],
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                                if (isLong) ...[
                                  const SizedBox(height: 6),
                                  Align(
                                    alignment: Alignment.centerRight,
                                    child: Tooltip(
                                      message: _isExpanded
                                          ? 'Shrink message'
                                          : 'Expand message',
                                      child: InkWell(
                                        key: ValueKey(
                                          _isExpanded
                                              ? 'shrink_user_message'
                                              : 'expand_user_message',
                                        ),
                                        borderRadius: BorderRadius.circular(12),
                                        onTap: () => setState(
                                          () => _isExpanded = !_isExpanded,
                                        ),
                                        child: Padding(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 8,
                                            vertical: 3,
                                          ),
                                          child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Icon(
                                                _isExpanded
                                                    ? Icons.unfold_less_rounded
                                                    : Icons.unfold_more_rounded,
                                                size: 16,
                                                color: palette.accent,
                                              ),
                                              const SizedBox(width: 4),
                                              Text(
                                                _isExpanded
                                                    ? 'Show less'
                                                    : 'Show more',
                                                style: GoogleFonts.inter(
                                                  fontSize: 12,
                                                  fontWeight: FontWeight.w500,
                                                  color: palette.accent,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            );
                          },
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
  final String? contentOverride;
  final bool isDark;
  final bool isStreaming;
  final AppPalette palette;
  final bool suppressThinking;

  const _AssistantTurn({
    required this.message,
    this.contentOverride,
    required this.isDark,
    required this.isStreaming,
    required this.palette,
    this.suppressThinking = false,
  });

  @override
  State<_AssistantTurn> createState() => _AssistantTurnState();
}

class _AssistantTurnState extends State<_AssistantTurn> {
  String _bufferedText = '';
  final Map<String, Widget> _segmentCache = {};
  final Map<String, Widget> _paragraphCache = {};
  MarkdownStyleSheet? _cachedStyleSheet;
  bool? _cachedStyleIsDark;
  String? _lastParsedText;
  List<ContentSegment> _lastParsedSegments = const [];
  String _committedMarkdownPrefix = '';
  List<ContentSegment> _committedSegments = const [];

  @override
  void initState() {
    super.initState();
    _bufferedText = widget.contentOverride ?? widget.message.content;
  }

  @override
  void didUpdateWidget(covariant _AssistantTurn oldWidget) {
    super.didUpdateWidget(oldWidget);
    // ChatProvider already batches streamingText every 50ms — apply immediately
    // here to avoid double-buffering lag.
    _bufferedText = widget.contentOverride ?? widget.message.content;
  }

  @override
  void dispose() {
    super.dispose();
  }

  String _purify(String raw) {
    if (!raw.contains('Model: AI Orchestrator') && !raw.contains('[Error:')) {
      return raw.trimRight();
    }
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

    if (isThinking && widget.suppressThinking) {
      return const SizedBox.shrink();
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (isThinking)
          const Align(
            alignment: Alignment.centerLeft,
            child: ThinkingIndicator(),
          )
        else ...[
          Align(
            alignment: Alignment.centerLeft,
            child: _BrandMark(palette: palette),
          ),
          const SizedBox(height: 10),
          if (widget.message.planData != null)
            PlanActivityView(initialPlanData: widget.message.planData!)
          else
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: _buildSegments(
                context,
                displayText,
                palette,
                disableAnimations,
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
          if (!widget.isStreaming && widget.message.agentStatuses.isNotEmpty)
            DeepProcessView(
              roles: widget.message.agentStatuses,
              isStreaming: false,
            )
          else if (!widget.isStreaming && widget.message.modes.contains('deep'))
            const DeepProcessView(
              roles: [],
              isStreaming: false,
              fallbackLabel: 'Deep multi-role response',
            ),
          if (!widget.isStreaming && widget.message.notWebVerified)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                'Not web-verified: live web search returned no usable sources.',
                style: GoogleFonts.inter(
                  fontSize: 12,
                  fontStyle: FontStyle.italic,
                  color: palette.muted,
                ),
              ),
            ),
          if (!widget.isStreaming && widget.message.sources.isNotEmpty)
            _SourcesList(sources: widget.message.sources, palette: palette),
          if (!widget.isStreaming && !widget.message.isError && displayText.trim().isNotEmpty)
            _PostStreamActionBar(
              message: widget.message,
              palette: palette,
            ),
        ],
      ],
    );
  }

  MarkdownStyleSheet _getStyleSheet(AppPalette palette) {
    if (_cachedStyleSheet != null && _cachedStyleIsDark == widget.isDark) {
      return _cachedStyleSheet!;
    }
    _cachedStyleIsDark = widget.isDark;
    _cachedStyleSheet = _buildStyleSheet(palette);
    return _cachedStyleSheet!;
  }

  Widget _buildProseSegment({
    required int segmentIndex,
    required String content,
    required MarkdownStyleSheet styleSheet,
    required bool isTrailing,
    required bool disableAnimations,
  }) {
    final looksLikeOpenTable = widget.isStreaming &&
        isTrailing &&
        content.contains('|') &&
        !content.contains('\n\n');
    if (looksLikeOpenTable) {
      return RepaintBoundary(
        child: Text(
          content,
          style: GoogleFonts.jetBrainsMono(
            fontSize: 13.5,
            height: 1.45,
            color: widget.palette.text,
          ),
        ),
      );
    }
    if (!widget.isStreaming || !isTrailing) {
      return MarkdownBody(
        data: content,
        selectable: false,
        styleSheet: styleSheet,
        onTapLink: (_, href, _) async {
          if (href == null || !StreamChunk.isSafeHttpUrl(href)) return;
          final uri = Uri.tryParse(href);
          if (uri != null) {
            await launchUrl(uri, mode: LaunchMode.externalApplication);
          }
        },
      );
    }

    // Split trailing streaming prose at completed paragraph breaks (\n\n) so
    // already-finished paragraphs are never re-parsed per revealed word.
    final lastBreak = content.lastIndexOf('\n\n');
    if (lastBreak <= 0) {
      return MarkdownBody(
        data: _sanitizeInlineMarkdown(content),
        selectable: false,
        styleSheet: styleSheet,
        onTapLink: (_, href, _) async {
          if (href == null || !StreamChunk.isSafeHttpUrl(href)) return;
          final uri = Uri.tryParse(href);
          if (uri != null) {
            await launchUrl(uri, mode: LaunchMode.externalApplication);
          }
        },
      );
    }

    final completedPart = content.substring(0, lastBreak);
    final activeTail = content.substring(lastBreak + 2);
    final paraKey =
        '${widget.message.messageId}_${segmentIndex}_${completedPart.length}_${widget.isDark}';
    final completedWidget = _paragraphCache.putIfAbsent(
      paraKey,
      () => MarkdownBody(
        data: completedPart,
        selectable: false,
        styleSheet: styleSheet,
        onTapLink: (_, href, _) async {
          if (href == null || !StreamChunk.isSafeHttpUrl(href)) return;
          final uri = Uri.tryParse(href);
          if (uri != null) {
            await launchUrl(uri, mode: LaunchMode.externalApplication);
          }
        },
      ),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        completedWidget,
        if (activeTail.trim().isNotEmpty) ...[
          const SizedBox(height: 12),
          MarkdownBody(
            data: _sanitizeInlineMarkdown(activeTail),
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
    // Parse code fences only when a fenced block closes. During a stream the
    // growing tail is kept separate, so completed code/prose segments remain
    // immutable instead of reparsing the entire response on every reveal tick.
    if (widget.isStreaming) {
      final fenceIndexes = '```'.allMatches(text).map((m) => m.start).toList();
      final completedFenceCount = fenceIndexes.length - (fenceIndexes.length % 2);
      final committedEnd = completedFenceCount == 0
          ? 0
          : fenceIndexes[completedFenceCount - 1] + 3;
      final committed = text.substring(0, committedEnd);
      if (committed != _committedMarkdownPrefix) {
        _committedMarkdownPrefix = committed;
        _committedSegments = CodeParser.parse(committed);
      }
      final tail = text.substring(committedEnd);
      final segments = <ContentSegment>[..._committedSegments];
      if (tail.isNotEmpty) {
        // An unmatched fence is rendered as an unhighlighted CodeBlock below;
        // tables still in progress use plain monospace until a blank-line
        // boundary or the final stream commit.
        final isOpenFence = fenceIndexes.length.isOdd;
        if (isOpenFence) {
          final parsedTail = CodeParser.parse(tail);
          segments.addAll(parsedTail);
        } else {
          segments.add(ContentSegment.text(tail));
        }
      }
      _lastParsedSegments = segments;
      _lastParsedText = text;
    } else if (_lastParsedText != text) {
      _lastParsedText = text;
      _lastParsedSegments = CodeParser.parse(text);
      _committedMarkdownPrefix = '';
      _committedSegments = const [];
    }
    final segments = _lastParsedSegments;
    final styleSheet = _getStyleSheet(palette);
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
        child = RepaintBoundary(
          child: CodeBlock(
            key: ValueKey('code_${widget.message.messageId}_$i'),
            code: segment.content,
            language: segment.isDiagram ? 'mermaid' : segment.language,
            isDark: widget.isDark,
            isStreaming: widget.isStreaming && isTrailing,
          ),
        );
        if (!isTrailing) _segmentCache[cacheKey] = child;
      } else {
        child = _buildProseSegment(
          segmentIndex: i,
          content: segment.content,
          styleSheet: styleSheet,
          isTrailing: isTrailing,
          disableAnimations: disableAnimations,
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

class _WebSearchBanner extends StatelessWidget {
  final Map<String, dynamic> status;
  final AppPalette palette;

  const _WebSearchBanner({required this.status, required this.palette});

  @override
  Widget build(BuildContext context) {
    final state = (status['state'] ?? 'searching').toString();
    final count = (status['count'] as num?)?.toInt() ?? 0;
    final label = state == 'searching'
        ? 'Searching the web...'
        : state == 'done'
            ? 'Found $count web source${count == 1 ? '' : 's'}'
            : (status['status']?.toString().isNotEmpty ?? false)
                ? status['status'].toString()
                : 'No web sources found — not web-verified';

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            state == 'done'
                ? Icons.public_rounded
                : (state == 'searching'
                    ? Icons.search_rounded
                    : Icons.warning_amber_rounded),
            size: 14,
            color: state == 'done' ? palette.accent : palette.muted,
          ),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              label,
              style: GoogleFonts.inter(
                fontSize: 12,
                color: state == 'done' ? palette.accent : palette.muted,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SourcesList extends StatelessWidget {
  final List<Map<String, String>> sources;
  final AppPalette palette;

  const _SourcesList({required this.sources, required this.palette});

  @override
  Widget build(BuildContext context) {
    final safe = sources
        .where((s) => StreamChunk.isSafeHttpUrl(s['url'] ?? ''))
        .toList();
    if (safe.isEmpty) return const SizedBox.shrink();

    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Wrap(
        spacing: 6,
        runSpacing: 6,
        children: safe.map((s) {
          final idx = s['index'] ?? '';
          final title = s['title'] ?? s['url'] ?? '';
          final url = s['url'] ?? '';
          return ActionChip(
            avatar: Icon(Icons.link_rounded, size: 14, color: palette.accent),
            label: Text(
              '[$idx] $title',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: GoogleFonts.inter(fontSize: 11.5, color: palette.text),
            ),
            backgroundColor: palette.surface,
            side: BorderSide(color: palette.border),
            onPressed: () async {
              final uri = Uri.tryParse(url);
              if (uri != null && StreamChunk.isSafeHttpUrl(url)) {
                await launchUrl(uri, mode: LaunchMode.externalApplication);
              }
            },
          );
        }).toList(),
      ),
    );
  }
}

class _PostStreamActionBar extends StatefulWidget {
  final Message message;
  final AppPalette palette;

  const _PostStreamActionBar({
    required this.message,
    required this.palette,
  });

  @override
  State<_PostStreamActionBar> createState() => _PostStreamActionBarState();
}

class _PostStreamActionBarState extends State<_PostStreamActionBar> {
  bool _copied = false;
  bool _isBranching = false;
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

  Future<void> _shareMessage(BuildContext buttonContext) async {
    final text = '${widget.message.content}\n\n— Shared from Jinnling';
    final box = buttonContext.findRenderObject() as RenderBox?;
    final origin =
        box != null ? box.localToGlobal(Offset.zero) & box.size : null;
    try {
      final result = await SharePlus.instance.share(
        ShareParams(text: text, sharePositionOrigin: origin),
      );
      if (result.status == ShareResultStatus.unavailable) {
        await Clipboard.setData(ClipboardData(text: text));
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Share unavailable — copied to clipboard'),
            ),
          );
        }
      }
    } catch (_) {
      await Clipboard.setData(ClipboardData(text: text));
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Share unavailable — copied to clipboard'),
          ),
        );
      }
    }
  }

  Future<void> _reportMessage(BuildContext context) async {
    String? token;
    try {
      token = context.read<AuthProvider>().user?.token;
    } on ProviderNotFoundException catch (_) {
      token = null;
    }
    if (token == null || token.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Sign in to report a response.')),
        );
      }
      return;
    }
    final cp = context.read<ChatProvider>();
    String reason = 'inaccurate';
    final noteCtrl = TextEditingController();
    final submitted = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          backgroundColor: widget.palette.surface,
          title: Text(
            'Report AI response',
            style: GoogleFonts.inter(
              fontSize: 16,
              fontWeight: FontWeight.w600,
              color: widget.palette.text,
            ),
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              DropdownButtonFormField<String>(
                initialValue: reason,
                dropdownColor: widget.palette.surface,
                items: const [
                  DropdownMenuItem(value: 'inaccurate', child: Text('Inaccurate')),
                  DropdownMenuItem(value: 'unsafe', child: Text('Harmful or unsafe')),
                  DropdownMenuItem(value: 'offensive', child: Text('Offensive')),
                  DropdownMenuItem(value: 'other', child: Text('Other')),
                ],
                onChanged: (v) => setDialogState(() => reason = v ?? 'other'),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: noteCtrl,
                maxLines: 3,
                maxLength: 500,
                decoration: const InputDecoration(hintText: 'Optional details'),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('Submit'),
            ),
          ],
        ),
      ),
    );
    final note = noteCtrl.text.trim();
    noteCtrl.dispose();
    if (submitted != true || !mounted) return;
    try {
      final resp = await http
          .post(
            Uri.parse('${ApiConfig.baseUrl}${ApiConfig.reportAi}'),
            headers: ApiConfig.headers(token: token),
            body: jsonEncode({
              'message_id': widget.message.messageId,
              'chat_id': ?cp.currentChatId,
              'reason': reason,
              'note': note,
            }),
          )
          .timeout(const Duration(seconds: 10));
      if (!mounted) return;
      ScaffoldMessenger.of(this.context).showSnackBar(
        SnackBar(
          content: Text(
            resp.statusCode == 201
                ? 'Report submitted. Thank you.'
                : 'Could not submit report (HTTP ${resp.statusCode}).',
          ),
        ),
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(this.context).showSnackBar(
        const SnackBar(content: Text('Could not submit report. Try again.')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = widget.palette;
    final feedback = widget.message.feedback;
    final cp = context.read<ChatProvider>();

    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Wrap(
          spacing: 2,
          runSpacing: 2,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            _ActionButton(
              icon: _copied ? Icons.check_rounded : Icons.copy_rounded,
              tooltip: _copied ? 'Copied' : 'Copy response',
              color: _copied ? palette.accent : palette.muted,
              onPressed: _copyMessage,
            ),
            Builder(
              builder: (buttonContext) => _ActionButton(
                icon: Icons.share_outlined,
                tooltip: 'Share response',
                color: palette.muted,
                onPressed: () => _shareMessage(buttonContext),
              ),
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
            _ActionButton(
              icon: Icons.flag_outlined,
              tooltip: 'Report response',
              color: palette.muted,
              onPressed: () => _reportMessage(context),
            ),
            _ActionButton(
              icon: Icons.refresh_rounded,
              tooltip: 'Retry',
              color: palette.muted,
              onPressed: () => cp.retryMessage(widget.message),
            ),
            if (cp.currentChatId != null && widget.message.messageId.isNotEmpty)
              _ActionButton(
                icon: Icons.call_split_rounded,
                tooltip: _isBranching ? 'Branching...' : 'Branch conversation',
                color: _isBranching ? palette.accent : palette.muted,
                onPressed: () async {
                  if (_isBranching) return;
                  setState(() => _isBranching = true);
                  try {
                    final newId =
                        await cp.branchFromMessage(widget.message.messageId);
                    if (newId != null && context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text('Branched into a new conversation'),
                        ),
                      );
                    }
                  } finally {
                    if (mounted) {
                      setState(() => _isBranching = false);
                    }
                  }
                },
              ),
            const SizedBox(width: 6),
            Text(
              _relativeTimestamp(widget.message.timestamp),
              style: GoogleFonts.inter(
                fontSize: 11.5,
                color: palette.muted,
              ),
            ),
          ],
        ),
      );
  }

  String _relativeTimestamp(DateTime ts) {
    final diff = DateTime.now().difference(ts);
    if (diff.inSeconds < 60) return 'just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    return '${diff.inDays}d ago';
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

    return RepaintBoundary(
      child: AnimatedBuilder(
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
      ),
    );
  }
}
