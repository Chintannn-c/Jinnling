import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import '../theme/app_palette.dart';

/// Scrollable, keyboard-safe bottom sheet for clarifying questions before
/// generating a build plan. Returns:
/// - `null` if dismissed/cancelled
/// - `{}` if user tapped "Skip"
/// - non-empty map of question -> answer if user tapped "Generate plan"
Future<Map<String, String>?> showPlanQuestionsSheet(
  BuildContext context, {
  required List<String> questions,
}) {
  final palette = AppPalette.of(context);
  return showModalBottomSheet<Map<String, String>>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: palette.surface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (ctx) => _PlanQuestionsSheetBody(questions: questions),
  );
}

class _PlanQuestionsSheetBody extends StatefulWidget {
  final List<String> questions;

  const _PlanQuestionsSheetBody({required this.questions});

  @override
  State<_PlanQuestionsSheetBody> createState() =>
      _PlanQuestionsSheetBodyState();
}

class _PlanQuestionsSheetBodyState extends State<_PlanQuestionsSheetBody> {
  final Map<int, TextEditingController> _ctrls = {};

  TextEditingController _ctrlFor(int i) =>
      _ctrls.putIfAbsent(i, () => TextEditingController());

  @override
  void dispose() {
    for (final c in _ctrls.values) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    final screenHeight = MediaQuery.sizeOf(context).height;
    final maxSheetHeight = ((screenHeight - bottomInset).clamp(160.0, screenHeight)) * 0.85;

    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxSheetHeight),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: palette.border,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  Image.asset(
                    'assets/icon/jinnling_icon.png',
                    width: 20,
                    height: 20,
                    cacheWidth: 64,
                    cacheHeight: 64,
                    errorBuilder: (_, _, _) =>
                        Icon(Icons.help_outline_rounded, size: 18, color: palette.accent),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Quick questions before planning',
                      style: GoogleFonts.inter(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: palette.text,
                      ),
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(context),
                    icon: Icon(Icons.close_rounded, color: palette.muted, size: 20),
                    tooltip: 'Close',
                  ),
                ],
              ),
              const SizedBox(height: 10),
              for (var i = 0; i < widget.questions.length; i++) ...[
                Text(
                  '${i + 1}. ${widget.questions[i]}',
                  style: GoogleFonts.inter(
                    fontSize: 13.5,
                    height: 1.4,
                    color: palette.text,
                  ),
                ),
                const SizedBox(height: 6),
                TextField(
                  controller: _ctrlFor(i),
                  style: GoogleFonts.inter(fontSize: 14, color: palette.text),
                  minLines: 1,
                  maxLines: 3,
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: 'Your answer (optional)',
                    hintStyle: GoogleFonts.inter(fontSize: 13.5, color: palette.muted),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide(color: palette.border),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
              ],
              const SizedBox(height: 4),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: () => Navigator.pop(context, <String, String>{}),
                    child: Text(
                      'Skip',
                      style: GoogleFonts.inter(
                        fontWeight: FontWeight.w500,
                        color: palette.muted,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  ElevatedButton(
                    onPressed: () {
                      final answers = <String, String>{};
                      for (var i = 0; i < widget.questions.length; i++) {
                        final val = _ctrlFor(i).text.trim();
                        if (val.isNotEmpty) {
                          answers[widget.questions[i]] = val;
                        }
                      }
                      Navigator.pop(context, answers);
                    },
                    style: ElevatedButton.styleFrom(
                      backgroundColor: palette.buttonBg,
                      foregroundColor: palette.buttonFg,
                      elevation: 0,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    child: const Text('Generate plan'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
