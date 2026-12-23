import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';
import '../providers/orchestration_provider.dart';
import '../theme/app_palette.dart';
import '../widgets/design/app_primitives.dart';

class OrchestrationDashboard extends StatefulWidget {
  const OrchestrationDashboard({super.key});

  @override
  State<OrchestrationDashboard> createState() => _OrchestrationDashboardState();
}

class _OrchestrationDashboardState extends State<OrchestrationDashboard> {
  OrchestrationProvider? _orch;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _orch = context.read<OrchestrationProvider>();
        _orch?.startPolling();
      }
    });
  }

  @override
  void dispose() {
    _orch?.stopPolling();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);

    return Consumer<OrchestrationProvider>(
      builder: (context, orch, _) {
        return AppScaffold(
          title: 'Orchestration',
          maxWidth: 920,
          actions: [
            AppPill(
              label: orch.lastRefreshedFormatted,
              icon: Icons.schedule_rounded,
            ),
            const SizedBox(width: 6),
            PopupMenuButton<int>(
              tooltip: 'Poll interval (${orch.refreshIntervalSeconds}s)',
              color: palette.surface,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
                side: BorderSide(color: palette.border),
              ),
              onSelected: orch.setRefreshInterval,
              itemBuilder: (_) => const [
                PopupMenuItem(value: 3, child: Text('Every 3s')),
                PopupMenuItem(value: 5, child: Text('Every 5s')),
                PopupMenuItem(value: 10, child: Text('Every 10s')),
                PopupMenuItem(value: 30, child: Text('Every 30s')),
              ],
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                child: Text(
                  '${orch.refreshIntervalSeconds}s',
                  style: GoogleFonts.jetBrainsMono(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    color: palette.muted,
                  ),
                ),
              ),
            ),
            IconButton(
              tooltip: 'Refresh now',
              onPressed: orch.refresh,
              icon: Icon(Icons.refresh_rounded, color: palette.text, size: 20),
            ),
          ],
          body: LayoutBuilder(
            builder: (context, constraints) {
              final compact = constraints.maxWidth < 600;
              return RefreshIndicator(
                color: palette.accent,
                onRefresh: orch.refresh,
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
                  children: [
                    if (orch.error != null) ...[
                      AppCard(
                        borderColor: palette.danger.withValues(alpha: 0.4),
                        child: Row(
                          children: [
                            Icon(Icons.error_outline_rounded,
                                size: 18, color: palette.danger),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                orch.error!,
                                style: GoogleFonts.inter(
                                  fontSize: 13,
                                  color: palette.text,
                                ),
                              ),
                            ),
                            TextButton(
                              onPressed: orch.refresh,
                              child: Text(
                                'Retry',
                                style: GoogleFonts.inter(
                                  fontWeight: FontWeight.w600,
                                  color: palette.accent,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 16),
                    ],
                    _buildStatGrid(palette, orch, compact),
                    if (orch.approvals.isNotEmpty) ...[
                      const AppSectionLabel('Pending approvals'),
                      _buildApprovals(palette, orch),
                    ],
                    const AppSectionLabel('Security gate'),
                    _buildSecurityCard(palette, orch),
                    const AppSectionLabel('Active workflows'),
                    _buildWorkflows(palette, orch),
                    const AppSectionLabel('Model quotas'),
                    _buildModelLimits(palette, orch),
                    const AppSectionLabel('Recent audit events'),
                    _buildAuditTrail(palette, orch),
                  ],
                ),
              );
            },
          ),
        );
      },
    );
  }

  Widget _buildStatGrid(
    AppPalette palette,
    OrchestrationProvider orch,
    bool compact,
  ) {
    final metrics = [
      ('Orchestrations', '${orch.totalOrchestrations}', palette.accent),
      ('Agent calls', '${orch.totalAgentCalls}', palette.text),
      ('Syntheses', '${orch.synthesisCount}', palette.success),
      (
        'Blocked',
        '${orch.blocked}',
        orch.blocked > 0 ? palette.danger : palette.muted
      ),
    ];

    if (compact) {
      return GridView.count(
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        crossAxisCount: 2,
        crossAxisSpacing: 10,
        mainAxisSpacing: 10,
        childAspectRatio: 1.75,
        children: [
          for (final m in metrics) _metricCard(palette, m.$1, m.$2, m.$3),
        ],
      );
    }

    return Row(
      children: [
        for (int i = 0; i < metrics.length; i++) ...[
          Expanded(
            child: _metricCard(
              palette,
              metrics[i].$1,
              metrics[i].$2,
              metrics[i].$3,
            ),
          ),
          if (i < metrics.length - 1) const SizedBox(width: 10),
        ],
      ],
    );
  }

  Widget _metricCard(
    AppPalette palette,
    String label,
    String value,
    Color valueColor,
  ) {
    return AppCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(
            label,
            style: GoogleFonts.inter(fontSize: 12, color: palette.muted),
          ),
          const SizedBox(height: 6),
          Text(
            value,
            style: GoogleFonts.jetBrainsMono(
              fontSize: 22,
              fontWeight: FontWeight.w600,
              color: valueColor,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSecurityCard(AppPalette palette, OrchestrationProvider orch) {
    final ratio = orch.totalScanned > 0
        ? (orch.clean / orch.totalScanned).clamp(0.0, 1.0)
        : 1.0;

    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                'Scanned events',
                style: GoogleFonts.inter(
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                  color: palette.text,
                ),
              ),
              const Spacer(),
              Text(
                '${orch.totalScanned}',
                style: GoogleFonts.jetBrainsMono(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: palette.text,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: ratio,
              minHeight: 6,
              backgroundColor: palette.border,
              color: palette.success,
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              AppPill(label: 'Clean ${orch.clean}', color: palette.success),
              AppPill(label: 'Flagged ${orch.flagged}', color: palette.warning),
              AppPill(label: 'Blocked ${orch.blocked}', color: palette.danger),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildApprovals(AppPalette palette, OrchestrationProvider orch) {
    return Column(
      children: [
        for (final raw in orch.approvals)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: _approvalCard(palette, orch, raw as Map<String, dynamic>),
          ),
      ],
    );
  }

  Widget _approvalCard(
    AppPalette palette,
    OrchestrationProvider orch,
    Map<String, dynamic> a,
  ) {
    final action = a['action']?.toString() ?? 'Action';
    final agent = a['agent']?.toString() ?? 'agent';
    final risk = (a['risk_level']?.toString() ?? 'medium').toLowerCase();
    final riskColor = risk == 'high'
        ? palette.danger
        : risk == 'medium'
            ? palette.warning
            : palette.muted;

    return AppCard(
      borderColor: riskColor.withValues(alpha: 0.4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  action,
                  style: GoogleFonts.inter(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: palette.text,
                  ),
                ),
              ),
              AppPill(label: risk.toUpperCase(), color: riskColor),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            'Requested by $agent',
            style: GoogleFonts.inter(fontSize: 12, color: palette.muted),
          ),
          const SizedBox(height: 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton(
                onPressed: () =>
                    orch.resolveApproval(a['request_id'].toString(), false),
                child: Text(
                  'Deny',
                  style: GoogleFonts.inter(
                    fontWeight: FontWeight.w500,
                    color: palette.danger,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              ElevatedButton(
                onPressed: () =>
                    orch.resolveApproval(a['request_id'].toString(), true),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppPalette.ctaBg,
                  foregroundColor: AppPalette.ctaFg,
                  elevation: 0,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                child: Text(
                  'Approve',
                  style: GoogleFonts.inter(fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildWorkflows(AppPalette palette, OrchestrationProvider orch) {
    final wfStats = orch.stats['workflows'] as Map<String, dynamic>? ?? {};
    final active = wfStats['active_workflows'] as List<dynamic>? ?? [];

    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              AppPill(label: 'Created ${wfStats['total_created'] ?? 0}'),
              AppPill(
                label: 'Done ${wfStats['completed'] ?? 0}',
                color: palette.success,
              ),
              AppPill(
                label: 'Failed ${wfStats['failed'] ?? 0}',
                color: palette.danger,
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (active.isEmpty)
            Text(
              'No active workflows — system idle',
              style: GoogleFonts.inter(fontSize: 13, color: palette.muted),
            )
          else
            Column(
              children: [
                for (int i = 0; i < active.length; i++) ...[
                  if (i > 0)
                    Divider(height: 16, thickness: 1, color: palette.border),
                  _workflowRow(palette, active[i] as Map<String, dynamic>),
                ],
              ],
            ),
        ],
      ),
    );
  }

  Widget _workflowRow(AppPalette palette, Map<String, dynamic> w) {
    final state = (w['state'] ?? 'running').toString();
    final goal = (w['goal'] ?? '').toString();
    return Row(
      children: [
        Expanded(
          child: Text(
            goal.isEmpty ? 'Untitled workflow' : goal,
            style: GoogleFonts.inter(fontSize: 13, color: palette.text),
          ),
        ),
        const SizedBox(width: 8),
        AppPill(label: state, color: palette.accent),
      ],
    );
  }

  Widget _buildModelLimits(AppPalette palette, OrchestrationProvider orch) {
    if (orch.modelLimits.isEmpty) {
      return AppCard(
        child: Text(
          'No rate-limit telemetry reported yet.',
          style: GoogleFonts.inter(fontSize: 13, color: palette.muted),
        ),
      );
    }

    return AppCard(
      padding: EdgeInsets.zero,
      child: Column(
        children: [
          for (int i = 0; i < orch.modelLimits.length; i++) ...[
            if (i > 0)
              Divider(height: 1, thickness: 1, color: palette.border),
            _modelRow(palette, orch.modelLimits[i] as Map<String, dynamic>),
          ],
        ],
      ),
    );
  }

  Widget _modelRow(AppPalette palette, Map<String, dynamic> m) {
    final status = (m['status'] ?? 'OK').toString();
    final statusColor = status.toLowerCase().contains('limit') ||
            status.toLowerCase().contains('down')
        ? palette.danger
        : palette.success;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  (m['name'] ?? 'Model').toString(),
                  style: GoogleFonts.inter(
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                    color: palette.text,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '${m['tier'] ?? 'Standard'} · Limit ${m['limit'] ?? '—'}',
                  style: GoogleFonts.inter(fontSize: 12, color: palette.muted),
                ),
              ],
            ),
          ),
          AppPill(label: status, color: statusColor),
        ],
      ),
    );
  }

  Widget _buildAuditTrail(AppPalette palette, OrchestrationProvider orch) {
    final events =
        (orch.auditData['recent_events'] as List<dynamic>?) ?? const [];
    if (events.isEmpty) {
      return AppCard(
        child: Text(
          'No recent audit events recorded.',
          style: GoogleFonts.inter(fontSize: 13, color: palette.muted),
        ),
      );
    }

    return AppCard(
      padding: EdgeInsets.zero,
      child: Column(
        children: [
          for (int i = 0; i < events.length; i++) ...[
            if (i > 0)
              Divider(height: 1, thickness: 1, color: palette.border),
            _auditRow(palette, events[i] as Map<String, dynamic>),
          ],
        ],
      ),
    );
  }

  Widget _auditRow(AppPalette palette, Map<String, dynamic> e) {
    final hash = (e['hash'] ?? '').toString();
    final shortHash = hash.length >= 8 ? hash.substring(0, 8) : hash;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${e['event_type'] ?? 'event'} · ${e['agent_name'] ?? 'system'}',
                  style: GoogleFonts.inter(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: palette.text,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  (e['action'] ?? '').toString(),
                  style: GoogleFonts.inter(fontSize: 12, color: palette.muted),
                ),
              ],
            ),
          ),
          if (shortHash.isNotEmpty)
            Text(
              shortHash,
              style: GoogleFonts.jetBrainsMono(
                fontSize: 11,
                color: palette.muted,
              ),
            ),
        ],
      ),
    );
  }
}
