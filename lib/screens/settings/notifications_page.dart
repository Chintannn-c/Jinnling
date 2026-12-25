import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import '../../models/notification_model.dart';
import '../../providers/notification_provider.dart';
import '../../theme/app_palette.dart';
import '../../theme/motion.dart';
import '../../widgets/design/app_primitives.dart';
import '../../widgets/settings/settings_toggle.dart';

class NotificationsPage extends StatefulWidget {
  const NotificationsPage({super.key});

  @override
  State<NotificationsPage> createState() => _NotificationsPageState();
}

class _NotificationsPageState extends State<NotificationsPage>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;
  String? _expandedEventId;

  late TextEditingController _slackController;
  late TextEditingController _discordController;
  late TextEditingController _teamsController;
  late TextEditingController _customWebhookController;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 3, vsync: this);
    final np = context.read<NotificationProvider>();
    _slackController = TextEditingController(text: np.slackWebhookUrl);
    _discordController = TextEditingController(text: np.discordWebhookUrl);
    _teamsController = TextEditingController(text: np.teamsWebhookUrl);
    _customWebhookController =
        TextEditingController(text: np.customWebhookUrl);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final provider = context.read<NotificationProvider>();
      provider.fetchSettings();
      provider.fetchNotifications();
    });
  }

  @override
  void dispose() {
    _tabController.dispose();
    _slackController.dispose();
    _discordController.dispose();
    _teamsController.dispose();
    _customWebhookController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final np = context.watch<NotificationProvider>();

    final syncColor = np.syncStatus == 'Saved & Applied'
        ? palette.success
        : np.syncStatus == 'Syncing...'
            ? palette.accent
            : palette.danger;

    return AppScaffold(
      title: 'Notifications',
      maxWidth: 760,
      actions: [
        Padding(
          padding: const EdgeInsets.only(right: 8),
          child: AppPill(
            label: np.isSyncing ? 'Syncing' : np.syncStatus,
            color: syncColor,
          ),
        ),
      ],
      body: Column(
        children: [
          Container(
            margin: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            padding: const EdgeInsets.all(4),
            decoration: BoxDecoration(
              color: palette.chipSurface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: palette.border),
            ),
            child: TabBar(
              controller: _tabController,
              dividerColor: Colors.transparent,
              indicator: BoxDecoration(
                color: palette.surface,
                borderRadius: BorderRadius.circular(9),
                border: Border.all(color: palette.border),
              ),
              indicatorSize: TabBarIndicatorSize.tab,
              labelColor: palette.text,
              unselectedLabelColor: palette.muted,
              labelStyle:
                  GoogleFonts.inter(fontSize: 13, fontWeight: FontWeight.w600),
              unselectedLabelStyle:
                  GoogleFonts.inter(fontSize: 13, fontWeight: FontWeight.w500),
              tabs: const [
                Tab(text: 'Live Events'),
                Tab(text: 'Channels'),
                Tab(text: 'Advanced'),
              ],
            ),
          ),
          Expanded(
            child: TabBarView(
              controller: _tabController,
              children: [
                _buildLiveEventFeed(palette, np),
                _buildChannelsTab(palette, np),
                _buildAdvancedTab(palette, np),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLiveEventFeed(AppPalette palette, NotificationProvider np) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
      children: [
        Row(
          children: [
            Text(
              'Recent events',
              style: GoogleFonts.inter(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: palette.muted,
              ),
            ),
            const Spacer(),
            TextButton.icon(
              onPressed: () async {
                HapticFeedback.lightImpact();
                final msg = await np.addTestNotification();
                if (!mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(msg, style: GoogleFonts.inter(color: palette.text)),
                    backgroundColor: palette.surface,
                    behavior: SnackBarBehavior.floating,
                  ),
                );
              },
              icon: Icon(Icons.send_outlined, size: 15, color: palette.accent),
              label: Text(
                'Test alert',
                style: GoogleFonts.inter(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: palette.accent,
                ),
              ),
            ),
            if (np.notifications.isNotEmpty)
              TextButton(
                onPressed: () {
                  HapticFeedback.lightImpact();
                  np.clearAll();
                },
                child: Text(
                  'Clear all',
                  style: GoogleFonts.inter(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: palette.danger,
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 6),
        if (np.notifications.isEmpty)
          AppCard(
            padding: const EdgeInsets.all(28),
            child: Column(
              children: [
                Icon(Icons.notifications_none_rounded,
                    size: 26, color: palette.muted),
                const SizedBox(height: 10),
                Text(
                  'No recent events',
                  style: GoogleFonts.inter(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: palette.text,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Incoming workspace and security alerts appear here.',
                  textAlign: TextAlign.center,
                  style: GoogleFonts.inter(fontSize: 12, color: palette.muted),
                ),
              ],
            ),
          )
        else
          for (final notif in np.notifications) ...[
            _buildEventCard(palette, notif, np),
            const SizedBox(height: 10),
          ],
      ],
    );
  }

  Widget _buildEventCard(
    AppPalette palette,
    NotificationModel notif,
    NotificationProvider np,
  ) {
    final isExpanded = _expandedEventId == notif.id;
    return AppCard(
      onTap: () {
        HapticFeedback.lightImpact();
        np.markAsRead(notif.id);
        setState(() => _expandedEventId = isExpanded ? null : notif.id);
      },
      borderColor: !notif.isRead
          ? palette.accent.withValues(alpha: 0.45)
          : palette.border,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  notif.title,
                  style: GoogleFonts.inter(
                    fontSize: 14,
                    fontWeight:
                        notif.isRead ? FontWeight.w500 : FontWeight.w600,
                    color: palette.text,
                  ),
                ),
              ),
              Text(
                DateFormat('HH:mm').format(notif.timestamp),
                style: GoogleFonts.jetBrainsMono(
                  fontSize: 11,
                  color: palette.muted,
                ),
              ),
              if (!notif.isRead) ...[
                const SizedBox(width: 6),
                Container(
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(
                    color: palette.accent,
                    shape: BoxShape.circle,
                  ),
                ),
              ],
            ],
          ),
          if (notif.body.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              notif.body,
              maxLines: isExpanded ? null : 2,
              overflow: isExpanded ? null : TextOverflow.ellipsis,
              style: GoogleFonts.inter(
                fontSize: 13,
                height: 1.45,
                color: palette.muted,
              ),
            ),
          ],
          if (isExpanded && notif.data != null && notif.data!.isNotEmpty) ...[
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: palette.chipSurface,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: palette.border),
              ),
              child: Text(
                notif.data.toString(),
                style: GoogleFonts.jetBrainsMono(
                  fontSize: 11,
                  color: palette.text,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildChannelsTab(AppPalette palette, NotificationProvider np) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
      children: [
        SettingsToggle(
          label: 'Push notifications',
          subtitle: 'Deliver alerts to this device',
          icon: Icons.notifications_active_outlined,
          value: np.push,
          onChanged: (v) => np.updateSettings(pushVal: v),
          accentColor: palette.accent,
        ),
        SettingsToggle(
          label: 'AI workflow alerts',
          subtitle: 'Long-running generation and orchestration updates',
          icon: Icons.notifications_active_outlined,
          value: np.aiAlerts,
          onChanged: (v) => np.updateSettings(aiAlertsVal: v),
          accentColor: palette.accent,
        ),
        SettingsToggle(
          label: 'Security alerts',
          subtitle: 'Session sign-ins and revocations',
          icon: Icons.shield_outlined,
          value: np.securityAlerts,
          onChanged: (v) => np.updateSettings(securityAlertsVal: v),
          accentColor: palette.accent,
        ),
        SettingsToggle(
          label: 'Model failover alerts',
          subtitle: 'Notify when a provider falls back',
          icon: Icons.swap_horiz_rounded,
          value: np.modelFailure,
          onChanged: (v) => np.updateSettings(modelFailureVal: v),
          accentColor: palette.accent,
        ),
        SettingsToggle(
          label: 'Sound',
          subtitle: 'Play subtle alert chimes',
          icon: Icons.volume_up_outlined,
          value: np.sound,
          onChanged: (v) => np.updateSettings(soundVal: v),
          accentColor: palette.accent,
        ),
      ],
    );
  }

  Widget _buildAdvancedTab(AppPalette palette, NotificationProvider np) {
    const retentionOptions = {
      7: '7 days',
      30: '30 days',
      90: '90 days',
      365: '1 year',
    };

    const hours = [
      '20:00',
      '21:00',
      '22:00',
      '23:00',
      '00:00',
      '06:00',
      '07:00',
      '08:00',
      '09:00',
      '10:00',
    ];

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
      children: [
        const AppSectionLabel(
          'Schedule & retention',
          padding: EdgeInsets.fromLTRB(4, 4, 4, 8),
        ),
        AppCard(
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Retention window',
                      style: GoogleFonts.inter(
                        fontSize: 14,
                        fontWeight: FontWeight.w500,
                        color: palette.text,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Automatically flush older event logs',
                      style: GoogleFonts.inter(
                        fontSize: 12,
                        color: palette.muted,
                      ),
                    ),
                  ],
                ),
              ),
              DropdownButton<int>(
                value: retentionOptions.containsKey(np.historyRetentionDays)
                    ? np.historyRetentionDays
                    : 30,
                dropdownColor: palette.surface,
                underline: const SizedBox.shrink(),
                style: GoogleFonts.inter(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: palette.accent,
                ),
                onChanged: (val) {
                  if (val != null) {
                    HapticFeedback.lightImpact();
                    np.updateSettings(historyRetentionDaysVal: val);
                  }
                },
                items: retentionOptions.entries
                    .map(
                      (e) => DropdownMenuItem(value: e.key, child: Text(e.value)),
                    )
                    .toList(),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Quiet hours',
                          style: GoogleFonts.inter(
                            fontSize: 14,
                            fontWeight: FontWeight.w500,
                            color: palette.text,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Mute non-critical alerts during off hours',
                          style: GoogleFonts.inter(
                            fontSize: 12,
                            color: palette.muted,
                          ),
                        ),
                      ],
                    ),
                  ),
                  AppBouncyToggle(
                    value: np.quietHoursEnabled,
                    activeColor: palette.accent,
                    semanticLabel: 'Quiet hours',
                    onChanged: (v) {
                      HapticFeedback.lightImpact();
                      np.updateSettings(quietHoursEnabledVal: v);
                    },
                  ),
                ],
              ),
              if (np.quietHoursEnabled) ...[
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: _timeDropdown(
                        palette,
                        'Start',
                        hours.contains(np.quietHoursStart)
                            ? np.quietHoursStart
                            : '22:00',
                        hours,
                        (v) => np.updateSettings(quietHoursStartVal: v),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: _timeDropdown(
                        palette,
                        'End',
                        hours.contains(np.quietHoursEnd)
                            ? np.quietHoursEnd
                            : '08:00',
                        hours,
                        (v) => np.updateSettings(quietHoursEndVal: v),
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),

        const AppSectionLabel('Webhooks'),
        _webhookCard(
          palette,
          'Slack webhook',
          'Forward critical events to Slack',
          _slackController,
          'https://hooks.slack.com/services/...',
          () => np.updateSettings(slackWebhookUrlVal: _slackController.text),
        ),
        _webhookCard(
          palette,
          'Discord webhook',
          'Forward critical events to Discord',
          _discordController,
          'https://discord.com/api/webhooks/...',
          () =>
              np.updateSettings(discordWebhookUrlVal: _discordController.text),
        ),
        _webhookCard(
          palette,
          'Microsoft Teams webhook',
          'Forward events to Teams channels',
          _teamsController,
          'https://outlook.office.com/webhook/...',
          () => np.updateSettings(teamsWebhookUrlVal: _teamsController.text),
        ),
        _webhookCard(
          palette,
          'Custom HTTP endpoint',
          'POST JSON notification payloads',
          _customWebhookController,
          'https://api.example.com/webhooks/genie',
          () => np.updateSettings(
            customWebhookUrlVal: _customWebhookController.text,
          ),
        ),
      ],
    );
  }

  Widget _timeDropdown(
    AppPalette palette,
    String label,
    String value,
    List<String> options,
    ValueChanged<String> onChanged,
  ) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: palette.chipSurface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: palette.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: GoogleFonts.inter(fontSize: 11, color: palette.muted),
          ),
          DropdownButton<String>(
            value: value,
            isExpanded: true,
            dropdownColor: palette.surface,
            underline: const SizedBox.shrink(),
            style: GoogleFonts.jetBrainsMono(
              fontSize: 13,
              fontWeight: FontWeight.w500,
              color: palette.text,
            ),
            onChanged: (v) {
              if (v != null) onChanged(v);
            },
            items: options
                .map((t) => DropdownMenuItem(value: t, child: Text(t)))
                .toList(),
          ),
        ],
      ),
    );
  }

  Widget _webhookCard(
    AppPalette palette,
    String label,
    String subtitle,
    TextEditingController controller,
    String hint,
    Future<bool> Function() onSave,
  ) {
    return AppCard(
      margin: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: GoogleFonts.inter(
              fontSize: 14,
              fontWeight: FontWeight.w500,
              color: palette.text,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            subtitle,
            style: GoogleFonts.inter(fontSize: 12, color: palette.muted),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: controller,
                  style: GoogleFonts.jetBrainsMono(
                    fontSize: 12,
                    color: palette.text,
                  ),
                  decoration: InputDecoration(
                    hintText: hint,
                    hintStyle: GoogleFonts.jetBrainsMono(
                      fontSize: 11,
                      color: palette.muted,
                    ),
                    filled: true,
                    fillColor: palette.chipSurface,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide(color: palette.border),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide(color: palette.accent),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              IconButton(
                tooltip: 'Save webhook',
                onPressed: () async {
                  HapticFeedback.lightImpact();
                  final ok = await onSave();
                  if (!mounted) return;
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(
                        ok
                            ? 'Webhook saved.'
                            : 'Webhook rejected or failed to save. Use a valid public https:// URL.',
                        style: GoogleFonts.inter(
                          color: ok ? palette.text : palette.danger,
                        ),
                      ),
                      backgroundColor: palette.surface,
                      behavior: SnackBarBehavior.floating,
                    ),
                  );
                },
                style: IconButton.styleFrom(
                  backgroundColor: palette.accentSoft,
                  foregroundColor: palette.accent,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                icon: const Icon(Icons.check_rounded, size: 18),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
