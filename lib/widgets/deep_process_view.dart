import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import '../theme/app_palette.dart';

/// Claude-style inline process indicator for Deep multi-role mode.
///
/// - **No outer card**: clean muted status row + chevron, plus a live pulsing
///   dot row while roles are actively working.
/// - Tapping either row opens the **Summary** vertical timeline sheet (bottom
///   sheet on mobile, side panel on desktop) showing real SSE role statuses.
/// - Strictly displays real events from `roles` (never invents steps or raw
///   model reasoning).
class DeepProcessView extends StatelessWidget {
  final List<Map<String, String>> roles;
  final ValueListenable<List<Map<String, String>>>? liveRoles;
  final bool isStreaming;
  final String? fallbackLabel;
  final String? statusHint;

  const DeepProcessView({
    super.key,
    required this.roles,
    this.liveRoles,
    this.isStreaming = false,
    this.fallbackLabel,
    this.statusHint,
  });

  int get _doneCount => roles.where((r) => r['state'] == 'done').length;
  int get _failedCount => roles.where((r) => r['state'] == 'failed').length;
  int get _workingCount => roles.where((r) => r['state'] == 'working').length;

  Map<String, String>? get _activeRole {
    for (final r in roles) {
      if (r['state'] == 'working') return r;
    }
    for (final r in roles) {
      if (r['state'] == 'waiting') return r;
    }
    return null;
  }

  bool get _isPlanDraft =>
      roles.isNotEmpty &&
      roles.every((r) => r['role'] == 'questions' || r['role'] == 'plan');

  String _headerSummary() {
    if (roles.isEmpty) {
      return fallbackLabel ?? 'Deep multi-role response';
    }
    if (_isPlanDraft) {
      final waitingOnUser = roles.any(
        (r) => r['role'] == 'plan' && r['state'] == 'waiting',
      );
      if (waitingOnUser) return 'Waiting for your answers';
      final checkingQs = roles.any(
        (r) => r['role'] == 'questions' && r['state'] == 'working',
      );
      if (checkingQs) return 'Analyzing request';
      return 'Preparing plan';
    }
    if (isStreaming) {
      final working = roles
          .where((r) => r['state'] == 'working')
          .map((r) => _formatRoleName(r['role'] ?? 'agent'))
          .toList();
      if (working.isNotEmpty) {
        return 'Running ${working.join(', ')}';
      }
      if (statusHint != null && statusHint!.trim().isNotEmpty) {
        return statusHint!.trim();
      }
      if (_doneCount == roles.length) {
        return 'Merging ${roles.length} role${roles.length == 1 ? '' : 's'}';
      }
      return 'Deep roles (${roles.length})';
    }
    if (_failedCount > 0) {
      return 'Deep roles · $_doneCount done, $_failedCount failed';
    }
    return 'Deep roles · $_doneCount done';
  }

  String _activeLineLabel() {
    final active = _activeRole;
    if (active != null) {
      final detail = active['detail']?.trim() ?? '';
      if (detail.isNotEmpty) return detail;
      final name = _formatRoleName(active['role'] ?? 'agent');
      if (active['state'] == 'working') {
        return 'Running $name';
      }
      return 'Queued $name';
    }
    if (_failedCount > 0 && _doneCount == 0) {
      return 'Roles unavailable — falling back';
    }
    return 'Synthesizing answer';
  }

