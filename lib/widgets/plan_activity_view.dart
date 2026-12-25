import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';
import '../models/plan_model.dart';
import '../providers/auth_provider.dart';
import '../providers/planning_provider.dart';
import '../theme/app_palette.dart';
import '../theme/motion.dart';
import 'design/bouncy_popup_menu.dart';
import 'plan_file_panel.dart';

/// Ordered assistant activity blocks with no outer card (ChatGPT/Claude style):
/// 1. Status line (muted 14px + chevron)
/// 2. Intro sentence
/// 3. Activity group (open while running / on failure, collapsed when finished)
/// 4. Final answer in Markdown
/// 5. File cards (max 540px, hover actions on desktop, always visible on touch)
/// 6. "Download all" ZIP button (when 2+ files)
class PlanActivityView extends StatefulWidget {
  final Map<String, dynamic> initialPlanData;

  const PlanActivityView({
    super.key,
    required this.initialPlanData,
  });

  @override
  State<PlanActivityView> createState() => _PlanActivityViewState();
}

class _PlanActivityViewState extends State<PlanActivityView> {
  bool _statusExpanded = false;
  bool? _activityExpandedOverride;
  final Set<String> _expandedErrors = {};

  PlanModel _resolvePlan(PlanningProvider? pp) {
    final fallback = PlanModel.fromJson(widget.initialPlanData);
    if (pp?.currentPlan != null && pp!.currentPlan!.id == fallback.id) {
      return pp.currentPlan!;
    }
    return fallback;
  }

  String _formatElapsed(double seconds) {
    final s = seconds.round();
    if (s < 60) return '${s}s';
    final m = s ~/ 60;
    return '${m}m ${(s % 60).toString().padLeft(2, '0')}s';
  }

  ({String? userId, String? token}) _authInfo(BuildContext context) {
    try {
      final user = context.read<AuthProvider>().user;
      return (userId: user?.userId, token: user?.token);
    } on ProviderNotFoundException catch (_) {
      return (userId: null, token: null);
    }
  }

  void _ensureActive(PlanningProvider pp, PlanModel plan, String? token) {
    if (pp.currentPlan?.id != plan.id) {
      pp.setCurrentPlan(plan);
      if (token != null && token.isNotEmpty) {
        pp.fetchProjectFiles(plan.id, token: token);
      }
    }
  }

  String _fileTypeLabel(String path) {
    final dot = path.lastIndexOf('.');
    final ext = (dot != -1 && dot < path.length - 1)
        ? path.substring(dot + 1).toUpperCase()
        : 'FILE';
    if ({'MD', 'TXT', 'PDF', 'DOC', 'DOCX'}.contains(ext)) {
      return 'Document · $ext';
    }
    return 'Code · $ext';
  }

  String _displayName(String path) {
    final base = path.split('/').last;
    final dot = base.lastIndexOf('.');
    final stem = dot > 0 ? base.substring(0, dot) : base;
    return stem.replaceAll('_', ' ');
  }

  IconData _fileIcon(String path) {
    final lower = path.toLowerCase();
    if (lower.endsWith('.md') || lower.endsWith('.txt')) {
      return Icons.description_outlined;
    }
    if (lower.endsWith('.json') || lower.endsWith('.yaml') || lower.endsWith('.yml')) {
      return Icons.data_object_rounded;
    }
    return Icons.code_rounded;
  }

