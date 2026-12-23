import 'dart:math' as math;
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

/// Restrained plan timeline matching the `AppPalette` reading system.
class PlanningTimeline extends StatelessWidget {
  const PlanningTimeline({super.key});

  @override
  Widget build(BuildContext context) {
    final pp = context.watch<PlanningProvider>();
    final chatState = context.select<ChatProvider, ({String? chatId, bool isPlanMode})>(
      (cp) => (chatId: cp.currentChatId, isPlanMode: cp.isMissionMode),
    );
    final palette = AppPalette.of(context);

    if (!pp.hasActivePlan) return const SizedBox.shrink();

    final plan = pp.currentPlan!;
    final isProcessing = plan.steps.any((s) => s.status == PlanStepStatus.running);
    final matchesChat =
        plan.chatId == null || plan.chatId == chatState.chatId;
    final isActiveForMode =
        chatState.isPlanMode || (plan.isApproved && isProcessing);
    if (!matchesChat || !isActiveForMode) {
      return const SizedBox.shrink();
    }
    final isMobile = MediaQuery.sizeOf(context).width < 700;

    if (isMobile) {
      return _buildMobileSummaryPill(context, palette, plan, isProcessing);
    }

    return AppCard(
      radius: 16,
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      padding: const EdgeInsets.all(16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildHeader(context, pp, palette, plan, isProcessing),
          const SizedBox(height: 12),
          Divider(color: palette.border, height: 1),
          const SizedBox(height: 14),
          ReorderableListView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: plan.steps.length,
            onReorderItem: (oldIndex, newIndex) => pp.reorderSteps(oldIndex, newIndex),
            itemBuilder: (context, index) {
              final step = plan.steps[index];
              return _StepItem(
                key: ValueKey(step.id),
                step: step,
                index: index,
                isLast: index == plan.steps.length - 1,
              );
            },
          ),
          const SizedBox(height: 12),
          _buildFooterActions(context, pp, palette, plan),
        ],
      ),
    );
  }

  Widget _buildHeader(
    BuildContext context,
    PlanningProvider pp,
    AppPalette palette,
    PlanModel plan,
    bool isProcessing,
  ) {
    return Row(
      children: [
        Container(
          width: 34,
          height: 34,
          decoration: BoxDecoration(
            color: palette.chipSurface,
            shape: BoxShape.circle,
            border: Border.all(color: palette.border),
          ),
          child: Icon(Icons.flag_outlined, size: 17, color: palette.accent),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text(
                    'Execution plan',
                    style: GoogleFonts.inter(
                      fontWeight: FontWeight.w600,
                      fontSize: 12.5,
                      color: palette.muted,
                    ),
                  ),
                  if (isProcessing) ...[
                    const SizedBox(width: 8),
                    const AppPill(label: 'Running'),
                  ],
                ],
              ),
              const SizedBox(height: 2),
              Text(
                plan.goal,
                style: GoogleFonts.inter(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: palette.text,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
        ),
        IconButton(
          onPressed: () {
            HapticFeedback.mediumImpact();
            pp.clearActivePlan();
          },
          icon: Icon(Icons.close_rounded, color: palette.muted, size: 18),
          tooltip: 'Dismiss plan',
        ),
      ],
    );
  }

  Widget _buildFooterActions(
    BuildContext context,
    PlanningProvider pp,
    AppPalette palette,
    PlanModel plan,
  ) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.end,
      children: [
        OutlinedButton.icon(
          onPressed: () {
            HapticFeedback.lightImpact();
            _showAddStepDialog(context, pp);
          },
          icon: Icon(Icons.add_rounded, size: 16, color: palette.accent),
          label: Text(
            'Add step',
            style: GoogleFonts.inter(
              fontWeight: FontWeight.w500,
              fontSize: 13,
              color: palette.text,
            ),
          ),
          style: OutlinedButton.styleFrom(
            side: BorderSide(color: palette.border),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          ),
        ),
        if (!plan.isApproved) ...[
          const SizedBox(width: 10),
          ElevatedButton.icon(
            onPressed: () {
              HapticFeedback.mediumImpact();
              final auth = context.read<AuthProvider>();
              pp.approvePlan(auth.user?.userId ?? 'anonymous', auth.user?.token);
            },
            icon: const Icon(Icons.play_arrow_rounded, size: 17),
            label: Text(
              'Run plan',
              style: GoogleFonts.inter(
                fontWeight: FontWeight.w600,
                fontSize: 13,
              ),
            ),
            style: ElevatedButton.styleFrom(
              backgroundColor: palette.buttonBg,
              foregroundColor: palette.buttonFg,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              elevation: 0,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            ),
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
                labelStyle: GoogleFonts.inter(color: palette.muted),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: palette.border),
                ),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: descController,
              style: GoogleFonts.inter(color: palette.text, fontSize: 14),
              decoration: InputDecoration(
                labelText: 'Details',
                labelStyle: GoogleFonts.inter(color: palette.muted),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: palette.border),
                ),
              ),
            ),
            const SizedBox(height: 18),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: Text('Cancel', style: GoogleFonts.inter(color: palette.muted)),
                ),
                const SizedBox(width: 8),
                ElevatedButton(
                  onPressed: () {
                    if (titleController.text.isNotEmpty) {
                      pp.addStep(
                        PlanStep(
                          id: 'manual_${DateTime.now().millisecondsSinceEpoch}',
                          title: titleController.text,
                          description: descController.text,
                        ),
                      );
                    }
                    Navigator.pop(ctx);
                  },
                  style: ElevatedButton.styleFrom(
                    backgroundColor: palette.buttonBg,
                    foregroundColor: palette.buttonFg,
                    elevation: 0,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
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

  Widget _buildMobileSummaryPill(
    BuildContext context,
    AppPalette palette,
    PlanModel plan,
    bool isProcessing,
  ) {
    final completedCount =
        plan.steps.where((s) => s.status == PlanStepStatus.completed).length;
    final progress =
        plan.steps.isNotEmpty ? completedCount / plan.steps.length : 0.0;

    return AppCard(
      radius: 16,
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 4),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      onTap: () {
        HapticFeedback.selectionClick();
        _showMobileCockpitSheet(context, palette, plan);
      },
      child: Row(
        children: [
          SizedBox(
            width: 22,
            height: 22,
            child: CircularProgressIndicator(
              value: progress,
              strokeWidth: 2.5,
              backgroundColor: palette.border,
              valueColor: AlwaysStoppedAnimation(palette.accent),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'Plan · ${(progress * 100).toInt()}%',
                  style: GoogleFonts.inter(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: palette.accent,
                  ),
                ),
                Text(
                  plan.goal,
                  style: GoogleFonts.inter(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w500,
                    color: palette.text,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          Icon(Icons.chevron_right_rounded, size: 18, color: palette.muted),
        ],
      ),
    );
  }

  void _showMobileCockpitSheet(
    BuildContext context,
    AppPalette palette,
    PlanModel plan,
  ) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: palette.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) {
        return SizedBox(
          height: MediaQuery.sizeOf(context).height * 0.82,
          child: Column(
            children: [
              const SizedBox(height: 10),
              Container(
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                  color: palette.border,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 8, 10),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        plan.goal,
                        style: GoogleFonts.inter(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          color: palette.text,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    IconButton(
                      icon: Icon(Icons.close_rounded, color: palette.muted),
                      onPressed: () => Navigator.pop(ctx),
                    ),
                  ],
                ),
              ),
              Divider(color: palette.border, height: 1),
              Expanded(
                child: ListView.builder(
                  padding: const EdgeInsets.all(16),
                  itemCount: plan.steps.length,
                  itemBuilder: (_, index) {
                    return _StepItem(
                      step: plan.steps[index],
                      index: index,
                      isLast: index == plan.steps.length - 1,
                    );
                  },
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class FlatConnectorPainter extends CustomPainter {
  final bool isActive;
  final bool isCompleted;
  final bool isFailed;
  final AppPalette palette;

  FlatConnectorPainter({
    required this.isActive,
    required this.isCompleted,
    required this.isFailed,
    required this.palette,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..strokeWidth = 2.0
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke
      ..color = isFailed
          ? palette.danger
          : ((isCompleted || isActive) ? palette.accent : palette.border);

    if (isActive) {
      double startY = 0;
      while (startY < size.height) {
        canvas.drawLine(
          Offset(size.width / 2, startY),
          Offset(size.width / 2, math.min(startY + 4, size.height)),
          paint,
        );
        startY += 8;
      }
    } else {
      canvas.drawLine(
        Offset(size.width / 2, 0),
        Offset(size.width / 2, size.height),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant FlatConnectorPainter oldDelegate) {
    return oldDelegate.isActive != isActive ||
        oldDelegate.isCompleted != isCompleted ||
        oldDelegate.isFailed != isFailed ||
        oldDelegate.palette != palette;
  }
}

class _StepItem extends StatefulWidget {
  final PlanStep step;
  final int index;
  final bool isLast;

  const _StepItem({
    super.key,
    required this.step,
    required this.index,
    required this.isLast,
  });

  @override
  State<_StepItem> createState() => _StepItemState();
}

class _StepItemState extends State<_StepItem> {
  bool _showDiff = false;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final step = widget.step;
    final isRunning = step.status == PlanStepStatus.running;
    final isCompleted = step.status == PlanStepStatus.completed;
    final isFailed = step.status == PlanStepStatus.failed;

    return AppCard(
      radius: 16,
      elevated: isRunning,
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      borderColor: isRunning
          ? palette.accent.withValues(alpha: 0.45)
          : palette.border,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Column(
            children: [
              _buildStatusIcon(palette, step),
              if (!widget.isLast)
                SizedBox(
                  width: 22,
                  height: 36,
                  child: CustomPaint(
                    painter: FlatConnectorPainter(
                      isActive: isRunning,
                      isCompleted: isCompleted,
                      isFailed: isFailed,
                      palette: palette,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        step.title,
                        style: GoogleFonts.inter(
                          fontWeight: FontWeight.w600,
                          fontSize: 14,
                          color: isRunning ? palette.accent : palette.text,
                        ),
                      ),
                    ),
                    _buildStepActions(context, palette, step),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  step.description,
                  style: GoogleFonts.inter(
                    fontSize: 12.5,
                    color: palette.muted,
                  ),
                ),
                if (step.diff != null && step.diff!.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  TextButton.icon(
                    onPressed: () => setState(() => _showDiff = !_showDiff),
                    icon: Icon(
                      _showDiff ? Icons.unfold_less_rounded : Icons.unfold_more_rounded,
                      size: 16,
                      color: palette.accent,
                    ),
                    label: Text(
                      _showDiff ? 'Hide diff' : 'Review changes',
                      style: GoogleFonts.inter(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: palette.accent,
                      ),
                    ),
                  ),
                  if (_showDiff) ...[
                    const SizedBox(height: 8),
                    DiffViewer(diff: step.diff!, isDark: palette.isDark),
                  ],
                ],
                if (step.logs != null && step.logs!.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: palette.background,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: palette.border),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: step.logs!
                          .map(
                            (log) => Padding(
                              padding: const EdgeInsets.only(bottom: 3),
                              child: Text(
                                log,
                                style: GoogleFonts.jetBrainsMono(
                                  fontSize: 11,
                                  color: palette.muted,
                                ),
                              ),
                            ),
                          )
                          .toList(),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStepActions(
    BuildContext context,
    AppPalette palette,
    PlanStep step,
  ) {
    final pp = context.read<PlanningProvider>();
    return PopupMenuButton<String>(
      icon: Icon(Icons.more_horiz_rounded, size: 18, color: palette.muted),
      color: palette.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: palette.border),
      ),
      onSelected: (value) {
        if (value == 'edit') {
          _showEditStepDialog(context, palette, pp, step);
        } else if (value == 'delete') {
          pp.removeStep(step.id);
        }
      },
      itemBuilder: (_) => [
        PopupMenuItem(
          value: 'edit',
          child: Row(
            children: [
              Icon(Icons.edit_outlined, size: 16, color: palette.text),
              const SizedBox(width: 8),
              Text('Edit', style: GoogleFonts.inter(color: palette.text, fontSize: 13)),
            ],
          ),
        ),
        PopupMenuItem(
          value: 'delete',
          child: Row(
            children: [
              Icon(Icons.delete_outline_rounded, size: 16, color: palette.danger),
              const SizedBox(width: 8),
              Text('Delete', style: GoogleFonts.inter(color: palette.danger, fontSize: 13)),
            ],
          ),
        ),
      ],
    );
  }

  Future<void> _showEditStepDialog(
    BuildContext context,
    AppPalette palette,
    PlanningProvider pp,
    PlanStep step,
  ) async {
    final titleController = TextEditingController(text: step.title);
    final descController = TextEditingController(text: step.description);

    await showDialog(
      context: context,
      builder: (ctx) => AppModalCard(
        maxWidth: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Edit step',
              style: GoogleFonts.inter(
                color: palette.text,
                fontSize: 16,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: titleController,
              style: GoogleFonts.inter(color: palette.text, fontSize: 14),
              decoration: InputDecoration(
                labelText: 'Title',
                labelStyle: GoogleFonts.inter(color: palette.muted),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: palette.border),
                ),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: descController,
              style: GoogleFonts.inter(color: palette.text, fontSize: 14),
              decoration: InputDecoration(
                labelText: 'Description',
                labelStyle: GoogleFonts.inter(color: palette.muted),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: palette.border),
                ),
              ),
            ),
            const SizedBox(height: 18),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: Text('Cancel', style: GoogleFonts.inter(color: palette.muted)),
                ),
                const SizedBox(width: 8),
                ElevatedButton(
                  onPressed: () {
                    pp.updateStep(
                      step.id,
                      title: titleController.text,
                      description: descController.text,
                    );
                    Navigator.pop(ctx);
                  },
                  style: ElevatedButton.styleFrom(
                    backgroundColor: palette.buttonBg,
                    foregroundColor: palette.buttonFg,
                    elevation: 0,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  child: const Text('Save'),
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

  Widget _buildStatusIcon(AppPalette palette, PlanStep step) {
    return switch (step.status) {
      PlanStepStatus.pending => Container(
          width: 20,
          height: 20,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(color: palette.border, width: 2),
            color: palette.surface,
          ),
        ),
      PlanStepStatus.running => SizedBox(
          width: 20,
          height: 20,
          child: CircularProgressIndicator(
            strokeWidth: 2,
            color: palette.accent,
          ),
        ),
      PlanStepStatus.completed =>
        Icon(Icons.check_circle_rounded, color: palette.accent, size: 22),
      PlanStepStatus.failed =>
        Icon(Icons.error_outline_rounded, color: palette.danger, size: 22),
    };
  }
}
