import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import '../theme/app_palette.dart';
import 'design/app_primitives.dart';
import 'diff_viewer.dart';

/// Modal card presenting a pre-write unified diff and asking the user
/// to Accept or Reject the proposed agent file modification.
class DiffApprovalModal extends StatelessWidget {
  final Map<String, dynamic> approval;
  final bool isDark;
  final VoidCallback onApprove;
  final VoidCallback onReject;

  const DiffApprovalModal({
    super.key,
    required this.approval,
    required this.isDark,
    required this.onApprove,
    required this.onReject,
  });

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final files = (approval['affected_files'] as List?)
            ?.map((e) => e.toString())
            .toList() ??
        const <String>[];
    final metadata = approval['metadata'] is Map
        ? Map<String, dynamic>.from(approval['metadata'] as Map)
        : const <String, dynamic>{};
    final diff = metadata['diff']?.toString() ?? '';
    final risk = approval['risk_level']?.toString().toUpperCase() ?? 'MEDIUM';
    final agent = approval['agent']?.toString() ?? 'agent';
    final desc = approval['description']?.toString() ??
        'Review proposed changes before writing to disk.';
    final maxHeight = MediaQuery.sizeOf(context).height * 0.82;

    return Positioned.fill(
      child: Container(
        color: Colors.black.withValues(alpha: 0.52),
        padding: const EdgeInsets.all(16),
        child: Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxHeight, maxWidth: 680),
            child: AppModalCard(
              maxWidth: 680,
              padding: const EdgeInsets.all(20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Icon(Icons.fact_check_outlined,
                          size: 20, color: palette.accent),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Approve proposed change',
                          style: GoogleFonts.inter(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                            color: palette.text,
                          ),
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                          color: palette.chipSurface,
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(color: palette.border),
                        ),
                        child: Text(
                          risk,
                          style: GoogleFonts.inter(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: palette.warning,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '$desc (requested by $agent)',
                    style: GoogleFonts.inter(
                      fontSize: 13,
                      color: palette.muted,
                    ),
                  ),
                  if (files.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: files
                          .map(
                            (f) => Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 8, vertical: 4),
                              decoration: BoxDecoration(
                                color: palette.chipSurface,
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(color: palette.border),
                              ),
                              child: Text(
                                f,
                                style: GoogleFonts.jetBrainsMono(
                                  fontSize: 11.5,
                                  color: palette.text,
                                ),
                              ),
                            ),
                          )
                          .toList(),
                    ),
                  ],
                  const SizedBox(height: 12),
                  Flexible(
                    child: SingleChildScrollView(
                      child: diff.trim().isNotEmpty
                          ? DiffViewer(diff: diff, isDark: isDark)
                          : Container(
                              width: double.infinity,
                              padding: const EdgeInsets.all(14),
                              decoration: BoxDecoration(
                                color: palette.chipSurface,
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(color: palette.border),
                              ),
                              child: Text(
                                'No textual diff provided for this action.',
                                style: GoogleFonts.inter(
                                  fontSize: 12.5,
                                  color: palette.muted,
                                ),
                              ),
                            ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      OutlinedButton(
                        onPressed: onReject,
                        style: OutlinedButton.styleFrom(
                          side: BorderSide(color: palette.border),
                          foregroundColor: palette.text,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                        ),
                        child: const Text('Reject'),
                      ),
                      const SizedBox(width: 10),
                      FilledButton(
                        onPressed: onApprove,
                        style: FilledButton.styleFrom(
                          backgroundColor: palette.accent,
                          foregroundColor: Colors.white,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                        ),
                        child: const Text('Accept changes'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
