import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import '../theme/app_palette.dart';
import '../theme/motion.dart';
import 'design/app_primitives.dart';

class CriticCard extends StatefulWidget {
  final Map<String, dynamic> critique;
  final bool isLoading;
  final VoidCallback onReanalyze;

  const CriticCard({
    super.key,
    required this.critique,
    required this.isLoading,
    required this.onReanalyze,
  });

  @override
  State<CriticCard> createState() => _CriticCardState();
}

class _CriticCardState extends State<CriticCard>
    with SingleTickerProviderStateMixin {
  bool _isExpanded = true;
  late final AnimationController _animationController;
  late final Animation<double> _expandAnimation;

  @override
  void initState() {
    super.initState();
    _animationController = AnimationController(
      vsync: this,
      duration: AppMotion.normal,
    );
    _expandAnimation = CurvedAnimation(
      parent: _animationController,
      curve: AppMotion.standard,
    );
    _animationController.value = 1.0;
  }

  @override
  void dispose() {
    _animationController.dispose();
    super.dispose();
  }

  void _toggleExpanded() {
    setState(() {
      _isExpanded = !_isExpanded;
      if (_isExpanded) {
        _animationController.forward();
      } else {
        _animationController.reverse();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);

    if (widget.isLoading) {
      return AppCard(
        radius: 16,
        margin: const EdgeInsets.symmetric(vertical: 12),
        padding: const EdgeInsets.all(16),
        child: Row(
          children: [
            SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(
                color: palette.accent,
                strokeWidth: 2,
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Reviewing code...',
                    style: GoogleFonts.inter(
                      fontWeight: FontWeight.w600,
                      color: palette.text,
                      fontSize: 14,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'Checking security, performance, and conventions.',
                    style: GoogleFonts.inter(
                      color: palette.muted,
                      fontSize: 12.5,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    final score = (widget.critique['overall_score'] as num?)?.toInt() ?? 7;
    final summary =
        (widget.critique['summary'] ?? 'No review summary provided.').toString();
    final securityIssues = List<Map<String, dynamic>>.from(
      widget.critique['security_issues'] ?? const [],
    );
    final performanceNotes = List<Map<String, dynamic>>.from(
      widget.critique['performance_notes'] ?? const [],
    );
    final suggestions = List<Map<String, dynamic>>.from(
      widget.critique['suggestions'] ?? const [],
    );

    final Color scoreColor = score < 5
        ? palette.danger
        : (score < 8 ? palette.warning : palette.accent);

    return AppCard(
      radius: 16,
      margin: const EdgeInsets.symmetric(vertical: 12),
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            onTap: _toggleExpanded,
            borderRadius: BorderRadius.vertical(
              top: const Radius.circular(16),
              bottom: Radius.circular(_isExpanded ? 0 : 16),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              child: Row(
                children: [
                  Container(
                    width: 34,
                    height: 34,
                    decoration: BoxDecoration(
                      color: scoreColor.withValues(alpha: 0.12),
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: scoreColor.withValues(alpha: 0.5),
                      ),
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      '$score',
                      style: GoogleFonts.inter(
                        fontWeight: FontWeight.w700,
                        color: scoreColor,
                        fontSize: 14,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Code review',
                          style: GoogleFonts.inter(
                            fontWeight: FontWeight.w600,
                            color: palette.text,
                            fontSize: 14,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          summary,
                          style: GoogleFonts.inter(
                            color: palette.muted,
                            fontSize: 12.5,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    icon: Icon(
                      Icons.refresh_rounded,
                      size: 18,
                      color: palette.muted,
                    ),
                    tooltip: 'Re-analyze code',
                    onPressed: widget.onReanalyze,
                  ),
                  RotationTransition(
                    turns: Tween(begin: 0.0, end: 0.5).animate(_expandAnimation),
                    child: Icon(
                      Icons.keyboard_arrow_down_rounded,
                      color: palette.muted,
                    ),
                  ),
                ],
              ),
            ),
          ),
          SizeTransition(
            sizeFactor: _expandAnimation,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Divider(height: 1, color: palette.border),
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _buildSectionHeader(
                        palette,
                        'Security',
                        Icons.shield_outlined,
                        securityIssues.length,
                      ),
                      const SizedBox(height: 8),
                      if (securityIssues.isEmpty)
                        _buildEmptyLabel(palette, 'No security issues found.')
                      else
                        ...securityIssues.map((issue) {
                          final severity =
                              issue['severity']?.toString().toUpperCase() ?? 'LOW';
                          final desc = (issue['description'] ?? '').toString();
                          final line = issue['line'] ?? 0;
                          final sevColor = severity == 'HIGH'
                              ? palette.danger
                              : (severity == 'MEDIUM'
                                  ? palette.warning
                                  : palette.muted);
                          return _buildIssueTile(
                            palette,
                            'Line $line · $desc',
                            severity,
                            sevColor,
                          );
                        }),
                      const SizedBox(height: 16),
                      _buildSectionHeader(
                        palette,
                        'Performance',
                        Icons.speed_outlined,
                        performanceNotes.length,
                      ),
                      const SizedBox(height: 8),
                      if (performanceNotes.isEmpty)
                        _buildEmptyLabel(palette, 'No performance issues found.')
                      else
                        ...performanceNotes.map((note) {
                          final impact =
                              note['impact']?.toString().toUpperCase() ?? 'LOW';
                          final desc = (note['description'] ?? '').toString();
                          final impColor = impact == 'HIGH'
                              ? palette.danger
                              : (impact == 'MEDIUM'
                                  ? palette.warning
                                  : palette.muted);
                          return _buildIssueTile(
                            palette,
                            desc,
                            impact,
                            impColor,
                          );
                        }),
                      const SizedBox(height: 16),
                      _buildSectionHeader(
                        palette,
                        'Suggestions',
                        Icons.lightbulb_outline_rounded,
                        suggestions.length,
                      ),
                      const SizedBox(height: 8),
                      if (suggestions.isEmpty)
                        _buildEmptyLabel(palette, 'Follows best practices.')
                      else
                        ...suggestions.map((suggestion) {
                          final desc =
                              (suggestion['description'] ?? '').toString();
                          return Container(
                            margin: const EdgeInsets.only(bottom: 8),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 8,
                            ),
                            decoration: BoxDecoration(
                              color: palette.chipSurface,
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(color: palette.border),
                            ),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Icon(
                                  Icons.chevron_right_rounded,
                                  color: palette.accent,
                                  size: 16,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    desc,
                                    style: GoogleFonts.inter(
                                      color: palette.text,
                                      fontSize: 13,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          );
                        }),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSectionHeader(
    AppPalette palette,
    String title,
    IconData icon,
    int count,
  ) {
    return Row(
      children: [
        Icon(icon, color: palette.muted, size: 17),
        const SizedBox(width: 8),
        Text(
          title,
          style: GoogleFonts.inter(
            fontWeight: FontWeight.w600,
            color: palette.text,
            fontSize: 13.5,
          ),
        ),
        const SizedBox(width: 8),
        AppPill(label: '$count'),
      ],
    );
  }

  Widget _buildEmptyLabel(AppPalette palette, String text) {
    return Padding(
      padding: const EdgeInsets.only(left: 25, top: 2, bottom: 2),
      child: Text(
        text,
        style: GoogleFonts.inter(color: palette.muted, fontSize: 12.5),
      ),
    );
  }

  Widget _buildIssueTile(
    AppPalette palette,
    String desc,
    String badgeText,
    Color badgeColor,
  ) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: palette.chipSurface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: palette.border),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AppPill(label: badgeText, color: badgeColor),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              desc,
              style: GoogleFonts.inter(color: palette.text, fontSize: 13),
            ),
          ),
        ],
      ),
    );
  }
}
