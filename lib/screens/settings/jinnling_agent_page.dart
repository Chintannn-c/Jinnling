import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import '../../providers/agent_status_provider.dart';
import '../../theme/app_palette.dart';
import '../../widgets/design/app_primitives.dart';
import '../../widgets/settings/jinnling_agent_card.dart';
import 'plans_page.dart';

class JinnlingAgentPage extends StatelessWidget {
  const JinnlingAgentPage({super.key});

  static final DateFormat _dateFmt = DateFormat('d MMM y');

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final agent = context.watch<AgentStatusProvider>();
    final sub = agent.subscription;
    final planName = sub?.planName ?? 'Free';
    final isPaid = (sub?.plan ?? 'free') != 'free';
    final subtitle = isPaid && sub?.expiresAt != null
        ? 'Expires ${_dateFmt.format(sub!.expiresAt!.toLocal())}'
        : 'Pro, Max, and Ultra plans';

    return AppScaffold(
      title: 'Jinnling Agent',
      maxWidth: 760,
      actions: [
        IconButton(
          tooltip: 'Refresh',
          onPressed: () => context.read<AgentStatusProvider>().fetchStatus(),
          icon: Icon(Icons.refresh_rounded, size: 20, color: palette.text),
        ),
      ],
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 36),
        children: [
          const JinnlingAgentCard(),
          const AppSectionLabel(
            'Plan',
            padding: EdgeInsets.fromLTRB(4, 24, 4, 10),
          ),
          AppCard(
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const PlansPage()),
            ),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 40),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(
                          planName,
                          style: GoogleFonts.inter(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: palette.text,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          subtitle,
                          style: GoogleFonts.inter(
                            fontSize: 12.5,
                            color: palette.muted,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  Text(
                    'View plans',
                    style: GoogleFonts.inter(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: palette.accent,
                    ),
                  ),
                  const SizedBox(width: 2),
                  Icon(
                    Icons.chevron_right_rounded,
                    size: 18,
                    color: palette.muted,
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
