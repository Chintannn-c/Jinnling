import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';
import '../providers/auth_provider.dart';
import '../theme/app_palette.dart';
import '../widgets/design/app_primitives.dart';
import '../widgets/settings/glow_icon.dart';
import 'settings/about_page.dart';
import 'settings/account_page.dart';
import 'settings/appearance_page.dart';
import 'settings/editor_page.dart';
import 'settings/help_faq_page.dart';
import 'settings/jinnling_agent_page.dart';
import 'settings/notifications_page.dart';
import 'settings/privacy_security_page.dart';
import 'settings/storage_page.dart';

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final auth = context.watch<AuthProvider>();
    final user = auth.user;

    final displayName = (user?.fullName?.trim().isNotEmpty ?? false)
        ? user!.fullName!.trim()
        : (user?.email ?? 'Workspace User');
    final initial =
        displayName.isNotEmpty ? displayName[0].toUpperCase() : 'U';

    return AppScaffold(
      title: 'Settings',
      maxWidth: 760,
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
        children: [
          AppCard(
            onTap: () => _push(context, const AccountPage()),
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                CircleAvatar(
                  radius: 22,
                  backgroundColor: palette.accentSoft,
                  backgroundImage: (user?.pictureUrl != null &&
                          user!.pictureUrl!.isNotEmpty)
                      ? NetworkImage(user.pictureUrl!)
                      : null,
                  child: (user?.pictureUrl == null ||
                          user!.pictureUrl!.isEmpty)
                      ? Text(
                          initial,
                          style: GoogleFonts.inter(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                            color: palette.accent,
                          ),
                        )
                      : null,
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        displayName,
                        style: GoogleFonts.inter(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          color: palette.text,
                        ),
                      ),
                      if (user?.email != null) ...[
                        const SizedBox(height: 2),
                        Text(
                          user!.email,
                          overflow: TextOverflow.ellipsis,
                          style: GoogleFonts.inter(
                            fontSize: 13,
                            color: palette.muted,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                Icon(
                  Icons.chevron_right_rounded,
                  size: 20,
                  color: palette.muted,
                ),
              ],
            ),
          ),

          const AppSectionLabel('Workspace'),
          _SettingsGroup(
            items: [
              _SettingsNavItem(
                icon: Icons.person_outline_rounded,
                title: 'Account & Profile',
                subtitle: 'Profile details, sessions, connected login',
                onTap: () => _push(context, const AccountPage()),
              ),
              _SettingsNavItem(
                icon: Icons.auto_awesome_rounded,
                title: 'Jinnling Agent',
                subtitle: 'Model usage limits and refresh timers',
                onTap: () => _push(context, const JinnlingAgentPage()),
              ),
              _SettingsNavItem(
                icon: Icons.code_rounded,
                title: 'Code Editor',
                subtitle: 'Font size, indentation, syntax preferences',
                onTap: () => _push(context, const EditorPage()),
              ),
            ],
          ),

          const AppSectionLabel('Preferences'),
          _SettingsGroup(
            items: [
              _SettingsNavItem(
                icon: Icons.palette_outlined,
                title: 'Appearance',
                subtitle: 'Light, Dark, or follow system theme',
                onTap: () => _push(context, const AppearancePage()),
              ),
              _SettingsNavItem(
                icon: Icons.notifications_none_rounded,
                title: 'Notifications',
                subtitle: 'Push alerts, quiet hours, webhooks',
                onTap: () => _push(context, const NotificationsPage()),
              ),
            ],
          ),

          const AppSectionLabel('Data & Privacy'),
          _SettingsGroup(
            items: [
              _SettingsNavItem(
                icon: Icons.storage_outlined,
                title: 'Storage & Cache',
                subtitle: 'Offline cache, workspace index size',
                onTap: () => _push(context, const StoragePage()),
              ),
              _SettingsNavItem(
                icon: Icons.shield_outlined,
                title: 'Privacy & Security',
                subtitle: 'Telemetry, audit logs, workspace boundaries',
                onTap: () => _push(context, const PrivacySecurityPage()),
              ),
              _SettingsNavItem(
                icon: Icons.help_outline_rounded,
                title: 'Help & FAQ',
                subtitle: 'Quick start guide and common questions',
                onTap: () => _push(context, const HelpFaqPage()),
              ),
              _SettingsNavItem(
                icon: Icons.info_outline_rounded,
                title: 'About Jinnling',
                subtitle: 'Version, licenses, release notes',
                onTap: () => _push(context, const AboutPage()),
              ),
            ],
          ),

          const SizedBox(height: 24),
          AppCard(
            onTap: () => _confirmSignOut(context, auth),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            borderColor: palette.danger.withValues(alpha: 0.3),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.logout_rounded, size: 18, color: palette.danger),
                const SizedBox(width: 8),
                Text(
                  'Sign out',
                  style: GoogleFonts.inter(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: palette.danger,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  void _push(BuildContext context, Widget page) {
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => page));
  }

  Future<void> _confirmSignOut(
    BuildContext context,
    AuthProvider auth,
  ) async {
    final palette = AppPalette.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AppModalCard(
        maxWidth: 380,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Sign out',
              style: GoogleFonts.inter(
                fontSize: 16,
                fontWeight: FontWeight.w600,
                color: palette.text,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'End your current session on this device?',
              style: GoogleFonts.inter(
                fontSize: 13,
                color: palette.muted,
              ),
            ),
            const SizedBox(height: 20),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: () => Navigator.of(ctx).pop(false),
                  child: Text(
                    'Cancel',
                    style: GoogleFonts.inter(color: palette.muted),
                  ),
                ),
                const SizedBox(width: 8),
                ElevatedButton(
                  onPressed: () => Navigator.of(ctx).pop(true),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: palette.danger,
                    foregroundColor: Colors.white,
                    elevation: 0,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  child: Text(
                    'Sign out',
                    style: GoogleFonts.inter(fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
    if (confirmed == true) {
      // Fire instant local sign-out (ignores repeated taps, never awaits server).
      auth.signOut();
      if (!context.mounted) return;
      final nav = Navigator.of(context);
      if (nav.canPop()) {
        nav.popUntil((r) => r.isFirst);
      }
    }
  }
}

class _SettingsNavItem {
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  const _SettingsNavItem({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });
}

class _SettingsGroup extends StatelessWidget {
  final List<_SettingsNavItem> items;

  const _SettingsGroup({required this.items});

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return AppCard(
      padding: EdgeInsets.zero,
      child: Column(
        children: [
          for (int i = 0; i < items.length; i++) ...[
            InkWell(
              onTap: items[i].onTap,
              borderRadius: BorderRadius.vertical(
                top: i == 0 ? const Radius.circular(16) : Radius.zero,
                bottom: i == items.length - 1
                    ? const Radius.circular(16)
                    : Radius.zero,
              ),
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
                child: Row(
                  children: [
                    GlowIcon(
                      icon: items[i].icon,
                      color: palette.accent,
                      size: 18,
                      isActive: false,
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            items[i].title,
                            style: GoogleFonts.inter(
                              fontSize: 14,
                              fontWeight: FontWeight.w500,
                              color: palette.text,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            items[i].subtitle,
                            style: GoogleFonts.inter(
                              fontSize: 12,
                              color: palette.muted,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Icon(
                      Icons.chevron_right_rounded,
                      size: 18,
                      color: palette.muted,
                    ),
                  ],
                ),
              ),
            ),
            if (i < items.length - 1)
              Divider(height: 1, thickness: 1, color: palette.border),
          ],
        ],
      ),
    );
  }
}
