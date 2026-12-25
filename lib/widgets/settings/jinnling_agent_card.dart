import 'dart:async';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import '../../models/agent_status.dart';
import '../../providers/agent_status_provider.dart';
import '../../theme/app_palette.dart';
import '../design/app_primitives.dart';

/// Shows a one-time SnackBar when a plan expiry/change forces switching models.
void showAgentFallbackNoticeIfNeeded(
  BuildContext context,
  AgentStatusProvider agent,
) {
  final notice = agent.modelFallbackNotice;
  if (notice == null) return;
  WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!context.mounted) return;
    final msg = agent.consumeModelFallbackNotice();
    if (msg == null) return;
    final palette = AppPalette.of(context);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          msg,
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
  });
}

/// Unified "Jinnling Agent" card: single live usage bar, reset time + countdown,
/// and model picker showing only models included in the user's current plan.
class JinnlingAgentCard extends StatefulWidget {
  const JinnlingAgentCard({super.key});

  @override
  State<JinnlingAgentCard> createState() => _JinnlingAgentCardState();
}

class _JinnlingAgentCardState extends State<JinnlingAgentCard> {
  static final DateFormat _timeFmt = DateFormat.jm();
  static final DateFormat _dateTimeFmt = DateFormat('d MMM, jm');

  bool _expanded = true;
  Timer? _tickTimer;
  DateTime? _lastAutoRefreshAt;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      context.read<AgentStatusProvider>().fetchStatus(silent: false);
    });
    _tickTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      _refreshIfExpired();
      if (!_expanded) return;
      final agent = context.read<AgentStatusProvider>();
      final resetAt = agent.status?.windowLimit?.resetAt;
      if (resetAt != null && resetAt.isAfter(agent.nowUtc)) {
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    _tickTimer?.cancel();
    super.dispose();
  }

  void _refreshIfExpired() {
    final agent = context.read<AgentStatusProvider>();
    final resetAt = agent.status?.windowLimit?.resetAt;
    if (resetAt == null) return;
    if (!resetAt.isAfter(agent.nowUtc) &&
        (_lastAutoRefreshAt == null ||
            DateTime.now().difference(_lastAutoRefreshAt!) >
                const Duration(seconds: 10))) {
      _lastAutoRefreshAt = DateTime.now();
      unawaited(agent.fetchStatus(silent: true));
    }
  }

  TextStyle _mono(Color color, {double size = 12}) => GoogleFonts.jetBrainsMono(
        fontSize: size,
        color: color,
      ).copyWith(fontFeatures: const [FontFeature.tabularFigures()]);

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final agent = context.watch<AgentStatusProvider>();
    showAgentFallbackNoticeIfNeeded(context, agent);
    final st = agent.status;
    final win = st?.windowLimit;
    final now = agent.nowUtc;
    final limitReached = st?.isLimitReached ?? false;
    final visibleModels = agent.allowedModelOptions;

    return AppCard(
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            onTap: () => setState(() => _expanded = !_expanded),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 14, 14),
              child: Row(
                children: [
                  Icon(Icons.hub_outlined, size: 17, color: palette.accent),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Jinnling Agent',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.inter(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w600,
                        color: palette.text,
                      ),
                    ),
                  ),
                  if (limitReached) ...[
                    AppPill(label: 'Limit reached', color: palette.danger),
                    const SizedBox(width: 6),
                  ] else if (agent.isLoading && st == null) ...[
                    SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: palette.accent,
                      ),
                    ),
                    const SizedBox(width: 8),
                  ],
                  Icon(
                    _expanded
                        ? Icons.expand_less_rounded
                        : Icons.expand_more_rounded,
                    size: 20,
                    color: palette.muted,
                  ),
                ],
              ),
            ),
          ),
          if (_expanded) ...[
            if (agent.error != null && st == null) ...[
              Divider(height: 1, thickness: 1, color: palette.border),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        agent.error!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GoogleFonts.inter(fontSize: 12.5, color: palette.danger),
                      ),
                    ),
                    TextButton(
                      onPressed: () => agent.fetchStatus(),
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      child: Text(
                        'Retry',
                        style: GoogleFonts.inter(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: palette.accent,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ] else if (st != null) ...[
              Divider(height: 1, thickness: 1, color: palette.border),
              // Single live usage bar + exact reset clock time & countdown
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
                child: _buildUsageBar(palette, win, now, limitReached),
              ),
              Divider(height: 1, thickness: 1, color: palette.border),
              // Show only models included in the user's current plan (no lock icons or Paid badges)
              for (int i = 0; i < visibleModels.length; i++) ...[
                if (i > 0)
                  Divider(height: 1, thickness: 1, color: palette.border),
                _buildPickerRow(
                  palette,
                  label: visibleModels[i].readableName,
                  selected: agent.selectedModelId == visibleModels[i].id,
                  enabled: !limitReached && visibleModels[i].available,
                  statusHint: visibleModels[i].available ? null : 'Unavailable',
                  icon: AgentModelIcon(
                    model: visibleModels[i].model,
                    fallbackColor: palette.muted,
                  ),
                  onTap: () => agent.selectModel(visibleModels[i].id),
                ),
              ],
            ],
          ],
        ],
      ),
    );
  }

  Widget _buildUsageBar(
    AppPalette palette,
    AgentWindowLimit? win,
    DateTime now,
    bool limitReached,
  ) {
    final monthlyReached = win?.monthlyLimitReached ?? false;
    final ratio = monthlyReached ? 1.0 : (win?.tokensRatio ?? 0.0).clamp(0.0, 1.0);
    final pct = monthlyReached ? 100 : (win?.tokensPercent ?? 0);
    final barColor = limitReached
        ? palette.danger
        : (pct >= 80 ? palette.warning : palette.accent);

    final resetAt = win?.resetAt;
    final String resetLabel;
    if (resetAt != null) {
      final localTime = (monthlyReached ? _dateTimeFmt : _timeFmt)
          .format(resetAt.toLocal());
      final countdown = formatAgentCountdown(resetAt.difference(now));
      resetLabel = 'Resets $localTime · $countdown';
    } else {
      resetLabel = 'Starts on first use';
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: Container(
            height: 6,
            color: palette.chipSurface,
            alignment: Alignment.centerLeft,
            child: FractionallySizedBox(
              widthFactor: ratio,
              child: Container(color: barColor),
            ),
          ),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Text(
              monthlyReached
                  ? 'Monthly limit reached'
                  : (limitReached ? 'Limit reached' : '$pct% used'),
              maxLines: 1,
              style: GoogleFonts.inter(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: limitReached ? palette.danger : palette.text,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                resetLabel,
                textAlign: TextAlign.right,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: _mono(
                  limitReached ? palette.warning : palette.muted,
                  size: 11.5,
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildPickerRow(
    AppPalette palette, {
    required String label,
    required bool selected,
    required bool enabled,
    required Widget icon,
    required VoidCallback onTap,
    String? statusHint,
  }) {
    return InkWell(
      onTap: enabled ? onTap : null,
      child: Opacity(
        opacity: enabled ? 1.0 : 0.45,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            child: Row(
              children: [
                icon,
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: GoogleFonts.inter(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w500,
                      color: palette.text,
                    ),
                  ),
                ),
                if (statusHint != null) ...[
                  const SizedBox(width: 8),
                  Text(
                    statusHint,
                    style: GoogleFonts.inter(fontSize: 11.5, color: palette.muted),
                  ),
                ],
                const SizedBox(width: 10),
                Icon(
                  selected
                      ? Icons.radio_button_checked_rounded
                      : Icons.radio_button_off_rounded,
                  size: 18,
                  color: selected ? palette.accent : palette.muted,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Crisp brand vector marks for Gemini and Qwen without extra packages.
class AgentModelIcon extends StatelessWidget {
  const AgentModelIcon({
    super.key,
    required this.model,
    required this.fallbackColor,
    this.size = 15,
  });

  final String model;
  final Color fallbackColor;
  final double size;

  @override
  Widget build(BuildContext context) {
    final lower = model.toLowerCase();
    final _ModelMark mark;
    if (lower.contains('gemini') || lower.contains('gemma')) {
      mark = _ModelMark.gemini;
    } else if (lower.contains('qwen')) {
      mark = _ModelMark.qwen;
    } else {
      return Icon(Icons.memory_rounded, size: size, color: fallbackColor);
    }
    return CustomPaint(
      size: Size.square(size),
      painter: _ModelMarkPainter(mark, AppPalette.of(context).surface),
    );
  }
}

enum _ModelMark { gemini, qwen }

class _ModelMarkPainter extends CustomPainter {
  const _ModelMarkPainter(this.mark, this.cutoutColor);
  final _ModelMark mark;
  final Color cutoutColor;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    switch (mark) {
      case _ModelMark.gemini:
        final path = Path()
          ..moveTo(w * 0.5, 0)
          ..quadraticBezierTo(w * 0.53, h * 0.47, w, h * 0.5)
          ..quadraticBezierTo(w * 0.53, h * 0.53, w * 0.5, h)
          ..quadraticBezierTo(w * 0.47, h * 0.53, 0, h * 0.5)
          ..quadraticBezierTo(w * 0.47, h * 0.47, w * 0.5, 0)
          ..close();
        final paint = Paint()
          ..shader = const LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color(0xFF4285F4), Color(0xFF9B72CB), Color(0xFFD96570)],
          ).createShader(Rect.fromLTWH(0, 0, w, h));
        canvas.drawPath(path, paint);

      case _ModelMark.qwen:
        final cx = w / 2;
        final cy = h / 2;
        final hex = Path();
        for (int i = 0; i < 6; i++) {
          final isEven = i.isEven;
          final x = cx + (isEven ? 0.0 : (i == 1 || i == 2 ? 0.46 : -0.46)) * w;
          final y = cy +
              (i == 0
                  ? -0.48
                  : i == 3
                      ? 0.48
                      : (i == 1 || i == 5 ? -0.24 : 0.24)) *
                  h;
          if (i == 0) {
            hex.moveTo(x, y);
          } else {
            hex.lineTo(x, y);
          }
        }
        hex.close();
        final paint = Paint()
          ..shader = const LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color(0xFF7B6EF6), Color(0xFF5143E5)],
          ).createShader(Rect.fromLTWH(0, 0, w, h))
          ..style = PaintingStyle.fill;
        canvas.drawPath(hex, paint);
        final inner = Path()
          ..moveTo(cx, h * 0.24)
          ..lineTo(w * 0.74, cy)
          ..lineTo(cx, h * 0.76)
          ..lineTo(w * 0.26, cy)
          ..close();
        canvas.drawPath(inner, Paint()..color = cutoutColor);
        final dot = Path()
          ..moveTo(cx, h * 0.36)
          ..lineTo(w * 0.62, cy)
          ..lineTo(cx, h * 0.64)
          ..lineTo(w * 0.38, cy)
          ..close();
        canvas.drawPath(dot, paint);
    }
  }

  @override
  bool shouldRepaint(covariant _ModelMarkPainter oldDelegate) =>
      oldDelegate.mark != mark || oldDelegate.cutoutColor != cutoutColor;
}