  void _openSummary(BuildContext context) {
    if (roles.isEmpty && liveRoles == null) return;
    showDeepProcessSummary(
      context,
      initialRoles: roles,
      liveRoles: liveRoles,
      isStreaming: isStreaming,
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final hasDetails = roles.isNotEmpty || liveRoles != null;
    final hasFailure = _failedCount > 0;
    final headerColor = hasFailure && !isStreaming ? palette.danger : palette.muted;

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          InkWell(
            key: const ValueKey('deep_process_header'),
            onTap: hasDetails ? () => _openSummary(context) : null,
            borderRadius: BorderRadius.circular(8),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    hasFailure && !isStreaming
                        ? Icons.error_outline_rounded
                        : Icons.history_toggle_off_rounded,
                    size: 16,
                    color: headerColor,
                  ),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      _headerSummary(),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.inter(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w500,
                        color: headerColor,
                      ),
                    ),
                  ),
                  if (hasDetails) ...[
                    const SizedBox(width: 4),
                    Icon(
                      Icons.chevron_right_rounded,
                      size: 17,
                      color: headerColor.withValues(alpha: 0.85),
                    ),
                  ],
                ],
              ),
            ),
          ),
          if (isStreaming && (_workingCount > 0 || roles.isNotEmpty)) ...[
            const SizedBox(height: 6),
            InkWell(
              key: const ValueKey('deep_process_live_row'),
              onTap: () => _openSummary(context),
              borderRadius: BorderRadius.circular(8),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _AccentPulseDots(color: palette.accent),
                    const SizedBox(width: 10),
                    Flexible(
                      child: Text(
                        _activeLineLabel(),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GoogleFonts.inter(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w500,
                          color: palette.muted,
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                    Icon(
                      Icons.chevron_right_rounded,
                      size: 17,
                      color: palette.muted.withValues(alpha: 0.85),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Opens the vertical timeline **Summary** sheet/panel matching the Claude-style
/// reference screens, adapted to Jinnling's dark theme and lime-green accent.
Future<void> showDeepProcessSummary(
  BuildContext context, {
  required List<Map<String, String>> initialRoles,
  ValueListenable<List<Map<String, String>>>? liveRoles,
  bool isStreaming = false,
}) async {
  final isDesktop = MediaQuery.sizeOf(context).width >= 700;
  final palette = AppPalette.of(context);

  Widget buildContent(BuildContext ctx) {
    return _DeepSummarySheetBody(
      initialRoles: initialRoles,
      liveRoles: liveRoles,
      isStreaming: isStreaming,
      palette: palette,
      showDragHandle: !isDesktop,
      onClose: () => Navigator.of(ctx).pop(),
    );
  }

  if (isDesktop) {
    await showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'Close summary',
      barrierColor: Colors.black54,
      transitionDuration: const Duration(milliseconds: 180),
      pageBuilder: (ctx, _, _) => Align(
        alignment: Alignment.centerRight,
        child: Material(
          color: palette.surface,
          borderRadius: const BorderRadius.horizontal(left: Radius.circular(20)),
          clipBehavior: Clip.antiAlias,
          child: SizedBox(
            width: 420,
            height: double.infinity,
            child: SafeArea(child: buildContent(ctx)),
          ),
        ),
      ),
    );
    return;
  }

  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: palette.surface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (ctx) => DraggableScrollableSheet(
      initialChildSize: 0.68,
      minChildSize: 0.42,
      maxChildSize: 0.92,
      expand: false,
      builder: (_, scrollCtrl) => _DeepSummarySheetBody(
        initialRoles: initialRoles,
        liveRoles: liveRoles,
        isStreaming: isStreaming,
        palette: palette,
        showDragHandle: true,
        scrollController: scrollCtrl,
        onClose: () => Navigator.of(ctx).pop(),
      ),
    ),
  );
}

class _DeepSummarySheetBody extends StatefulWidget {
  final List<Map<String, String>> initialRoles;
  final ValueListenable<List<Map<String, String>>>? liveRoles;
  final bool isStreaming;
  final AppPalette palette;
  final bool showDragHandle;
  final ScrollController? scrollController;
  final VoidCallback onClose;

  const _DeepSummarySheetBody({
    required this.initialRoles,
    required this.liveRoles,
    required this.isStreaming,
    required this.palette,
    required this.showDragHandle,
    this.scrollController,
    required this.onClose,
  });

  @override
  State<_DeepSummarySheetBody> createState() => _DeepSummarySheetBodyState();
}

class _DeepSummarySheetBodyState extends State<_DeepSummarySheetBody> {
  final Set<String> _expandedRoles = {};

  Widget _buildTimeline(List<Map<String, String>> roles) {
    final p = widget.palette;
    final hasActiveRole = roles.any((r) => r['state'] == 'working');
    final showThinkingNode = widget.isStreaming && hasActiveRole;
    final totalItems = roles.length + (showThinkingNode ? 1 : 0);

    if (roles.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(24),
        child: Text(
          'No role events recorded yet.',
          style: GoogleFonts.inter(fontSize: 14, color: p.muted),
        ),
      );
    }

    return ListView.builder(
      controller: widget.scrollController,
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 28),
      itemCount: totalItems,
      itemBuilder: (context, index) {
        if (showThinkingNode && index == roles.length) {
          return _TimelineThinkingTail(palette: p);
        }

        final role = roles[index];
        final roleKey = role['role'] ?? 'agent_$index';
        final state = role['state'] ?? 'waiting';
        final detail = role['detail']?.trim() ?? '';
        final error = role['error']?.trim() ?? '';
        final isLast = index == totalItems - 1;
        // Always show live details for currently processing and failed steps.
        final isExpanded = _expandedRoles.contains(roleKey) ||
            state == 'working' ||
            (state == 'failed' && (error.isNotEmpty || detail.isNotEmpty));
        final isActiveConnector =
            state == 'working' || (showThinkingNode && index == roles.length - 1);

        return _TimelineRoleRow(
          roleKey: roleKey,
          state: state,
          detail: detail,
          error: error,
          isLast: isLast,
          isExpanded: isExpanded,
          isActiveConnector: isActiveConnector,
          palette: p,
          onToggle: () {
            setState(() {
              if (_expandedRoles.contains(roleKey)) {
                _expandedRoles.remove(roleKey);
              } else {
                _expandedRoles.add(roleKey);
              }
            });
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.palette;

    return Column(
      children: [
        if (widget.showDragHandle)
          Padding(
            padding: const EdgeInsets.only(top: 10, bottom: 2),
            child: Container(
              width: 38,
              height: 4,
              decoration: BoxDecoration(
                color: p.muted.withValues(alpha: 0.35),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
          child: Row(
            children: [
              IconButton(
                onPressed: widget.onClose,
                tooltip: 'Close summary',
                icon: Icon(Icons.close_rounded, color: p.text, size: 24),
              ),
              Expanded(
                child: Text(
                  'Summary',
                  textAlign: TextAlign.center,
                  style: GoogleFonts.inter(
                    fontSize: 17,
                    fontWeight: FontWeight.w600,
                    color: p.text,
                  ),
                ),
              ),
              const SizedBox(width: 48), // Balances close icon to keep title centered
            ],
          ),
        ),
        Expanded(
          child: widget.liveRoles != null
              ? ValueListenableBuilder<List<Map<String, String>>>(
                  valueListenable: widget.liveRoles!,
                  builder: (_, live, _) =>
                      _buildTimeline(live.isNotEmpty ? live : widget.initialRoles),
                )
              : _buildTimeline(widget.initialRoles),
        ),
      ],
    );
  }
}

class _TimelineRoleRow extends StatelessWidget {
  final String roleKey;
  final String state;
  final String detail;
  final String error;
  final bool isLast;
  final bool isExpanded;
  final bool isActiveConnector;
  final AppPalette palette;
  final VoidCallback onToggle;

  const _TimelineRoleRow({
    required this.roleKey,
    required this.state,
    required this.detail,
    required this.error,
    required this.isLast,
    required this.isExpanded,
    required this.isActiveConnector,
    required this.palette,
    required this.onToggle,
  });

  @override
  Widget build(BuildContext context) {
    final p = palette;
    final label = _formatRoleName(roleKey);
    final isWaiting = state == 'waiting';
    final isFailed = state == 'failed';
    final isWorking = state == 'working';
    final canExpand = isFailed || state == 'done' || isWorking;

    final titleColor = isFailed
        ? p.danger
        : isWaiting
            ? p.muted
            : p.text;
    final lineColor = isActiveConnector
        ? p.accent
        : p.border.withValues(alpha: 0.9);

    final subtitle = isFailed
        ? [if (detail.isNotEmpty) detail, if (error.isNotEmpty) error].join('\n').trim()
        : detail.isNotEmpty
            ? detail
            : isWorking
                ? 'Processing $label...'
                : isWaiting
                    ? 'Queued to run $label.'
                    : 'Completed $label.';
    final effectiveSubtitle =
        subtitle.isNotEmpty ? subtitle : 'This role did not complete.';

    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            width: 34,
            child: Column(
              children: [
                const SizedBox(height: 12),
                _buildNodeIcon(p, isWaiting: isWaiting, isFailed: isFailed, isWorking: isWorking),
                if (!isLast)
                  Expanded(
                    child: Container(
                      width: 1.5,
                      margin: const EdgeInsets.symmetric(vertical: 6),
                      color: lineColor,
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(bottom: 14),
              child: InkWell(
                onTap: canExpand ? onToggle : null,
                borderRadius: BorderRadius.circular(10),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(4, 10, 4, 6),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              isWaiting
                                  ? 'Waiting for $label.'
                                  : isFailed
                                      ? '$label failed'
                                      : isWorking
                                          ? 'Running $label'
                                          : '$label completed',
                              style: GoogleFonts.inter(
                                fontSize: isWaiting ? 14.5 : 15.5,
                                fontWeight:
                                    isWaiting ? FontWeight.w400 : FontWeight.w600,
                                color: titleColor,
                                height: 1.35,
                              ),
                            ),
                          ),
                          if (canExpand)
                            Icon(
                              isExpanded
                                  ? Icons.keyboard_arrow_down_rounded
                                  : Icons.chevron_right_rounded,
                              size: 20,
                              color: isFailed ? p.danger : p.muted,
                            ),
                        ],
                      ),
                      if (isExpanded) ...[
                        const SizedBox(height: 6),
                        Text(
                          effectiveSubtitle,
                          style: GoogleFonts.inter(
                            fontSize: 13.5,
                            color: isFailed ? p.danger.withValues(alpha: 0.9) : p.muted,
                            height: 1.4,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildNodeIcon(
    AppPalette p, {
    required bool isWaiting,
    required bool isFailed,
    required bool isWorking,
  }) {
    if (isWaiting) {
      return Container(
        width: 9,
        height: 9,
        margin: const EdgeInsets.symmetric(vertical: 5),
        decoration: BoxDecoration(
          color: p.muted.withValues(alpha: 0.65),
          shape: BoxShape.circle,
        ),
      );
    }

    final iconColor = isFailed
        ? p.danger
        : isWorking
            ? p.accent
            : p.text;

    return Icon(
      isFailed ? Icons.error_outline_rounded : _iconForRole(roleKey),
      size: 20,
      color: iconColor,
    );
  }
}

class _TimelineThinkingTail extends StatelessWidget {
  final AppPalette palette;
  const _TimelineThinkingTail({required this.palette});

  @override
  Widget build(BuildContext context) {
    final p = palette;
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        SizedBox(
          width: 34,
          child: Center(
            child: disableAnimations
                ? Container(
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(
                      color: p.accent,
                      shape: BoxShape.circle,
                    ),
                  )
                : _SinglePulseDot(color: p.accent),
          ),
        ),
        const SizedBox(width: 12),
        Text(
          'Thinking',
          style: GoogleFonts.inter(
            fontSize: 15,
            fontWeight: FontWeight.w500,
            color: p.muted,
          ),
        ),
      ],
    );
  }
}

class _SinglePulseDot extends StatefulWidget {
  final Color color;
  const _SinglePulseDot({required this.color});

  @override
  State<_SinglePulseDot> createState() => _SinglePulseDotState();
}

class _SinglePulseDotState extends State<_SinglePulseDot>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1200),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller.stop();
    } else if (!_controller.isAnimating) {
      _controller.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: _controller,
        builder: (_, _) {
          final alpha = 0.45 + 0.55 * _controller.value;
          return Container(
            width: 10,
            height: 10,
            decoration: BoxDecoration(
              color: widget.color.withValues(alpha: alpha),
              shape: BoxShape.circle,
            ),
          );
        },
      ),
    );
  }
}

class _AccentPulseDots extends StatefulWidget {
  final Color color;
  const _AccentPulseDots({required this.color});

  @override
  State<_AccentPulseDots> createState() => _AccentPulseDotsState();
}

class _AccentPulseDotsState extends State<_AccentPulseDots>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1200),
  );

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
            width: 5,
            height: 5,
            margin: const EdgeInsets.symmetric(horizontal: 2),
            decoration: BoxDecoration(
              color: widget.color.withValues(alpha: 0.75),
              shape: BoxShape.circle,
            ),
          );
        }),
      );
    }

    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: _controller,
        builder: (_, _) {
          return Row(
            mainAxisSize: MainAxisSize.min,
            children: List.generate(3, (i) {
              final phase = (_controller.value - i * 0.18) % 1.0;
              final alpha = 0.25 + 0.75 * (0.5 + 0.5 * math.sin(phase * 2 * math.pi));
              return Container(
                width: 5,
                height: 5,
                margin: const EdgeInsets.symmetric(horizontal: 2),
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

String _formatRoleName(String raw) {
  final lower = raw.trim().toLowerCase();
  if (lower == 'questions') return 'Clarifying questions';
  if (lower == 'plan') return 'Plan generation';
  if (lower == 'security') return 'Security check';
  if (lower == 'analyzer') return 'Task analysis';
  if (lower == 'context') return 'Workspace context';
  if (lower == 'synthesizer') return 'Synthesis';
  final cleaned = raw.trim().replaceAll('_', ' ');
  if (cleaned.isEmpty) return 'Agent';
  return cleaned
      .split(' ')
      .where((w) => w.isNotEmpty)
      .map((w) => '${w[0].toUpperCase()}${w.substring(1).toLowerCase()}')
      .join(' ');
}

IconData _iconForRole(String raw) {
  final r = raw.toLowerCase();
  if (r == 'questions') {
    return Icons.help_outline_rounded;
  }
  if (r == 'plan') {
    return Icons.route_rounded;
  }
  if (r.contains('security') || r.contains('sec')) {
    return Icons.shield_outlined;
  }
  if (r.contains('analyz') || r.contains('router')) {
    return Icons.tune_rounded;
  }
  if (r.contains('context') || r.contains('rag')) {
    return Icons.folder_open_outlined;
  }
  if (r.contains('code') || r.contains('dev') || r.contains('engineer')) {
    return Icons.terminal_rounded;
  }
  if (r.contains('arch') || r.contains('plan')) {
    return Icons.architecture_rounded;
  }
  if (r.contains('audit') || r.contains('review')) {
    return Icons.menu_book_outlined;
  }
  if (r.contains('test') || r.contains('qa')) {
    return Icons.science_outlined;
  }
  if (r.contains('research') || r.contains('search') || r.contains('web')) {
    return Icons.travel_explore_rounded;
  }
  if (r.contains('synth') || r.contains('judge')) {
    return Icons.merge_type_rounded;
  }
  return Icons.smart_toy_outlined;
}