  Future<void> _openFileViewer(
    BuildContext context,
    PlanningProvider? pp,
    PlanModel plan,
    String? initialPath,
  ) async {
    final auth = _authInfo(context);
    if (pp != null) {
      _ensureActive(pp, plan, auth.token);
      if (initialPath != null) pp.selectFile(initialPath);
      if (auth.token != null && auth.token!.isNotEmpty) {
        pp.fetchProjectFiles(plan.id, token: auth.token);
      }
    }
    final isDesktop = MediaQuery.sizeOf(context).width >= 960;
    final palette = AppPalette.of(context);

    if (isDesktop) {
      await showGeneralDialog(
        context: context,
        barrierDismissible: true,
        barrierLabel: 'Close files',
        barrierColor: Colors.black54,
        transitionDuration: AppMotion.duration(context, AppMotion.quick),
        pageBuilder: (ctx, _, _) => Align(
          alignment: Alignment.centerRight,
          child: Material(
            color: palette.background,
            child: SizedBox(
              width: 500,
              height: double.infinity,
              child: SafeArea(
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 10, 8, 8),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              initialPath ?? plan.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: GoogleFonts.inter(
                                fontSize: 14.5,
                                fontWeight: FontWeight.w600,
                                color: palette.text,
                              ),
                            ),
                          ),
                          IconButton(
                            onPressed: () => Navigator.pop(ctx),
                            icon: Icon(Icons.close_rounded, color: palette.muted),
                          ),
                        ],
                      ),
                    ),
                    const Expanded(
                      child: Padding(
                        padding: EdgeInsets.fromLTRB(12, 0, 12, 12),
                        child: PlanFilePanel(),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      return;
    }

    await Navigator.of(context).push(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (ctx) => Scaffold(
          backgroundColor: palette.background,
          appBar: AppBar(
            backgroundColor: palette.surface,
            title: Text(
              initialPath?.split('/').last ?? 'Files',
              style: GoogleFonts.inter(fontSize: 15, fontWeight: FontWeight.w600),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          body: const Padding(
            padding: EdgeInsets.all(12),
            child: PlanFilePanel(),
          ),
        ),
      ),
    );
  }

  Future<void> _showEditStepDialog(
    BuildContext context,
    PlanningProvider pp,
    PlanStep step,
  ) async {
    final titleCtrl = TextEditingController(text: step.title);
    final descCtrl = TextEditingController(text: step.description);
    await showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppPalette.of(ctx).surface,
        title: const Text('Edit step'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: titleCtrl,
                decoration: const InputDecoration(labelText: 'Title'),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: descCtrl,
                minLines: 1,
                maxLines: 3,
                decoration: const InputDecoration(labelText: 'Description'),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () {
              pp.updateStep(
                step.id,
                title: titleCtrl.text.trim(),
                description: descCtrl.text.trim(),
              );
              Navigator.pop(ctx);
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
    titleCtrl.dispose();
    descCtrl.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final fallbackId = widget.initialPlanData['id']?.toString();
    // Only rebuild this bubble when the active plan matching this bubble's ID updates.
    bool isMatchingActive = false;
    PlanningProvider? pp;
    try {
      isMatchingActive = context.select<PlanningProvider, bool>(
        (p) => p.currentPlan?.id == fallbackId,
      );
      if (isMatchingActive) {
        context.select<PlanningProvider, (int, int, int, String?)>(
          (p) => (
            p.currentPlan?.seq ?? 0,
            p.elapsedSeconds,
            p.projectFiles.length,
            p.currentPlan?.runState.wireValue,
          ),
        );
      }
      pp = context.read<PlanningProvider>();
    } on ProviderNotFoundException catch (_) {}

    final plan = _resolvePlan(pp);
    final auth = _authInfo(context);
    final files = (pp?.currentPlan?.id == plan.id && pp!.projectFiles.isNotEmpty)
        ? pp.projectFiles
        : plan.files;
    final hasFailure = plan.steps.any((s) => s.status == PlanStepStatus.failed);
    final isRunning = plan.runState == PlanRunState.running;
    final isPaused = plan.runState == PlanRunState.paused;
    final isDraft = plan.runState == PlanRunState.draft;
    final isFinished = plan.runState.isFinished;

    final total = plan.steps.length;
    final doneCount = plan.steps
        .where((s) =>
            s.status == PlanStepStatus.completed ||
            s.status == PlanStepStatus.skipped)
        .length;
    final activeIdx = plan.steps.indexWhere((s) =>
        s.status == PlanStepStatus.running ||
        s.status == PlanStepStatus.retrying);
    final stepNum = activeIdx != -1
        ? activeIdx + 1
        : (doneCount < total ? doneCount + 1 : total);
    final elapsed = pp?.currentPlan?.id == plan.id
        ? _formatElapsed(pp!.elapsedSeconds.toDouble())
        : _formatElapsed(plan.elapsedS);

    // 1. Status line summary (concise stage label, never raw reasoning)
    final statusLabel = isDraft
        ? 'Plan ready for review'
        : isRunning
            ? 'Step $stepNum of $total · $elapsed'
            : isPaused
                ? 'Paused at step $stepNum of $total · $elapsed'
                : (plan.summary.isNotEmpty
                    ? plan.summary
                    : '${plan.runState.label} $doneCount step${doneCount == 1 ? '' : 's'} · $elapsed');

    final defaultActivityOpen = isRunning || isPaused || hasFailure;
    final activityOpen = _activityExpandedOverride ?? defaultActivityOpen;

    // Only build real activity rows from things that actually happened
    final activityRows = _buildRealActivityRows(plan, files);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        // 1. Status line (muted 14px + chevron)
        Row(
          children: [
            Expanded(
              child: Semantics(
                button: true,
                expanded: _statusExpanded,
                child: InkWell(
                  borderRadius: BorderRadius.circular(6),
                  onTap: () => setState(() => _statusExpanded = !_statusExpanded),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Flexible(
                          child: Text(
                            statusLabel,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: GoogleFonts.inter(
                              fontSize: 14,
                              fontWeight: FontWeight.w400,
                              color: hasFailure && isFinished
                                  ? palette.danger
                                  : palette.muted,
                            ).copyWith(
                              fontFeatures: const [FontFeature.tabularFigures()],
                            ),
                          ),
                        ),
                        const SizedBox(width: 4),
                        Icon(
                          _statusExpanded
                              ? Icons.keyboard_arrow_down_rounded
                              : Icons.chevron_right_rounded,
                          size: 16,
                          color: palette.muted,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            if (pp != null && (isRunning || isPaused))
              TextButton.icon(
                onPressed: () {
                  _ensureActive(pp!, plan, auth.token);
                  if (isPaused) {
                    pp.resumePlan(auth.token);
                  } else {
                    pp.pausePlan(auth.token);
                  }
                },
                icon: Icon(
                  isPaused ? Icons.play_arrow_rounded : Icons.pause_rounded,
                  size: 15,
                  color: palette.accent,
                ),
                label: Text(
                  isPaused ? 'Resume' : 'Pause',
                  style: GoogleFonts.inter(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: palette.accent,
                  ),
                ),
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  minimumSize: const Size(44, 44),
                  tapTargetSize: MaterialTapTargetSize.padded,
                ),
              ),
          ],
        ),
        if (_statusExpanded) ...[
          const SizedBox(height: 4),
          Text(
            _stageSummary(plan, doneCount, total, files.length, elapsed),
            style: GoogleFonts.inter(
              fontSize: 13,
              height: 1.4,
              color: palette.muted,
            ),
          ),
        ],

        // 2. Intro sentence
        const SizedBox(height: 10),
        Text(
          plan.goal,
          style: GoogleFonts.inter(
            fontSize: 14.5,
            height: 1.45,
            color: palette.text,
          ),
        ),

        // Draft review: wrapping success criteria + numbered steps + Run / Edit
        if (isDraft) ...[
          const SizedBox(height: 10),
          _buildDraftReview(context, pp, plan, auth, palette),
        ],

        // Paused-after-3-attempts recovery notice
        if (isPaused && plan.pausedInfo != null) ...[
          const SizedBox(height: 10),
          _buildPausedRecovery(pp, plan, auth.token, palette),
        ],

        // 3. Activity group (only real actions)
        if (!isDraft && activityRows.isNotEmpty) ...[
          const SizedBox(height: 12),
          Semantics(
            button: true,
            expanded: activityOpen,
            child: InkWell(
              borderRadius: BorderRadius.circular(6),
              onTap: () =>
                  setState(() => _activityExpandedOverride = !activityOpen),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: Text(
                        _activityGroupHeader(files.length, plan),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GoogleFonts.inter(
                          fontSize: 13.5,
                          color: hasFailure ? palette.danger : palette.muted,
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                    Icon(
                      activityOpen
                          ? Icons.keyboard_arrow_down_rounded
                          : Icons.chevron_right_rounded,
                      size: 16,
                      color: palette.muted,
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (activityOpen) ...[
            const SizedBox(height: 6),
            Container(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: palette.border, width: 1),
              ),
              clipBehavior: Clip.antiAlias,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var i = 0; i < activityRows.length; i++) ...[
                    if (i > 0) Divider(height: 1, color: palette.border),
                    _buildActivityRow(
                      context,
                      pp,
                      plan,
                      activityRows[i],
                      auth.token,
                      palette,
                    ),
                  ],
                ],
              ),
            ),
          ],
        ],

        // 4. Final answer in Markdown
        if (isFinished) ...[
          const SizedBox(height: 12),
          MarkdownBody(
            data: _finalMarkdown(plan, files),
            styleSheet: MarkdownStyleSheet(
              p: GoogleFonts.inter(
                fontSize: 14.5,
                height: 1.5,
                color: palette.text,
              ),
              listBullet: GoogleFonts.inter(fontSize: 14.5, color: palette.text),
              code: GoogleFonts.jetBrainsMono(
                fontSize: 12.5,
                color: palette.text,
                backgroundColor: palette.inlineCodeBg,
              ),
            ),
          ),
        ],

        // 5. File cards (max 540px wide)
        if (files.isNotEmpty) ...[
          const SizedBox(height: 12),
          for (final file in files)
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 540),
              child: Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: _FileCard(
                  file: file,
                  displayName: _displayName(file.path),
                  typeLabel: _fileTypeLabel(file.path),
                  icon: _fileIcon(file.path),
                  palette: palette,
                  onOpen: () => _openFileViewer(context, pp, plan, file.path),
                  onCopy: () async {
                    await Clipboard.setData(ClipboardData(text: file.content));
                    if (!context.mounted) return;
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text('Copied ${file.path}')),
                    );
                  },
                  onDownload: () async {
                    if (pp == null) return;
                    final ok = await pp.downloadProjectFile(
                      plan.id,
                      file.path,
                      token: auth.token,
                    );
                    if (!context.mounted) return;
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(ok
                            ? 'Downloaded ${file.path}'
                            : 'Use Copy on non-web platforms.'),
                      ),
                    );
                  },
                ),
              ),
            ),
        ],

        // 6. "Download all" ZIP button (only when 2 or more files)
        if (files.length >= 2) ...[
          const SizedBox(height: 4),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              onPressed: pp == null
                  ? null
                  : () async {
                      final ok = await pp!.downloadProjectZip(
                        plan.id,
                        token: auth.token,
                      );
                      if (!context.mounted) return;
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(ok
                              ? 'Downloaded project ZIP.'
                              : 'ZIP download is supported on web.'),
                        ),
                      );
                    },
              icon: Icon(Icons.download_rounded, size: 16, color: palette.text),
              label: Text(
                'Download all',
                style: GoogleFonts.inter(
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                  color: palette.text,
                ),
              ),
              style: OutlinedButton.styleFrom(
                side: BorderSide(color: palette.border),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }

