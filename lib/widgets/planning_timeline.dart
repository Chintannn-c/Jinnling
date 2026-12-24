import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';
import '../models/plan_model.dart';
import '../providers/auth_provider.dart';
import '../providers/chat_provider.dart';
import '../providers/planning_provider.dart';
import '../theme/app_palette.dart';
import 'design/app_primitives.dart';
import 'diff_viewer.dart';
import 'plan_file_panel.dart';

/// Unified Plan & Build surface:
/// - Clarifying questions (0–3) before plan generation
/// - Sticky header with small mascot, status, step count, progress bar & elapsed time
/// - Desktop: timeline left + resizable file panel right; Narrow: Plan | Files tabs
/// - Single scroll area for timeline steps, recovery card, and finished summary
class PlanningTimeline extends StatefulWidget {
  const PlanningTimeline({super.key});

  @override
  State<PlanningTimeline> createState() => _PlanningTimelineState();
}

class _PlanningTimelineState extends State<PlanningTimeline> {
  double _filePanelWidth = 300;
  int _mobileTab = 0; // 0 = Plan, 1 = Files
  bool _summaryExpanded = false;
  final TextEditingController _followUpCtrl = TextEditingController();
  final Map<int, TextEditingController> _answerCtrls = {};

  @override
  void dispose() {
    _followUpCtrl.dispose();
    for (final c in _answerCtrls.values) {
      c.dispose();
    }
    super.dispose();
  }

  TextEditingController _ctrlForQuestion(int index) {
    return _answerCtrls.putIfAbsent(index, () => TextEditingController());
  }

  String _formatElapsed(int seconds) {
    if (seconds < 60) return '${seconds}s';
    final m = seconds ~/ 60;
    final s = seconds % 60;
    return '${m}m ${s.toString().padLeft(2, '0')}s';
  }

