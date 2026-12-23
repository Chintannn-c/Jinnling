import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';
import '../../config/api_config.dart';
import '../../providers/auth_provider.dart';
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
  String _postureGrade = '—';
  String _postureSummary = 'Checking server security settings...';
  bool _promptInjectionProtection = true;
  bool _auditTrailLogging = true;
  bool _sandboxedExecution = true;
  bool _endToEndEncryption = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        context.read<SessionProvider>().fetchSessions();
        _fetchSecuritySettings();
      }
    });

    _rawMessageSub = NotificationService().rawMessageStream.listen((event) {
      if (event['type'] == 'session_revoked_event' ||
          event['type'] == 'all_sessions_revoked_event') {
        if (mounted) {
          context.read<SessionProvider>().fetchSessions();
          _fetchSecuritySettings();
        }
      }
    });
  }

  Future<void> _fetchSecuritySettings() async {
    final token = context.read<AuthProvider>().user?.token;
    if (token == null || token.isEmpty) return;
    try {
      final resp = await http.get(
        Uri.parse('${ApiConfig.baseUrl}/api/security/settings'),
        headers: {'Authorization': 'Bearer $token'},
      );
      if (resp.statusCode != 200) return;
      final data = jsonDecode(resp.body) as Map<String, dynamic>;
      final sec = (data['security_settings'] as Map?) ?? {};
      if (!mounted) return;
      setState(() {
        _promptInjectionProtection = sec['prompt_injection_protection'] ?? true;
        _auditTrailLogging = sec['audit_trail_logging'] ?? true;
        _sandboxedExecution = sec['sandboxed_execution'] ?? true;
        _endToEndEncryption = sec['end_to_end_encryption'] ?? false;
        _postureGrade = (data['posture_grade'] ?? '—').toString();
        _postureSummary = (data['posture_summary'] ?? '').toString();
      });
    } catch (_) {
      if (mounted) {
        setState(() => _postureSummary = 'Could not reach security endpoint.');
      }
    }
  }

  Future<void> _updateFlag({
    bool? promptInjectionProtection,
    bool? auditTrailLogging,
  }) async {
    final prevPrompt = _promptInjectionProtection;
    final prevAudit = _auditTrailLogging;
    setState(() {
      if (promptInjectionProtection != null) {
        _promptInjectionProtection = promptInjectionProtection;
      }
      if (auditTrailLogging != null) {
        _auditTrailLogging = auditTrailLogging;
      }
    });

    final token = context.read<AuthProvider>().user?.token;
    if (token == null) return;
    try {
      final resp = await http.post(
        Uri.parse('${ApiConfig.baseUrl}/api/security/settings'),
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $token',
        },
        body: jsonEncode({
          'prompt_injection_protection': ?promptInjectionProtection,
          'audit_trail_logging': ?auditTrailLogging,
        }),
      );
      if (resp.statusCode != 200) throw Exception('HTTP ${resp.statusCode}');
      if (!mounted) return;
      context.read<SettingsProvider>().updateSecuritySettings(
            promptInjectionProtection: promptInjectionProtection,
            auditTrailLogging: auditTrailLogging,
          );
      await _fetchSecuritySettings();
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _promptInjectionProtection = prevPrompt;
        _auditTrailLogging = prevAudit;
      });
    }
  }

  @override
  void dispose() {
    _rawMessageSub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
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
                    _postureGrade,
                    style: GoogleFonts.inter(
                      fontSize: 20,
                      fontWeight: FontWeight.w700,
                      color: _postureGrade == 'C' ? palette.danger : palette.success,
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
                        _postureSummary,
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
            subtitle: 'Block malicious prompt patterns (synced to server)',
            icon: Icons.shield_outlined,
            value: _promptInjectionProtection,
            onChanged: (v) => _updateFlag(promptInjectionProtection: v),
            accentColor: palette.accent,
          ),
          SettingsToggle(
            label: 'Audit trail logging',
            subtitle: 'Record agent and tool execution events (synced to server)',
            icon: Icons.history_rounded,
            value: _auditTrailLogging,
            onChanged: (v) => _updateFlag(auditTrailLogging: v),
            accentColor: palette.accent,
          ),
          const AppSectionLabel('Server capabilities (read-only)'),
          AppCard(
            padding: EdgeInsets.zero,
            child: Column(
              children: [
                ListTile(
                  leading: Icon(Icons.view_in_ar_outlined, size: 18, color: palette.accent),
                  title: Text('Sandboxed execution', style: GoogleFonts.inter(fontSize: 14, color: palette.text)),
                  subtitle: Text(
                    _sandboxedExecution
                        ? 'Native host execution disabled on server'
                        : 'Native host execution enabled on server',
                    style: GoogleFonts.inter(fontSize: 12, color: palette.muted),
                  ),
                  trailing: AppPill(
                    label: _sandboxedExecution ? 'Protected' : 'Native',
                    color: _sandboxedExecution ? palette.success : palette.warning,
                  ),
                ),
                Divider(height: 1, thickness: 1, color: palette.border),
                ListTile(
                  leading: Icon(Icons.lock_outline_rounded, size: 18, color: palette.accent),
                  title: Text('Transport & key encryption', style: GoogleFonts.inter(fontSize: 14, color: palette.text)),
                  subtitle: Text(
                    _endToEndEncryption
                        ? 'End-to-end encrypted'
                        : 'AES at rest for API keys (not full E2E)',
                    style: GoogleFonts.inter(fontSize: 12, color: palette.muted),
                  ),
                  trailing: AppPill(
                    label: _endToEndEncryption ? 'E2E' : 'At rest',
                    color: palette.muted,
                  ),
                ),
              ],
            ),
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
