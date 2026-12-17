import 'dart:async';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';
import '../../providers/session_provider.dart';
import '../../providers/settings_provider.dart';
import '../../services/notification_service.dart';
import '../../theme/app_palette.dart';
import '../../widgets/design/app_primitives.dart';
import '../../widgets/settings/settings_toggle.dart';

class PrivacySecurityPage extends StatefulWidget {
  const PrivacySecurityPage({super.key});

  @override
  State<PrivacySecurityPage> createState() => _PrivacySecurityPageState();
}

class _PrivacySecurityPageState extends State<PrivacySecurityPage> {
  StreamSubscription? _rawMessageSub;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        context.read<SessionProvider>().fetchSessions();
      }
    });

    _rawMessageSub = NotificationService().rawMessageStream.listen((event) {
      if (event['type'] == 'session_revoked_event' ||
          event['type'] == 'all_sessions_revoked_event') {
        if (mounted) {
          context.read<SessionProvider>().fetchSessions();
        }
      }
    });
  }

  @override
  void dispose() {
    _rawMessageSub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final sp = context.watch<SettingsProvider>();
    final sessionProvider = context.watch<SessionProvider>();
    final sessions = sessionProvider.sessions;

    return AppScaffold(
      title: 'Privacy & Security',
      maxWidth: 760,
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
        children: [
          AppCard(
            child: Row(
              children: [
                Container(
                  width: 52,
                  height: 52,
                  decoration: BoxDecoration(
                    color: palette.accentSoft,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: palette.success.withValues(alpha: 0.35),
                    ),
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    'A+',
                    style: GoogleFonts.inter(
                      fontSize: 20,
                      fontWeight: FontWeight.w700,
                      color: palette.success,
                    ),
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Security posture',
                        style: GoogleFonts.inter(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          color: palette.text,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Core protections and session controls are active.',
                        style: GoogleFonts.inter(
                          fontSize: 13,
                          color: palette.muted,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),

          const AppSectionLabel('Active sessions'),
          AppCard(
            padding: EdgeInsets.zero,
            child: _buildSessionsBody(context, palette, sessionProvider, sessions),
          ),

          const AppSectionLabel('Controls'),
          SettingsToggle(
            label: 'Prompt injection protection',
            subtitle: 'Block malicious prompt patterns',
            icon: Icons.shield_outlined,
            value: sp.promptInjectionProtection,
            onChanged: (v) =>
                sp.updateSecuritySettings(promptInjectionProtection: v),
            accentColor: palette.accent,
          ),
          SettingsToggle(
            label: 'Sandboxed execution',
            subtitle: 'Run untrusted code inside isolated containers',
            icon: Icons.view_in_ar_outlined,
            value: sp.sandboxedExecution,
            onChanged: (v) => sp.updateSecuritySettings(sandboxedExecution: v),
            accentColor: palette.accent,
          ),
          SettingsToggle(
            label: 'End-to-end encryption',
            subtitle: 'Protect session payloads in transit and at rest',
            icon: Icons.lock_outline_rounded,
            value: sp.endToEndEncryption,
            onChanged: (v) => sp.updateSecuritySettings(endToEndEncryption: v),
            accentColor: palette.accent,
          ),
          SettingsToggle(
            label: 'Audit trail logging',
            subtitle: 'Record agent and tool execution events',
            icon: Icons.history_rounded,
            value: sp.auditTrailLogging,
            onChanged: (v) => sp.updateSecuritySettings(auditTrailLogging: v),
            accentColor: palette.accent,
          ),
        ],
      ),
    );
  }

  Widget _buildSessionsBody(
    BuildContext context,
    AppPalette palette,
    SessionProvider sessionProvider,
    List<UserSession> sessions,
  ) {
    if (sessionProvider.isLoading && sessions.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(24),
        child: Center(
          child: SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: palette.accent,
            ),
          ),
        ),
      );
    }

    if (sessionProvider.error != null && sessions.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          children: [
            Text(
              sessionProvider.error!,
              textAlign: TextAlign.center,
              style: GoogleFonts.inter(fontSize: 13, color: palette.muted),
            ),
            const SizedBox(height: 10),
            TextButton(
              onPressed: () => sessionProvider.fetchSessions(),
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
      );
    }

    if (sessions.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(20),
        child: Center(
          child: Text(
            'No active sessions found.',
            style: GoogleFonts.inter(fontSize: 13, color: palette.muted),
          ),
        ),
      );
    }

    return Column(
      children: [
        for (int i = 0; i < sessions.length; i++) ...[
          if (i > 0) Divider(height: 1, thickness: 1, color: palette.border),
          _sessionRow(context, palette, sessions[i]),
        ],
        if (sessions.any((s) => !s.isCurrent)) ...[
          Divider(height: 1, thickness: 1, color: palette.border),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: TextButton.icon(
              onPressed: () async {
                final ok = await context
                    .read<SessionProvider>()
                    .revokeAllOtherSessions();
                if (ok && context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(
                        'Revoked all other sessions.',
                        style: GoogleFonts.inter(color: palette.text),
                      ),
                      backgroundColor: palette.surface,
                      behavior: SnackBarBehavior.floating,
                    ),
                  );
                }
              },
              icon: Icon(
                Icons.phonelink_erase_outlined,
                size: 16,
                color: palette.danger,
              ),
              label: Text(
                'Revoke all other sessions',
                style: GoogleFonts.inter(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: palette.danger,
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _sessionRow(
    BuildContext context,
    AppPalette palette,
    UserSession session,
  ) {
    final status = session.isCurrent
        ? 'Current session'
        : 'Last active ${_formatDateTime(session.lastSeen)} · ${session.ipAddress}';

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: palette.chipSurface,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: palette.border),
            ),
            child: Icon(
              _platformIcon(session.platform),
              size: 17,
              color: session.isCurrent ? palette.accent : palette.muted,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        '${session.deviceName} — ${session.browser}',
                        overflow: TextOverflow.ellipsis,
                        style: GoogleFonts.inter(
                          fontSize: 13,
                          fontWeight: FontWeight.w500,
                          color: palette.text,
                        ),
                      ),
                    ),
                    if (session.isCurrent) ...[
                      const SizedBox(width: 8),
                      AppPill(label: 'Active', color: palette.success),
                    ],
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  status,
                  style: GoogleFonts.inter(fontSize: 12, color: palette.muted),
                ),
              ],
            ),
          ),
          if (!session.isCurrent)
            TextButton(
              onPressed: () async {
                final messenger = ScaffoldMessenger.of(context);
                final ok = await context
                    .read<SessionProvider>()
                    .revokeSession(session.id);
                if (ok) {
                  messenger.showSnackBar(
                    SnackBar(
                      content: Text(
                        'Revoked session for ${session.deviceName}.',
                        style: GoogleFonts.inter(color: palette.text),
                      ),
                      backgroundColor: palette.surface,
                      behavior: SnackBarBehavior.floating,
                    ),
                  );
                }
              },
              child: Text(
                'Revoke',
                style: GoogleFonts.inter(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: palette.danger,
                ),
              ),
            ),
        ],
      ),
    );
  }

  IconData _platformIcon(String platform) {
    switch (platform.toLowerCase()) {
      case 'android':
        return Icons.phone_android_rounded;
      case 'ios':
        return Icons.phone_iphone_rounded;
      case 'desktop':
        return Icons.computer_rounded;
      default:
        return Icons.language_rounded;
    }
  }

  String _formatDateTime(DateTime dt) {
    final diff = DateTime.now().difference(dt);
    if (diff.inSeconds < 60) return 'just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    return '${diff.inDays}d ago';
  }
}