  Future<void> _confirmDismiss(BuildContext context, PlanningProvider pp, PlanModel plan) async {
    if (plan.runState == PlanRunState.running) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: AppPalette.of(ctx).surface,
          title: const Text('Close running plan?'),
          content: const Text(
            'This plan is still running. Closing it stops live tracking in this panel.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Keep open'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Close'),
            ),
          ],
        ),
      );
      if (confirmed != true) return;
    }
    await pp.clearActivePlan();
  }

  @override
  Widget build(BuildContext context) {
    final pp = context.watch<PlanningProvider>();
    final chatState = context.select<ChatProvider, ({String? chatId, bool isPlanMode})>(
      (cp) => (chatId: cp.currentChatId, isPlanMode: cp.isMissionMode),
    );
    final palette = AppPalette.of(context);

    // 1. Clarifying questions state (before draft plan exists)
    if (pp.clarifyingQuestions.isNotEmpty && !pp.hasActivePlan) {
      return _buildQuestionsCard(context, pp, palette);
    }

    if (!pp.hasActivePlan) return const SizedBox.shrink();

    final plan = pp.currentPlan!;
    final isRunning = plan.runState == PlanRunState.running;
    final matchesChat =
        plan.chatId == chatState.chatId ||
        (plan.chatId == null && chatState.chatId == null);
    final isActiveForMode =
        chatState.isPlanMode || (plan.isApproved && isRunning);
    if (!matchesChat || !isActiveForMode) {
      return const SizedBox.shrink();
    }

    final width = MediaQuery.sizeOf(context).width;
    final isDesktopSplit = width >= 960;
    final maxCardHeight = (MediaQuery.sizeOf(context).height * 0.56).clamp(240.0, 520.0);

    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxCardHeight),
      child: AppCard(
        radius: 16,
        margin: const EdgeInsets.fromLTRB(16, 10, 16, 4),
        padding: const EdgeInsets.all(14),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildStickyHeader(context, pp, palette, plan),
            const SizedBox(height: 10),
            if (!isDesktopSplit) _buildMobileTabs(palette),
            Flexible(
              child: isDesktopSplit
                  ? Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(child: _buildPlanScrollArea(context, pp, palette, plan)),
                        MouseRegion(
                          cursor: SystemMouseCursors.resizeLeftRight,
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onHorizontalDragUpdate: (details) {
                              setState(() {
                                _filePanelWidth = (_filePanelWidth - details.delta.dx)
                                    .clamp(210.0, 440.0);
                              });
                            },
                            child: Container(
                              width: 12,
                              alignment: Alignment.center,
                              child: Container(
                                width: 2,
                                height: 36,
                                decoration: BoxDecoration(
                                  color: palette.border,
                                  borderRadius: BorderRadius.circular(2),
                                ),
                              ),
                            ),
                          ),
                        ),
                        SizedBox(
                          width: _filePanelWidth,
                          child: const PlanFilePanel(),
                        ),
                      ],
                    )
                  : (_mobileTab == 0
                      ? _buildPlanScrollArea(context, pp, palette, plan)
                      : const PlanFilePanel()),
            ),
            const SizedBox(height: 10),
            _buildControlsBar(context, pp, palette, plan),
          ],
        ),
      ),
    );
  }

  Widget _buildQuestionsCard(
    BuildContext context,
    PlanningProvider pp,
    AppPalette palette,
  ) {
    final auth = context.read<AuthProvider>();
    final qs = pp.clarifyingQuestions;
    return AppCard(
      radius: 16,
      margin: const EdgeInsets.fromLTRB(16, 10, 16, 4),
      padding: const EdgeInsets.all(14),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Image.asset(
                'assets/icon/jinnling_icon.png',
                width: 18,
                height: 18,
                cacheWidth: 64,
                cacheHeight: 64,
                errorBuilder: (_, _, _) =>
                    Icon(Icons.auto_awesome, size: 16, color: palette.accent),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Quick questions before planning',
                  style: GoogleFonts.inter(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: palette.text,
                  ),
                ),
              ),
              IconButton(
                onPressed: pp.dismissQuestions,
                icon: Icon(Icons.close_rounded, size: 18, color: palette.muted),
                tooltip: 'Cancel',
              ),
            ],
          ),
          const SizedBox(height: 8),
          for (var i = 0; i < qs.length; i++) ...[
            Text(
              '${i + 1}. ${qs[i]}',
              style: GoogleFonts.inter(fontSize: 12.5, color: palette.text),
            ),
            const SizedBox(height: 4),
            TextField(
              controller: _ctrlForQuestion(i),
              style: GoogleFonts.inter(fontSize: 13, color: palette.text),
              decoration: InputDecoration(
                isDense: true,
                hintText: 'Your answer (optional)',
                hintStyle: GoogleFonts.inter(fontSize: 12.5, color: palette.muted),
                contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: BorderSide(color: palette.border),
                ),
              ),
            ),
            const SizedBox(height: 8),
          ],
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton(
                onPressed: () {
                  final goal = pp.pendingGoal ?? '';
                  final chatId = pp.pendingChatId;
                  pp.generatePlan(
                    goal,
                    auth.user?.userId ?? 'anonymous',
                    auth.user?.token,
                    chatId: chatId,
                  );
                },
                child: Text('Skip & generate', style: GoogleFonts.inter(color: palette.muted)),
              ),
              const SizedBox(width: 8),
              ElevatedButton(
                onPressed: () {
                  final goal = pp.pendingGoal ?? '';
                  final chatId = pp.pendingChatId;
                  final answers = <String, String>{};
                  for (var i = 0; i < qs.length; i++) {
                    final val = _ctrlForQuestion(i).text.trim();
                    if (val.isNotEmpty) answers[qs[i]] = val;
                  }
                  pp.generatePlan(
                    goal,
                    auth.user?.userId ?? 'anonymous',
                    auth.user?.token,
                    chatId: chatId,
                    answers: answers,
                  );
                },
                style: ElevatedButton.styleFrom(
                  backgroundColor: palette.buttonBg,
                  foregroundColor: palette.buttonFg,
                  elevation: 0,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                ),
                child: const Text('Generate plan'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildStickyHeader(
    BuildContext context,
    PlanningProvider pp,
    AppPalette palette,
    PlanModel plan,
  ) {
    final total = plan.steps.length;
    final done = plan.steps.where((s) => s.status == PlanStepStatus.completed).length;
    final progress = total > 0 ? done / total : 0.0;
    final isRunning = plan.runState == PlanRunState.running;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Image.asset(
              'assets/icon/jinnling_icon.png',
              width: 20,
              height: 20,
              cacheWidth: 64,
              cacheHeight: 64,
              errorBuilder: (_, _, _) =>
                  Icon(Icons.flag_outlined, size: 17, color: palette.accent),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                plan.title,
                style: GoogleFonts.inter(
                  fontSize: 14.5,
                  fontWeight: FontWeight.w600,
                  color: palette.text,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const SizedBox(width: 6),
            AppPill(label: plan.runState.label),
            const SizedBox(width: 8),
            Text(
              '$done/$total',
              style: GoogleFonts.jetBrainsMono(fontSize: 11.5, color: palette.muted),
            ),
            const SizedBox(width: 8),
            Text(
              _formatElapsed(pp.elapsedSeconds),
              style: GoogleFonts.jetBrainsMono(fontSize: 11.5, color: palette.muted),
            ),
            IconButton(
              onPressed: () => _confirmDismiss(context, pp, plan),
              icon: Icon(
                Icons.close_rounded,
                color: isRunning ? palette.danger : palette.muted,
                size: 18,
              ),
              tooltip: 'Dismiss plan',
              constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
              padding: EdgeInsets.zero,
            ),
          ],
        ),
        const SizedBox(height: 6),
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: LinearProgressIndicator(
            value: isRunning && progress == 0 ? null : progress,
            minHeight: 3,
            backgroundColor: palette.border,
            valueColor: AlwaysStoppedAnimation(
              plan.runState == PlanRunState.failed ? palette.danger : palette.accent,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildMobileTabs(AppPalette palette) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        children: [
          _TabPill(
            label: 'Steps',
            active: _mobileTab == 0,
            palette: palette,
            onTap: () => setState(() => _mobileTab = 0),
          ),
          const SizedBox(width: 6),
          _TabPill(
            label: 'Files',
            active: _mobileTab == 1,
            palette: palette,
            onTap: () => setState(() => _mobileTab = 1),
          ),
        ],
      ),
    );
  }

  /// Single scroll area for plan details, recovery info, summary, and steps.
  Widget _buildPlanScrollArea(
    BuildContext context,
    PlanningProvider pp,
    AppPalette palette,
    PlanModel plan,
  ) {
    final isFinished = plan.runState.isFinished;
    final hasUnresolvedFailure =
        plan.steps.any((s) => s.status == PlanStepStatus.failed);
    final showSteps = !isFinished || _summaryExpanded;

    return SingleChildScrollView(
      padding: const EdgeInsets.only(right: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (pp.lastError != null) ...[
            Container(
              margin: const EdgeInsets.only(bottom: 8),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: palette.danger.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: palette.danger.withValues(alpha: 0.4)),
              ),
              child: Text(
                pp.lastError!,
                style: GoogleFonts.inter(fontSize: 12, color: palette.danger),
              ),
            ),
          ],
          if (plan.pausedInfo != null && plan.runState == PlanRunState.paused)
            _buildPausedRecoveryCard(context, pp, palette, plan),
          if (isFinished)
            _buildFinishedSummaryRow(palette, plan, hasUnresolvedFailure),
          if (plan.successCriteria.isNotEmpty && !isFinished) ...[
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Wrap(
                spacing: 6,
                runSpacing: 4,
                children: plan.successCriteria
                    .take(3)
                    .map((c) => AppPill(label: c))
                    .toList(),
              ),
            ),
          ],
          if (showSteps)
            ReorderableListView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              buildDefaultDragHandles: plan.runState == PlanRunState.draft,
              itemCount: plan.steps.length,
              onReorderItem: (oldIndex, newIndex) {
                final rawNew = newIndex > oldIndex ? newIndex + 1 : newIndex;
                final err = pp.reorderSteps(oldIndex, rawNew);
                if (err != null && context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text(err)),
                  );
                }
              },
              itemBuilder: (context, index) {
                final step = plan.steps[index];
                return _StepItem(
                  key: ValueKey(step.id),
                  step: step,
                  planId: plan.id,
                  isDraft: plan.runState == PlanRunState.draft,
                  canRetryOrSkip: plan.runState == PlanRunState.paused ||
                      step.status == PlanStepStatus.failed,
                );
              },
            ),
          if (isFinished && hasUnresolvedFailure && !_summaryExpanded) ...[
            const SizedBox(height: 6),
            for (final s in plan.steps.where((st) => st.status == PlanStepStatus.failed))
              _StepItem(
                key: ValueKey('fail_${s.id}'),
                step: s,
                planId: plan.id,
                isDraft: false,
                canRetryOrSkip: true,
              ),
          ],
          if (isFinished && plan.checks.isNotEmpty) ...[
            const SizedBox(height: 8),
            _buildChecksStrip(palette, plan.checks),
          ],
          if (isFinished && plan.runInstructions.isNotEmpty) ...[
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: palette.background,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: palette.border),
              ),
              child: Text(
                'Run instructions: ${plan.runInstructions}',
                style: GoogleFonts.jetBrainsMono(fontSize: 11.5, color: palette.text),
              ),
            ),
          ],
          if (isFinished || plan.runState == PlanRunState.paused) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _followUpCtrl,
                    style: GoogleFonts.inter(fontSize: 12.5, color: palette.text),
                    decoration: InputDecoration(
                      isDense: true,
                      hintText: 'Add a follow-up change to this project…',
                      hintStyle: GoogleFonts.inter(fontSize: 12, color: palette.muted),
                      contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: BorderSide(color: palette.border),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                OutlinedButton(
                  onPressed: () {
                    final text = _followUpCtrl.text.trim();
                    if (text.isEmpty) return;
                    final token = context.read<AuthProvider>().user?.token;
                    pp.addFollowUp(text, token);
                    _followUpCtrl.clear();
                  },
                  child: const Text('Follow up'),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildPausedRecoveryCard(
    BuildContext context,
    PlanningProvider pp,
    AppPalette palette,
    PlanModel plan,
  ) {
    final info = plan.pausedInfo!;
    final tried = (info['tried'] as List?)?.map((e) => e.toString()).toList() ?? [];
    final why = info['why_failed']?.toString() ?? 'Step failed after max retries.';
    final needed = info['what_needed']?.toString() ?? 'Edit, Retry, or Skip to continue.';
    final failedStepId = info['step_id']?.toString();
    final token = context.read<AuthProvider>().user?.token;

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.amber.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.amber.withValues(alpha: 0.45)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Paused — needs your input',
            style: GoogleFonts.inter(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: Colors.amber,
            ),
          ),
          if (tried.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              'Tried:\n${tried.map((t) => '• $t').join('\n')}',
              style: GoogleFonts.inter(fontSize: 11.5, color: palette.text),
            ),
          ],
          const SizedBox(height: 4),
          Text(
            'Why it failed: $why',
            style: GoogleFonts.inter(fontSize: 11.5, color: palette.text),
          ),
          const SizedBox(height: 2),
          Text(
            'What is needed: $needed',
            style: GoogleFonts.inter(fontSize: 11.5, color: palette.muted),
          ),
          if (failedStepId != null) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed: () => pp.retryStep(failedStepId, token),
                  icon: const Icon(Icons.refresh_rounded, size: 15),
                  label: const Text('Retry step'),
                ),
                OutlinedButton.icon(
                  onPressed: () => pp.skipStep(failedStepId, token),
                  icon: const Icon(Icons.skip_next_rounded, size: 15),
                  label: const Text('Skip step'),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildFinishedSummaryRow(
    AppPalette palette,
    PlanModel plan,
    bool hasFailure,
  ) {
    final label = plan.summary.isNotEmpty
        ? plan.summary
        : '${plan.runState.label} · ${plan.steps.length} steps · ${_formatElapsed(plan.elapsedS.round())}';
    return InkWell(
      onTap: () => setState(() => _summaryExpanded = !_summaryExpanded),
      borderRadius: BorderRadius.circular(10),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: (hasFailure ? palette.danger : palette.accent).withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: (hasFailure ? palette.danger : palette.accent).withValues(alpha: 0.35),
          ),
        ),
        child: Row(
          children: [
            Icon(
              hasFailure ? Icons.warning_amber_rounded : Icons.check_circle_outline_rounded,
              size: 16,
              color: hasFailure ? palette.danger : palette.accent,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                label,
                style: GoogleFonts.inter(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: palette.text,
                ),
              ),
            ),
            Icon(
              _summaryExpanded ? Icons.expand_less_rounded : Icons.expand_more_rounded,
              size: 18,
              color: palette.muted,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildChecksStrip(AppPalette palette, List<PlanCheckResult> checks) {
    return Wrap(
      spacing: 6,
      runSpacing: 4,
      children: checks.take(8).map((c) {
        final color = c.status == 'passed'
            ? palette.accent
            : (c.status == 'failed' ? palette.danger : palette.muted);
        return Tooltip(
          message: c.detail,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Text(
              '${c.type}: ${c.status}',
              style: GoogleFonts.inter(fontSize: 10.5, fontWeight: FontWeight.w600, color: color),
            ),
          ),
        );
      }).toList(),
    );
  }

  Widget _buildControlsBar(
    BuildContext context,
    PlanningProvider pp,
    AppPalette palette,
    PlanModel plan,
  ) {
    final auth = context.read<AuthProvider>();
    final token = auth.user?.token;
    final userId = auth.user?.userId ?? 'anonymous';

    return Wrap(
      spacing: 8,
      runSpacing: 6,
      alignment: WrapAlignment.end,
      children: [
        OutlinedButton.icon(
          onPressed: () {
            HapticFeedback.lightImpact();
            _showAddStepDialog(context, pp);
          },
          icon: Icon(Icons.add_rounded, size: 15, color: palette.accent),
          label: const Text('Add step'),
          style: OutlinedButton.styleFrom(
            side: BorderSide(color: palette.border),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          ),
        ),
        if (plan.runState == PlanRunState.draft)
          ElevatedButton.icon(
            onPressed: () {
              HapticFeedback.mediumImpact();
              pp.approvePlan(userId, token);
            },
            icon: const Icon(Icons.play_arrow_rounded, size: 16),
            label: const Text('Run plan'),
            style: ElevatedButton.styleFrom(
              backgroundColor: palette.buttonBg,
              foregroundColor: palette.buttonFg,
              elevation: 0,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            ),
          ),
        if (plan.runState == PlanRunState.running) ...[
          OutlinedButton.icon(
            onPressed: () => pp.pausePlan(token),
            icon: const Icon(Icons.pause_rounded, size: 15),
            label: const Text('Pause'),
          ),
          OutlinedButton.icon(
            onPressed: () => pp.stopPlan(token),
            icon: Icon(Icons.stop_rounded, size: 15, color: palette.danger),
            label: Text('Stop', style: TextStyle(color: palette.danger)),
          ),
        ],
        if (plan.runState == PlanRunState.paused) ...[
          ElevatedButton.icon(
            onPressed: () => pp.resumePlan(token),
            icon: const Icon(Icons.play_arrow_rounded, size: 16),
            label: const Text('Resume'),
            style: ElevatedButton.styleFrom(
              backgroundColor: palette.buttonBg,
              foregroundColor: palette.buttonFg,
              elevation: 0,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            ),
          ),
          OutlinedButton.icon(
            onPressed: () => pp.stopPlan(token),
            icon: Icon(Icons.stop_rounded, size: 15, color: palette.danger),
            label: Text('Stop', style: TextStyle(color: palette.danger)),
          ),
        ],
      ],
    );
  }

  Future<void> _showAddStepDialog(BuildContext context, PlanningProvider pp) async {
    final titleController = TextEditingController();
    final descController = TextEditingController();
    final palette = AppPalette.of(context);

    await showDialog(
      context: context,
      builder: (ctx) => AppModalCard(
        maxWidth: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Add step',
              style: GoogleFonts.inter(
                fontSize: 16,
                fontWeight: FontWeight.w600,
                color: palette.text,
              ),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: titleController,
              style: GoogleFonts.inter(color: palette.text, fontSize: 14),
              decoration: InputDecoration(
                labelText: 'Title',
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: descController,
              style: GoogleFonts.inter(color: palette.text, fontSize: 14),
              decoration: InputDecoration(
                labelText: 'Details',
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
              ),
            ),
            const SizedBox(height: 16),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('Cancel'),
                ),
                const SizedBox(width: 8),
                ElevatedButton(
                  onPressed: () {
                    if (titleController.text.trim().isNotEmpty) {
                      pp.addStep(
                        PlanStep(
                          id: 'manual_${DateTime.now().millisecondsSinceEpoch}',
                          title: titleController.text.trim(),
                          description: descController.text.trim(),
                        ),
                      );
                    }
                    Navigator.pop(ctx);
                  },
                  child: const Text('Add'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
    titleController.dispose();
    descController.dispose();
  }
}

class _TabPill extends StatelessWidget {
  final String label;
  final bool active;
  final AppPalette palette;
  final VoidCallback onTap;

  const _TabPill({
    required this.label,
    required this.active,
    required this.palette,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
        decoration: BoxDecoration(
          color: active ? palette.accent.withValues(alpha: 0.16) : Colors.transparent,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: active ? palette.accent : palette.border),
        ),
        child: Text(
          label,
          style: GoogleFonts.inter(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: active ? palette.accent : palette.muted,
          ),
        ),
      ),
    );
  }
}

class _StepItem extends StatefulWidget {
  final PlanStep step;
  final String planId;
  final bool isDraft;
  final bool canRetryOrSkip;

  const _StepItem({
    super.key,
    required this.step,
    required this.planId,
    required this.isDraft,
    required this.canRetryOrSkip,
  });

  @override
  State<_StepItem> createState() => _StepItemState();
}

class _StepItemState extends State<_StepItem> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final step = widget.step;
    final isRunning =
        step.status == PlanStepStatus.running || step.status == PlanStepStatus.retrying;
    final pp = context.read<PlanningProvider>();
    final token = context.read<AuthProvider>().user?.token;

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: palette.background,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: step.status == PlanStepStatus.failed
              ? palette.danger.withValues(alpha: 0.5)
              : (isRunning ? palette.accent.withValues(alpha: 0.5) : palette.border),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _buildStatusIcon(palette, step),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      step.title,
                      style: GoogleFonts.inter(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: isRunning ? palette.accent : palette.text,
                      ),
                    ),
                    if (step.description.isNotEmpty)
                      Text(
                        step.description,
                        style: GoogleFonts.inter(fontSize: 11.5, color: palette.muted),
                        maxLines: _expanded ? 6 : 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                  ],
                ),
              ),
              IconButton(
                onPressed: () => setState(() => _expanded = !_expanded),
                icon: Icon(
                  _expanded ? Icons.expand_less_rounded : Icons.expand_more_rounded,
                  size: 16,
                  color: palette.muted,
                ),
                constraints: const BoxConstraints(minWidth: 26, minHeight: 26),
                padding: EdgeInsets.zero,
              ),
              if (widget.isDraft) _buildMenu(context, palette, pp, step),
            ],
          ),
          const SizedBox(height: 5),
          Wrap(
            spacing: 5,
            runSpacing: 4,
            children: [
              AppPill(label: step.role),
              AppPill(label: step.status.label),
              if (step.dependsOn.isNotEmpty)
                AppPill(label: 'after: ${step.dependsOn.join(", ")}'),
              if (step.expectedFiles.isNotEmpty)
                AppPill(label: '${step.expectedFiles.length} file(s)'),
            ],
          ),
          if (step.approach != null && step.approach!.isNotEmpty) ...[
            const SizedBox(height: 5),
            Text(
              'Approach: ${step.approach}',
              style: GoogleFonts.inter(fontSize: 11.5, color: palette.accent),
            ),
          ],
          if (step.error != null && step.error!.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              step.error!,
              style: GoogleFonts.inter(fontSize: 11.5, color: palette.danger),
            ),
          ],
          if (widget.canRetryOrSkip && step.status == PlanStepStatus.failed) ...[
            const SizedBox(height: 6),
            Row(
              children: [
                TextButton.icon(
                  onPressed: () => pp.retryStep(step.id, token),
                  icon: const Icon(Icons.refresh_rounded, size: 14),
                  label: const Text('Retry'),
                ),
                TextButton.icon(
                  onPressed: () => pp.skipStep(step.id, token),
                  icon: const Icon(Icons.skip_next_rounded, size: 14),
                  label: const Text('Skip'),
                ),
              ],
            ),
          ],
          if (_expanded) ...[
            if (step.attempts.isNotEmpty) ...[
              const SizedBox(height: 6),
              for (final att in step.attempts)
                Text(
                  'Attempt ${att.attempt} (${att.status}): ${att.approach}'
                  '${att.error != null ? " — ${att.error}" : ""}',
                  style: GoogleFonts.jetBrainsMono(fontSize: 10.5, color: palette.muted),
                ),
            ],
            if (step.logs != null && step.logs!.isNotEmpty) ...[
              const SizedBox(height: 6),
              for (final log in step.logs!)
                Text(
                  log,
                  style: GoogleFonts.jetBrainsMono(fontSize: 10.5, color: palette.muted),
                ),
            ],
            if (step.diff != null && step.diff!.isNotEmpty) ...[
              const SizedBox(height: 6),
              DiffViewer(diff: step.diff!, isDark: palette.isDark),
            ],
          ],
        ],
      ),
    );
  }

  Widget _buildMenu(
    BuildContext context,
    AppPalette palette,
    PlanningProvider pp,
    PlanStep step,
  ) {
    return PopupMenuButton<String>(
      icon: Icon(Icons.more_horiz_rounded, size: 16, color: palette.muted),
      color: palette.surface,
      onSelected: (value) {
        if (value == 'edit') {
          _showEditDialog(context, palette, pp, step);
        } else if (value == 'delete') {
          final err = pp.removeStep(step.id);
          if (err != null && context.mounted) {
            ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(err)));
          }
        }
      },
      itemBuilder: (_) => const [
        PopupMenuItem(value: 'edit', child: Text('Edit')),
        PopupMenuItem(value: 'delete', child: Text('Delete')),
      ],
    );
  }

  Future<void> _showEditDialog(
    BuildContext context,
    AppPalette palette,
    PlanningProvider pp,
    PlanStep step,
  ) async {
    final titleCtrl = TextEditingController(text: step.title);
    final descCtrl = TextEditingController(text: step.description);
    await showDialog(
      context: context,
      builder: (ctx) => AppModalCard(
        maxWidth: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Edit step', style: GoogleFonts.inter(fontSize: 15, fontWeight: FontWeight.w600, color: palette.text)),
            const SizedBox(height: 12),
            TextField(controller: titleCtrl, decoration: const InputDecoration(labelText: 'Title')),
            const SizedBox(height: 10),
            TextField(controller: descCtrl, decoration: const InputDecoration(labelText: 'Description')),
            const SizedBox(height: 14),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
                const SizedBox(width: 8),
                ElevatedButton(
                  onPressed: () {
                    pp.updateStep(step.id, title: titleCtrl.text, description: descCtrl.text);
                    Navigator.pop(ctx);
                  },
                  child: const Text('Save'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
    titleCtrl.dispose();
    descCtrl.dispose();
  }

  Widget _buildStatusIcon(AppPalette palette, PlanStep step) {
    return switch (step.status) {
      PlanStepStatus.pending => Container(
          width: 16,
          height: 16,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(color: palette.border, width: 2),
          ),
        ),
      PlanStepStatus.running || PlanStepStatus.retrying => SizedBox(
          width: 16,
          height: 16,
          child: CircularProgressIndicator(strokeWidth: 2, color: palette.accent),
        ),
      PlanStepStatus.completed =>
        Icon(Icons.check_circle_rounded, color: palette.accent, size: 18),
      PlanStepStatus.failed =>
        Icon(Icons.error_outline_rounded, color: palette.danger, size: 18),
      PlanStepStatus.skipped =>
        Icon(Icons.skip_next_rounded, color: palette.muted, size: 18),
    };
  }
}