  String _stageSummary(
    PlanModel plan,
    int doneCount,
    int total,
    int fileCount,
    String elapsed,
  ) {
    final active = plan.steps
        .where((s) =>
            s.status == PlanStepStatus.running ||
            s.status == PlanStepStatus.retrying)
        .firstOrNull;
    if (active != null) {
      return active.approach?.isNotEmpty == true
          ? active.approach!
          : 'Working on: ${active.title}';
    }
    return '${plan.runState.label}: $doneCount of $total steps finished, '
        '$fileCount file${fileCount == 1 ? '' : 's'} created ($elapsed).';
  }

  String _activityGroupHeader(int fileCount, PlanModel plan) {
    final failedCount =
        plan.steps.where((s) => s.status == PlanStepStatus.failed).length;
    if (failedCount > 0) {
      final base = fileCount > 0 ? 'Created $fileCount file${fileCount == 1 ? '' : 's'}, ' : '';
      return '$base$failedCount failed';
    }
    if (fileCount > 0) {
      return 'Created $fileCount file${fileCount == 1 ? '' : 's'}';
    }
    final activeOrDone = plan.steps
        .where((s) => s.status != PlanStepStatus.pending)
        .length;
    return '$activeOrDone step${activeOrDone == 1 ? '' : 's'} executed';
  }

