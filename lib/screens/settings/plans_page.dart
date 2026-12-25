import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import '../../models/agent_status.dart';
import '../../providers/agent_status_provider.dart';
import '../../theme/app_palette.dart';
import '../../theme/motion.dart';
import '../../widgets/design/app_primitives.dart';
import '../../widgets/settings/jinnling_agent_card.dart';

/// Paid plans screen reading prices, limits, models, readable names, and weights from backend.
class PlansPage extends StatefulWidget {
  const PlansPage({super.key});

  @override
  State<PlansPage> createState() => _PlansPageState();
}

class _PlansPageState extends State<PlansPage> {
  static final DateFormat _dateFmt = DateFormat('d MMM y');
  static final NumberFormat _inrFmt = NumberFormat('#,##0', 'en_IN');
  bool _annual = false;
  final Set<String> _expandedPlans = {};

  void _togglePlan(String planId) => setState(() {
        if (!_expandedPlans.add(planId)) _expandedPlans.remove(planId);
      });

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) context.read<AgentStatusProvider>().fetchPlans();
    });
  }

  String _formatLocalDate(DateTime? dt) =>
      dt == null ? '—' : _dateFmt.format(dt.toLocal());

  bool get _isMobileStore =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.iOS ||
          defaultTargetPlatform == TargetPlatform.android);

  void _showPaymentsComingSoon(BuildContext context, AppPalette palette) {
    ScaffoldMessenger.of(context).clearSnackBars();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          _isMobileStore
              ? 'Paid plans are coming soon — waitlist opening shortly.'
              : 'Payments coming soon',
          style: GoogleFonts.inter(fontSize: 13, color: palette.text),
        ),
        backgroundColor: palette.surface,
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: palette.border),
        ),
      ),
    );
  }

  Widget _buildPlanCard({
    required AppPalette palette,
    required PlanInfo plan,
    required String currentPlanId,
    required UserSubscription? sub,
    required double windowHours,
    required Map<String, double> modelWeights,
    required Map<String, String> modelDisplayNames,
    bool showCta = true,
  }) {
    final isCurrent = currentPlanId == plan.id;
    final priceText = plan.id == 'free'
        ? '₹0'
        : '₹${_inrFmt.format(_annual ? plan.annualPriceInr : plan.monthlyPriceInr)}';
    return AppCard(
      borderColor: isCurrent ? palette.accent : palette.border,
      padding: const EdgeInsets.all(20),
      child: _PlanContent(
        plan: plan,
        annual: _annual,
        isCurrent: isCurrent,
        expanded: _expandedPlans.contains(plan.id),
        windowHours: windowHours,
        modelWeights: modelWeights,
        modelDisplayNames: modelDisplayNames,
        showCta: showCta,
        expiredNotice: plan.id == 'free' && sub?.status == 'expired',
        onToggleExpand: () => _togglePlan(plan.id),
        startedAt: isCurrent && plan.id != 'free'
            ? _formatLocalDate(sub?.startedAt)
            : null,
        expiresAt: isCurrent && plan.id != 'free'
            ? _formatLocalDate(sub?.expiresAt)
            : null,
        priceText: priceText,
        ctaLabel: _isMobileStore ? 'Join waitlist' : 'Subscribe',
        onSubscribe: () => _showPaymentsComingSoon(context, palette),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final agent = context.watch<AgentStatusProvider>();
    showAgentFallbackNoticeIfNeeded(context, agent);
    final catalog = agent.plansCatalog;
    final sub = agent.subscription;
    final currentPlanId =
        (sub?.plan ?? agent.status?.plan ?? 'free').toLowerCase();
    final allPlans = catalog?.plans ?? const <PlanInfo>[];
    final freePlan = allPlans.cast<PlanInfo?>().firstWhere(
          (p) => p?.id == 'free',
          orElse: () => null,
        );
    final paidPlans = allPlans.where((p) => p.id != 'free').toList();
    final windowHours = catalog?.windowHours ?? 5.0;
    final modelWeights = catalog?.modelWeights ?? const <String, double>{};
    final modelDisplayNames =
        catalog?.modelDisplayNames ?? const <String, String>{};

    final sections = <Widget>[
      _buildBillingToggle(palette),
      const SizedBox(height: 16),
      if (currentPlanId == 'free' && freePlan != null) ...[
        _buildPlanCard(
          palette: palette,
          plan: freePlan,
          currentPlanId: currentPlanId,
          sub: sub,
          windowHours: windowHours,
          modelWeights: modelWeights,
          modelDisplayNames: modelDisplayNames,
          showCta: false,
        ),
        const SizedBox(height: 16),
      ],
      if (agent.plansLoading && paidPlans.isEmpty)
        const Padding(
          padding: EdgeInsets.all(32),
          child: Center(child: CircularProgressIndicator()),
        )
      else if (agent.plansError != null && paidPlans.isEmpty)
        AppCard(
          padding: const EdgeInsets.all(20),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  agent.plansError!,
                  style: GoogleFonts.inter(fontSize: 13, color: palette.muted),
                ),
              ),
              TextButton(
                onPressed: agent.fetchPlans,
                style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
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
        )
      else
        LayoutBuilder(
          builder: (context, constraints) {
            final isRow = constraints.maxWidth >= 720;
            if (isRow) {
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (int i = 0; i < paidPlans.length; i++) ...[
                    Expanded(
                      child: _buildPlanCard(
                        palette: palette,
                        plan: paidPlans[i],
                        currentPlanId: currentPlanId,
                        sub: sub,
                        windowHours: windowHours,
                        modelWeights: modelWeights,
                        modelDisplayNames: modelDisplayNames,
                      ),
                    ),
                    if (i < paidPlans.length - 1) const SizedBox(width: 16),
                  ],
                ],
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (int i = 0; i < paidPlans.length; i++) ...[
                  _buildPlanCard(
                    palette: palette,
                    plan: paidPlans[i],
                    currentPlanId: currentPlanId,
                    sub: sub,
                    windowHours: windowHours,
                    modelWeights: modelWeights,
                    modelDisplayNames: modelDisplayNames,
                  ),
                  if (i < paidPlans.length - 1) const SizedBox(height: 16),
                ],
              ],
            );
          },
        ),
    ];

    return AppScaffold(
      title: 'Plans',
      maxWidth: 1080,
      actions: [
        IconButton(
          tooltip: 'Refresh',
          onPressed: agent.fetchPlans,
          icon: Icon(Icons.refresh_rounded, size: 20, color: palette.text),
        ),
      ],
      body: ListView.builder(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
        itemCount: sections.length,
        itemBuilder: (_, index) => sections[index],
      ),
    );
  }

  Widget _buildBillingToggle(AppPalette palette) {
    Widget seg(String label, bool active, VoidCallback onTap, {String? badge}) {
      return Expanded(
        child: Semantics(
          button: true,
          selected: active,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44),
              child: AnimatedContainer(
                duration: AppMotion.duration(context, AppMotion.quick),
                curve: AppMotion.standard,
                padding: const EdgeInsets.symmetric(
                  vertical: 8,
                  horizontal: 12,
                ),
                decoration: BoxDecoration(
                  color: active ? palette.accent : Colors.transparent,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Wrap(
                  alignment: WrapAlignment.center,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 6,
                  runSpacing: 2,
                  children: [
                    Text(
                      label,
                      style: GoogleFonts.inter(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: active ? AppPalette.ctaFg : palette.text,
                      ),
                    ),
                    if (badge != null)
                      Text(
                        badge,
                        style: GoogleFonts.inter(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: active ? AppPalette.ctaFg : palette.accent,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: palette.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: palette.border),
      ),
      child: Row(
        children: [
          seg('Monthly', !_annual, () => setState(() => _annual = false)),
          seg(
            'Annual',
            _annual,
            () => setState(() => _annual = true),
            badge: '2 months free',
          ),
        ],
      ),
    );
  }
}

String _formatNumber(double v) =>
    v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(1);

String _formatTokens(int n) {
  if (n >= 1000000) return '${_formatNumber(n / 1000000)}M tokens';
  if (n >= 1000) return '${_formatNumber(n / 1000)}K tokens';
  return '$n tokens';
}

class _PlanContent extends StatelessWidget {
  const _PlanContent({
    required this.plan,
    required this.annual,
    required this.isCurrent,
    required this.expanded,
    required this.windowHours,
    required this.modelWeights,
    required this.modelDisplayNames,
    required this.showCta,
    required this.expiredNotice,
    required this.onToggleExpand,
    required this.priceText,
    required this.ctaLabel,
    required this.onSubscribe,
    this.startedAt,
    this.expiresAt,
  });

  final PlanInfo plan;
  final bool annual;
  final bool isCurrent;
  final bool expanded;
  final double windowHours;
  final Map<String, double> modelWeights;
  final Map<String, String> modelDisplayNames;
  final bool showCta;
  final bool expiredNotice;
  final VoidCallback onToggleExpand;
  final String priceText;
  final String ctaLabel;
  final VoidCallback onSubscribe;
  final String? startedAt;
  final String? expiresAt;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final summaryText = expiredNotice
        ? 'Your previous plan expired. Upgrade to restore access.'
        : plan.modelsLabel;
    final motionDuration = AppMotion.duration(context, AppMotion.normal);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 1. Plan name and price (shown once)
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          runSpacing: 4,
          children: [
            Text(
              plan.name,
              style: GoogleFonts.inter(
                fontSize: 18,
                fontWeight: FontWeight.w600,
                color: palette.text,
              ),
            ),
            if (isCurrent) AppPill(label: 'Current', color: palette.accent),
          ],
        ),
        const SizedBox(height: 8),
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.end,
          spacing: 4,
          runSpacing: 2,
          children: [
            Text(
              priceText,
              style: GoogleFonts.inter(
                fontSize: 28,
                fontWeight: FontWeight.w700,
                height: 1.15,
                color: palette.text,
              ).copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
            ),
            if (plan.id != 'free')
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Text(
                  annual ? '/ year' : '/ month',
                  style: GoogleFonts.inter(
                    fontSize: 13,
                    color: palette.muted,
                  ),
                ),
              ),
          ],
        ),
        // 2. One-line summary
        const SizedBox(height: 8),
        Text(
          summaryText,
          style: GoogleFonts.inter(
            fontSize: 13.5,
            height: 1.4,
            color: expiredNotice ? palette.warning : palette.muted,
          ),
        ),
        if (isCurrent && (startedAt != null || expiresAt != null)) ...[
          const SizedBox(height: 8),
          Text(
            'Started ${startedAt ?? '—'} · Expires ${expiresAt ?? '—'}',
            style: GoogleFonts.inter(
              fontSize: 12.5,
              color: palette.muted,
            ).copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
          ),
        ],
        // 3 & 4. Animated expanded details
        AnimatedSize(
          duration: motionDuration,
          curve: AppMotion.standard,
          alignment: Alignment.topCenter,
          child: expanded
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const SizedBox(height: 16),
                    Divider(height: 1, thickness: 1, color: palette.border),
                    const SizedBox(height: 16),
                    _PlanDetails(
                      plan: plan,
                      windowHours: windowHours,
                      modelWeights: modelWeights,
                      modelDisplayNames: modelDisplayNames,
                    ),
                  ],
                )
              : const SizedBox.shrink(),
        ),
        // 5. Show more / less button, then full-width Subscribe button
        const SizedBox(height: 16),
        Semantics(
          button: true,
          expanded: expanded,
          child: InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: onToggleExpand,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44),
              child: Row(
                children: [
                  Text(
                    expanded ? 'Show less' : 'Show more',
                    style: GoogleFonts.inter(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w500,
                      color: palette.accent,
                    ),
                  ),
                  const SizedBox(width: 4),
                  AnimatedRotation(
                    turns: expanded ? 0.5 : 0.0,
                    duration: AppMotion.duration(context, AppMotion.quick),
                    curve: AppMotion.standard,
                    child: Icon(
                      Icons.expand_more_rounded,
                      size: 18,
                      color: palette.accent,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        if (showCta) ...[
          const SizedBox(height: 8),
          TextButton(
            onPressed: isCurrent ? null : onSubscribe,
            style: TextButton.styleFrom(
              foregroundColor: isCurrent ? palette.muted : AppPalette.ctaFg,
              backgroundColor:
                  isCurrent ? palette.chipSurface : AppPalette.ctaBg,
              minimumSize: const Size(double.infinity, 48),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
            child: Text(
              isCurrent ? 'Current plan' : ctaLabel,
              style: GoogleFonts.inter(
                fontSize: 14,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ],
    );
  }
}

class _PlanDetails extends StatelessWidget {
  const _PlanDetails({
    required this.plan,
    required this.windowHours,
    required this.modelWeights,
    required this.modelDisplayNames,
  });

  final PlanInfo plan;
  final double windowHours;
  final Map<String, double> modelWeights;
  final Map<String, String> modelDisplayNames;

  Widget _kv(AppPalette palette, String label, String value) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Text(
                label,
                style: GoogleFonts.inter(fontSize: 13, color: palette.muted),
              ),
            ),
            const SizedBox(width: 12),
            Flexible(
              child: Text(
                value,
                textAlign: TextAlign.right,
                style: GoogleFonts.inter(
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                  color: palette.text,
                ).copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
              ),
            ),
          ],
        ),
      );

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final hrs = _formatNumber(windowHours);
    final exampleWeight = plan.models
        .map((m) => modelWeights[m] ?? 1.0)
        .firstWhere((w) => w > 1.0, orElse: () => 1.0);
    final exampleLabel = _formatNumber(exampleWeight);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Usage limits section
        Text(
          'Usage limits',
          style: GoogleFonts.inter(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: palette.text,
          ),
        ),
        const SizedBox(height: 8),
        if (plan.tokenLimit > 0)
          _kv(palette, 'Every $hrs hours', _formatTokens(plan.tokenLimit)),
        if (plan.monthlyWeightedLimit > 0)
          _kv(palette, 'Every month', _formatTokens(plan.monthlyWeightedLimit)),
        _kv(palette, 'Compared with Free', plan.limitLabel),
        if (plan.models.isNotEmpty) ...[
          const SizedBox(height: 8),
          Divider(height: 1, thickness: 1, color: palette.border),
          const SizedBox(height: 16),
          // Added models section
          Row(
            children: [
              Expanded(
                child: Text(
                  plan.id == 'free' ? 'Included models' : 'Added models',
                  style: GoogleFonts.inter(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: palette.text,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                'Token cost',
                style: GoogleFonts.inter(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: palette.muted,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          for (final model in plan.models)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Text(
                      modelDisplayNames[model] ?? model,
                      style: GoogleFonts.inter(
                        fontSize: 13,
                        color: palette.text,
                        height: 1.35,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Text(
                    '${_formatNumber(modelWeights[model] ?? 1.0)}x',
                    style: GoogleFonts.inter(
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                      color: palette.muted,
                    ).copyWith(
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
            ),
          const SizedBox(height: 8),
          Text(
            '${exampleLabel}x means 1 token used counts as $exampleLabel toward your limit.',
            style: GoogleFonts.inter(
              fontSize: 12,
              height: 1.4,
              color: palette.muted,
            ),
          ),
        ],
      ],
    );
  }
}
