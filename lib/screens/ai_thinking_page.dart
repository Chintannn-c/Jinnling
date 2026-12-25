import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';
import '../providers/chat_provider.dart';
import '../theme/app_palette.dart';
import '../theme/motion.dart';
import '../widgets/deep_process_view.dart';
import '../widgets/thinking_indicator.dart';

/// Inline AI thinking view used inside [ChatScreen].
class AiThinkingPage extends StatelessWidget {
  const AiThinkingPage({super.key});

  static const _genericLabels = {'', 'Ready', 'Thinking'};

  /// Whether the inline thinking view should be shown for the current turn.
  static bool isVisible(ChatProvider cp) =>
      cp.isOrchestrating && !cp.isStreaming;

  static String? _subtitleOf(ChatProvider cp) {
    final context = cp.currentContextStatus?.trim() ?? '';
    final text = context.isNotEmpty ? context : cp.activityLabel.trim();
    return _genericLabels.contains(text) ? null : text;
  }

  @override
  Widget build(BuildContext context) {
    final cp = context.read<ChatProvider>();

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const ThinkingIndicator(),
        Selector<ChatProvider, String?>(
          selector: (_, p) => _subtitleOf(p),
          builder: (context, subtitle, _) => _Subtitle(subtitle),
        ),
        ValueListenableBuilder<List<Map<String, String>>>(
          valueListenable: cp.activeAgentStatuses,
          builder: (_, roles, _) => roles.isEmpty
              ? const SizedBox.shrink()
              : DeepProcessView(
                  roles: roles,
                  liveRoles: cp.activeAgentStatuses,
                  isStreaming: true,
                ),
        ),
      ],
    );
  }
}

class _Subtitle extends StatelessWidget {
  const _Subtitle(this.text);

  final String? text;

  @override
  Widget build(BuildContext context) {
    final duration = AppMotion.duration(context, AppMotion.quick);
    final palette = AppPalette.of(context);
    final value = text;

    return Semantics(
      liveRegion: true,
      child: AnimatedSize(
        duration: duration,
        alignment: AlignmentDirectional.topStart,
        child: AnimatedSwitcher(
          duration: duration,
          layoutBuilder: (current, previous) => Stack(
            alignment: AlignmentDirectional.topStart,
            children: [...previous, if (current != null) current],
          ),
          child: value == null
              ? const SizedBox.shrink()
              : Padding(
                  key: ValueKey(value),
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(
                    value,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: GoogleFonts.inter(
                      fontSize: 13,
                      color: palette.muted,
                    ),
                  ),
                ),
        ),
      ),
    );
  }
}