  List<_ActivityRowData> _buildRealActivityRows(
    PlanModel plan,
    List<PlanFileEntry> files,
  ) {
    final rows = <_ActivityRowData>[];
    for (final f in files) {
      rows.add(_ActivityRowData(
        id: 'file_${f.path}',
        label: f.badge == 'modified' ? 'Updated file' : 'Created file',
        filePath: f.path,
        isError: false,
      ));
    }
    for (final s in plan.steps) {
      if (s.status == PlanStepStatus.failed) {
        rows.add(_ActivityRowData(
          id: 'step_${s.id}',
          stepId: s.id,
          label: 'Failed: ${s.title}',
          error: s.error ?? 'Step failed',
          isError: true,
        ));
      } else if (files.isEmpty &&
          (s.status == PlanStepStatus.running ||
              s.status == PlanStepStatus.retrying ||
              s.status == PlanStepStatus.completed)) {
        rows.add(_ActivityRowData(
          id: 'step_${s.id}',
          stepId: s.id,
          label: s.title,
          isError: false,
        ));
      }
    }
    return rows;
  }

  Widget _buildActivityRow(
    BuildContext context,
    PlanningProvider? pp,
    PlanModel plan,
    _ActivityRowData row,
    String? token,
    AppPalette palette,
  ) {
    final isExpanded = _expandedErrors.contains(row.id);
    return InkWell(
      onTap: row.isError
          ? () => setState(() {
                if (isExpanded) {
                  _expandedErrors.remove(row.id);
                } else {
                  _expandedErrors.add(row.id);
                }
              })
          : (row.filePath != null
              ? () => _openFileViewer(context, pp, plan, row.filePath)
              : null),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: 36,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(
                children: [
                  Flexible(
                    child: Text(
                      row.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.inter(
                        fontSize: 13,
                        color: row.isError ? palette.danger : palette.muted,
                      ),
                    ),
                  ),
                  if (row.filePath != null) ...[
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        row.filePath!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GoogleFonts.jetBrainsMono(
                          fontSize: 12.5,
                          color: palette.accent,
                          decoration: TextDecoration.underline,
                          decorationColor: palette.accent,
                        ),
                      ),
                    ),
                  ],
                  if (row.isError) ...[
                    const Spacer(),
                    Icon(
                      isExpanded
                          ? Icons.keyboard_arrow_down_rounded
                          : Icons.chevron_right_rounded,
                      size: 16,
                      color: palette.danger,
                    ),
                  ],
                ],
              ),
            ),
          ),
          if (row.isError && isExpanded && row.error != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    row.error!,
                    style: GoogleFonts.jetBrainsMono(
                      fontSize: 11.5,
                      color: palette.danger,
                    ),
                  ),
                  if (pp != null && row.stepId != null)
                    Row(
                      children: [
                        TextButton(
                          onPressed: () => pp.retryStep(row.stepId!, token),
                          child: const Text('Retry'),
                        ),
                        TextButton(
                          onPressed: () => pp.skipStep(row.stepId!, token),
                          child: const Text('Skip'),
                        ),
                      ],
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  String _finalMarkdown(PlanModel plan, List<PlanFileEntry> files) {
    final executedChecks = plan.checks
        .where((c) => c.type != 'sandbox' && (c.status == 'passed' || c.status == 'failed'))
        .toList();
    final sandboxSkipped =
        plan.checks.any((c) => c.type == 'sandbox' && c.status == 'skipped');

    final checksLine = executedChecks.isEmpty
        ? '**Checks:** Not verified: no automated checks ran.'
        : sandboxSkipped
            ? '**Checks:** ${executedChecks.where((c) => c.status == 'passed').length}/${executedChecks.length} syntax checks passed (runtime: Not verified).'
            : '**Checks:** ${executedChecks.where((c) => c.status == 'passed').length}/${executedChecks.length} passed.';

    final buf = StringBuffer();
    if (files.isNotEmpty) {
      buf.writeln(
        'Built **${plan.title}** across ${files.length} file${files.length == 1 ? '' : 's'}.',
      );
      buf.writeln();
    } else {
      buf.writeln('Finished **${plan.title}**.');
      buf.writeln();
    }
    buf.writeln(checksLine);
    if (plan.runInstructions.isNotEmpty) {
      buf.writeln();
      buf.writeln('**Run:** `${plan.runInstructions}`');
    }
    return buf.toString().trim();
  }

  Widget _buildDraftReview(
    BuildContext context,
    PlanningProvider? pp,
    PlanModel plan,
    ({String? userId, String? token}) auth,
    AppPalette palette,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (plan.successCriteria.isNotEmpty) ...[
          Text(
            'Success criteria',
            style: GoogleFonts.inter(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: palette.muted,
            ),
          ),
          const SizedBox(height: 4),
          for (final c in plan.successCriteria)
            Padding(
              padding: const EdgeInsets.only(bottom: 3),
              child: Text(
                '• $c',
                style: GoogleFonts.inter(
                  fontSize: 13.5,
                  height: 1.4,
                  color: palette.text,
                ),
              ),
            ),
          const SizedBox(height: 8),
        ],
        for (var i = 0; i < plan.steps.length; i++)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 22,
                  child: Text(
                    '${i + 1}.',
                    style: GoogleFonts.inter(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      color: palette.muted,
                    ),
                  ),
                ),
                Expanded(
                  child: Text(
                    plan.steps[i].title,
                    style: GoogleFonts.inter(
                      fontSize: 13.5,
                      height: 1.4,
                      color: palette.text,
                    ),
                  ),
                ),
                if (pp != null)
                  IconButton(
                    icon: Icon(Icons.edit_outlined, size: 16, color: palette.muted),
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
                    tooltip: 'Edit step',
                    onPressed: () {
                      _ensureActive(pp, plan, auth.token);
                      _showEditStepDialog(context, pp, plan.steps[i]);
                    },
                  ),
              ],
            ),
          ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            ElevatedButton.icon(
              onPressed: pp == null
                  ? null
                  : () {
                      HapticFeedback.mediumImpact();
                      _ensureActive(pp, plan, auth.token);
                      pp.approvePlan(auth.userId ?? 'anonymous', auth.token);
                    },
              icon: const Icon(Icons.play_arrow_rounded, size: 17),
              label: const Text('Run'),
              style: ElevatedButton.styleFrom(
                backgroundColor: palette.buttonBg,
                foregroundColor: palette.buttonFg,
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
            ),
            if (pp != null)
              OutlinedButton.icon(
                onPressed: () {
                  _ensureActive(pp, plan, auth.token);
                  if (plan.steps.isNotEmpty) {
                    _showEditStepDialog(context, pp, plan.steps.first);
                  }
                },
                icon: const Icon(Icons.edit_outlined, size: 15),
                label: const Text('Edit'),
                style: OutlinedButton.styleFrom(
                  side: BorderSide(color: palette.border),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
              ),
          ],
        ),
      ],
    );
  }

  Widget _buildPausedRecovery(
    PlanningProvider? pp,
    PlanModel plan,
    String? token,
    AppPalette palette,
  ) {
    final info = plan.pausedInfo!;
    final tried = (info['tried'] as List?)?.map((e) => e.toString()).toList() ?? [];
    final why = info['why_failed']?.toString() ?? 'Step failed after max retries.';
    final needed = info['what_needed']?.toString() ?? 'Retry or Skip to continue.';
    final stepId = info['step_id']?.toString();

    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: palette.warning.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: palette.warning.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Paused: needs input',
            style: GoogleFonts.inter(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: palette.warning,
            ),
          ),
          for (final t in tried)
            Text('• $t', style: GoogleFonts.inter(fontSize: 12, color: palette.text)),
          Text('Why it failed: $why',
              style: GoogleFonts.inter(fontSize: 12, color: palette.text)),
          Text('Needed: $needed',
              style: GoogleFonts.inter(fontSize: 12, color: palette.muted)),
          if (pp != null && stepId != null)
            Row(
              children: [
                TextButton(
                  onPressed: () => pp.retryStep(stepId, token),
                  child: const Text('Retry'),
                ),
                TextButton(
                  onPressed: () => pp.skipStep(stepId, token),
                  child: const Text('Skip'),
                ),
              ],
            ),
        ],
      ),
    );
  }
}

class _ActivityRowData {
  final String id;
  final String label;
  final String? filePath;
  final String? stepId;
  final String? error;
  final bool isError;

  const _ActivityRowData({
    required this.id,
    required this.label,
    this.filePath,
    this.stepId,
    this.error,
    required this.isError,
  });
}

class _FileCard extends StatefulWidget {
  final PlanFileEntry file;
  final String displayName;
  final String typeLabel;
  final IconData icon;
  final AppPalette palette;
  final VoidCallback onOpen;
  final VoidCallback onCopy;
  final VoidCallback onDownload;

  const _FileCard({
    required this.file,
    required this.displayName,
    required this.typeLabel,
    required this.icon,
    required this.palette,
    required this.onOpen,
    required this.onCopy,
    required this.onDownload,
  });

  @override
  State<_FileCard> createState() => _FileCardState();
}

class _FileCardState extends State<_FileCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final palette = widget.palette;
    final isTouch = MediaQuery.sizeOf(context).width < 700;
    final showActions = isTouch || _hovered;

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Material(
        color: _hovered
            ? palette.surface.withValues(alpha: 0.95)
            : palette.surface,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: widget.onOpen,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: _hovered
                    ? palette.border.withValues(alpha: 0.9)
                    : palette.border.withValues(alpha: 0.55),
              ),
            ),
            child: Row(
              children: [
                Icon(
                  widget.icon,
                  size: 20,
                  color: palette.muted,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        widget.displayName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GoogleFonts.inter(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                          color: palette.text,
                        ),
                      ),
                      const SizedBox(height: 1),
                      Text(
                        widget.typeLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GoogleFonts.inter(
                          fontSize: 12,
                          color: palette.muted,
                        ),
                      ),
                    ],
                  ),
                ),
                if (showActions) ...[
                  IconButton(
                    tooltip: 'Download',
                    icon: Icon(Icons.download_rounded,
                        size: 18, color: palette.muted),
                    onPressed: widget.onDownload,
                    constraints: const BoxConstraints.tightFor(width: 44, height: 44),
                    padding: EdgeInsets.zero,
                  ),
                  BouncyPopupMenu<String>(
                    tooltip: 'More options',
                    alignEnd: true,
                    minWidth: 168,
                    onSelected: (v) {
                      if (v == 'open') widget.onOpen();
                      if (v == 'copy') widget.onCopy();
                      if (v == 'download') widget.onDownload();
                    },
                    items: const [
                      BouncyMenuItem(value: 'open', label: 'View file', icon: Icons.open_in_new_rounded),
                      BouncyMenuItem(value: 'copy', label: 'Copy contents', icon: Icons.copy_rounded),
                      BouncyMenuItem(value: 'download', label: 'Download', icon: Icons.download_rounded),
                    ],
                    builder: (_, _) => SizedBox(
                      width: 44,
                      height: 44,
                      child: Center(
                        child: Icon(Icons.more_horiz_rounded, size: 18, color: palette.muted),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
