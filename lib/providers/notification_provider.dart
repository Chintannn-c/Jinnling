import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:http/http.dart' as http;
import '../models/notification_model.dart';
import '../services/notification_service.dart';
import '../config/api_config.dart';
import 'auth_provider.dart';

class NotificationProvider extends ChangeNotifier {
  final NotificationService _service = NotificationService();
  List<NotificationModel> _notifications = [];
  bool _isLoading = false;
  StreamSubscription? _streamSub;
  StreamSubscription? _rawSub;

  String? _userId;
  String? _token;

  List<NotificationModel> get notifications => _notifications;
  bool get isLoading => _isLoading;
  int get unreadCount => _notifications.where((n) => !n.isRead).length;

  // Real-time Settings States
  bool push = true;
  bool aiAlerts = true;
  bool securityAlerts = true;
  bool modelFailure = true;
  bool deployment = true;
  bool collaboration = true;
  bool email = false;
  bool sound = true;

  // Advanced Enterprise Preferences
  int historyRetentionDays = 30;
  String aiAlertFiltering = "ALL";
  bool quietHoursEnabled = false;
  String quietHoursStart = "22:00";
  String quietHoursEnd = "08:00";
  String customWebhookUrl = "";
  String slackWebhookUrl = "";
  String discordWebhookUrl = "";
  String teamsWebhookUrl = "";

  // Synchronization status indicators
  bool isSyncing = false;
  String syncStatus = "Saved & Applied";

  NotificationProvider() {
    _init();
  }

  Future<void> _init() async {
    _isLoading = true;
    notifyListeners();

    // Listen to local NotificationService stream
    _streamSub = _service.notificationStream.listen((notification) {
      final exists = _notifications.any((n) => n.id == notification.id);
      if (!exists) {
        _notifications.insert(0, notification);
        notifyListeners();
      }
    });

    await _loadFromHive();

    _isLoading = false;
    notifyListeners();
  }

  void updateAuth(String userId, String? token, [AuthProvider? auth]) {
    if (_userId == userId && _token == token) return;
    _userId = userId;
    _token = token;
    
    // Subscribe to raw socket channel to receive distributed settings updates
    _rawSub?.cancel();
    _rawSub = _service.rawMessageStream.listen((event) {
      if (event['type'] == 'notification_settings_update') {
        _handleSettingsUpdatePayload(event['notification_settings']);
      } else if (event['type'] == 'notification' && event['notification'] is Map) {
        final n = Map<String, dynamic>.from(event['notification'] as Map);
        _upsertRemoteNotification(n);
      } else if (event['type'] == 'session_revoked') {
        debugPrint('🔒 [SECURITY] WebSocket remote session revocation received. Triggering forced logout...');
        auth?.triggerSessionExpiry();
      }
    });
  }

  void _upsertRemoteNotification(Map<String, dynamic> doc) {
    final id = (doc['id'] ?? '').toString();
    if (id.isEmpty || _notifications.any((n) => n.id == id)) return;
    final model = NotificationModel(
      id: id,
      title: (doc['title'] ?? '').toString(),
      body: (doc['message'] ?? '').toString(),
      type: (doc['channel'] ?? 'ai').toString(),
      timestamp: DateTime.tryParse((doc['timestamp'] ?? '').toString()) ?? DateTime.now(),
      isRead: doc['is_read'] == true,
      data: {'severity': doc['severity'] ?? 'info'},
    );
    if (Hive.isBoxOpen(NotificationService.boxName)) {
      Hive.box<NotificationModel>(NotificationService.boxName).put(id, model);
    }
    _notifications.insert(0, model);
    notifyListeners();
  }

  Future<void> fetchNotifications() async {
    if (_token == null) return;
    try {
      final response = await http.get(
        Uri.parse('${ApiConfig.baseUrl}/api/auth/notifications'),
        headers: {
          'Authorization': 'Bearer $_token',
          'ngrok-skip-browser-warning': 'true',
        },
      );
      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        final list = data['notifications'];
        if (list is List) {
          for (final item in list.reversed) {
            if (item is Map) {
              _upsertRemoteNotification(Map<String, dynamic>.from(item));
            }
          }
        }
      }
    } catch (e) {
      debugPrint('Error fetching notifications: $e');
    }
  }

  void _handleSettingsUpdatePayload(Map<String, dynamic> data) {
    push = data['push'] ?? true;
    aiAlerts = data['ai_alerts'] ?? true;
    securityAlerts = data['security_alerts'] ?? true;
    modelFailure = data['model_failure'] ?? true;
    deployment = data['deployment'] ?? true;
    collaboration = data['collaboration'] ?? true;
    email = data['email'] ?? false;
    sound = data['sound'] ?? true;
    historyRetentionDays = data['history_retention_days'] ?? 30;
    aiAlertFiltering = data['ai_alert_filtering'] ?? "ALL";
    quietHoursEnabled = data['quiet_hours_enabled'] ?? false;
    quietHoursStart = data['quiet_hours_start'] ?? "22:00";
    quietHoursEnd = data['quiet_hours_end'] ?? "08:00";
    customWebhookUrl = data['custom_webhook_url'] ?? "";
    slackWebhookUrl = data['slack_webhook_url'] ?? "";
    discordWebhookUrl = data['discord_webhook_url'] ?? "";
    teamsWebhookUrl = data['teams_webhook_url'] ?? "";
    _service.pushEnabled = push;
    _service.soundEnabled = sound;
    
    syncStatus = "Saved & Applied";
    isSyncing = false;
    notifyListeners();
  }

  Future<void> fetchSettings() async {
    if (_token == null) return;
    try {
      final url = Uri.parse('${ApiConfig.baseUrl}/api/auth/notification-settings');
      final response = await http.get(
        url,
        headers: {
          'Authorization': 'Bearer $_token',
        },
      );
      if (response.statusCode == 200) {
        final resData = jsonDecode(response.body);
        if (resData['status'] == 'success') {
          _handleSettingsUpdatePayload(resData['notification_settings']);
        }
      }
    } catch (e) {
      debugPrint('Error fetching notification settings: $e');
    }
  }

  Future<bool> updateSettings({
    bool? pushVal,
    bool? aiAlertsVal,
    bool? securityAlertsVal,
    bool? modelFailureVal,
    bool? deploymentVal,
    bool? collaborationVal,
    bool? emailVal,
    bool? soundVal,
    int? historyRetentionDaysVal,
    String? aiAlertFilteringVal,
    bool? quietHoursEnabledVal,
    String? quietHoursStartVal,
    String? quietHoursEndVal,
    String? customWebhookUrlVal,
    String? slackWebhookUrlVal,
    String? discordWebhookUrlVal,
    String? teamsWebhookUrlVal,
  }) async {
    if (_token == null) return false;

    // Snapshot variables for rollback recovery
    final originalPush = push;
    final originalAiAlerts = aiAlerts;
    final originalSecurityAlerts = securityAlerts;
    final originalModelFailure = modelFailure;
    final originalDeployment = deployment;
    final originalCollaboration = collaboration;
    final originalEmail = email;
    final originalSound = sound;
    final originalHistoryRetentionDays = historyRetentionDays;
    final originalAiAlertFiltering = aiAlertFiltering;
    final originalQuietHoursEnabled = quietHoursEnabled;
    final originalQuietHoursStart = quietHoursStart;
    final originalQuietHoursEnd = quietHoursEnd;
    final originalCustomWebhookUrl = customWebhookUrl;
    final originalSlackWebhookUrl = slackWebhookUrl;
    final originalDiscordWebhookUrl = discordWebhookUrl;
    final originalTeamsWebhookUrl = teamsWebhookUrl;

    // Apply Optimistic Update
    if (pushVal != null) push = pushVal;
    if (aiAlertsVal != null) aiAlerts = aiAlertsVal;
    if (securityAlertsVal != null) securityAlerts = securityAlertsVal;
    if (modelFailureVal != null) modelFailure = modelFailureVal;
    if (deploymentVal != null) deployment = deploymentVal;
    if (collaborationVal != null) collaboration = collaborationVal;
    if (emailVal != null) email = emailVal;
    if (soundVal != null) sound = soundVal;
    if (historyRetentionDaysVal != null) historyRetentionDays = historyRetentionDaysVal;
    if (aiAlertFilteringVal != null) aiAlertFiltering = aiAlertFilteringVal;
    if (quietHoursEnabledVal != null) quietHoursEnabled = quietHoursEnabledVal;
    if (quietHoursStartVal != null) quietHoursStart = quietHoursStartVal;
    if (quietHoursEndVal != null) quietHoursEnd = quietHoursEndVal;
    if (customWebhookUrlVal != null) customWebhookUrl = customWebhookUrlVal;
    if (slackWebhookUrlVal != null) slackWebhookUrl = slackWebhookUrlVal;
    if (discordWebhookUrlVal != null) discordWebhookUrl = discordWebhookUrlVal;
    if (teamsWebhookUrlVal != null) teamsWebhookUrl = teamsWebhookUrlVal;

    _service.pushEnabled = push;
    _service.soundEnabled = sound;
    if (pushVal == true) {
      unawaited(_service.requestPermission());
    }

    isSyncing = true;
    syncStatus = "Syncing...";
    notifyListeners();

    try {
      final url = Uri.parse('${ApiConfig.baseUrl}/api/auth/notification-settings/update');
      final response = await http.post(
        url,
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $_token',
        },
        body: jsonEncode({
          'push': push,
          'ai_alerts': aiAlerts,
          'security_alerts': securityAlerts,
          'model_failure': modelFailure,
          'deployment': deployment,
          'collaboration': collaboration,
          'email': email,
          'sound': sound,
          'history_retention_days': historyRetentionDays,
          'ai_alert_filtering': aiAlertFiltering,
          'quiet_hours_enabled': quietHoursEnabled,
          'quiet_hours_start': quietHoursStart,
          'quiet_hours_end': quietHoursEnd,
          'custom_webhook_url': customWebhookUrl,
          'slack_webhook_url': slackWebhookUrl,
          'discord_webhook_url': discordWebhookUrl,
          'teams_webhook_url': teamsWebhookUrl,
        }),
      );

      if (response.statusCode == 200) {
        final resData = jsonDecode(response.body);
        if (resData['status'] == 'success') {
          syncStatus = "Saved & Applied";
          isSyncing = false;
          notifyListeners();
          return true;
        }
      }
      throw Exception('Server returned status: ${response.statusCode}');
    } catch (e) {
      debugPrint('Failed to persist notification settings. Rolling back optimistic update: $e');
      
      // Rollback
      push = originalPush;
      aiAlerts = originalAiAlerts;
      securityAlerts = originalSecurityAlerts;
      modelFailure = originalModelFailure;
      deployment = originalDeployment;
      collaboration = originalCollaboration;
      email = originalEmail;
      sound = originalSound;
      historyRetentionDays = originalHistoryRetentionDays;
      aiAlertFiltering = originalAiAlertFiltering;
      quietHoursEnabled = originalQuietHoursEnabled;
      quietHoursStart = originalQuietHoursStart;
      quietHoursEnd = originalQuietHoursEnd;
      customWebhookUrl = originalCustomWebhookUrl;
      slackWebhookUrl = originalSlackWebhookUrl;
      discordWebhookUrl = originalDiscordWebhookUrl;
      teamsWebhookUrl = originalTeamsWebhookUrl;
      _service.pushEnabled = push;
      _service.soundEnabled = sound;

      syncStatus = "Sync Failed (Rolled Back)";
      isSyncing = false;
      notifyListeners();
      return false;
    }
  }

  @override
  void dispose() {
    _streamSub?.cancel();
    _rawSub?.cancel();
    super.dispose();
  }

  Future<void> clearSessionData() async {
    _userId = null;
    _token = null;
    _rawSub?.cancel();
    _rawSub = null;
    _notifications.clear();
    if (Hive.isBoxOpen(NotificationService.boxName)) {
      await Hive.box<NotificationModel>(NotificationService.boxName).clear();
    }
    notifyListeners();
  }

  Future<void> _loadFromHive() async {
    try {
      final box = Hive.box<NotificationModel>(NotificationService.boxName);
      _notifications = box.values.toList()
        ..sort((a, b) => b.timestamp.compareTo(a.timestamp));
      notifyListeners();
    } catch (e) {
      debugPrint('Error loading notifications from Hive: $e');
    }
  }

  Future<void> markAsRead(String id) async {
    final index = _notifications.indexWhere((n) => n.id == id);
    if (index != -1) {
      _notifications[index].isRead = true;
      await _notifications[index].save();
      notifyListeners();
    }
  }

  Future<void> markAllAsRead() async {
    for (var n in _notifications) {
      if (!n.isRead) {
        n.isRead = true;
        await n.save();
      }
    }
    notifyListeners();
  }

  Future<void> deleteNotification(String id) async {
    final index = _notifications.indexWhere((n) => n.id == id);
    if (index != -1) {
      final notification = _notifications.removeAt(index);
      await notification.delete();
      notifyListeners();
    }
  }

  Future<void> clearAll() async {
    final box = Hive.box<NotificationModel>(NotificationService.boxName);
    await box.clear();
    _notifications.clear();
    notifyListeners();
  }

  Future<String> addTestNotification() async {
    if (_token == null) return 'Not signed in.';
    try {
      final response = await http.post(
        Uri.parse('${ApiConfig.baseUrl}/api/auth/notifications/test'),
        headers: {'Authorization': 'Bearer $_token'},
      );
      if (response.statusCode == 200) {
        final data = jsonDecode(response.body) as Map<String, dynamic>;
        if (data['delivered'] == false) {
          return 'Suppressed by your current notification settings (quiet hours/filter/channel).';
        }
        final notif = data['notification'];
        if (notif is Map) {
          final map = Map<String, dynamic>.from(notif);
          _upsertRemoteNotification(map);
          final id = (map['id'] ?? '').toString();
          final title = (map['title'] ?? '').toString();
          if (id.isNotEmpty && title.isNotEmpty) {
            await _service.showNotification(NotificationModel(
              id: id,
              title: title,
              body: (map['message'] ?? '').toString(),
              type: (map['channel'] ?? 'ai_alerts').toString(),
              timestamp: DateTime.tryParse((map['timestamp'] ?? '').toString()) ?? DateTime.now(),
              isRead: false,
              data: {'severity': map['severity'] ?? 'info'},
            ));
          }
        }
        return 'Test notification sent.';
      }
      return 'Server rejected test (${response.statusCode}).';
    } catch (e) {
      return 'Failed to reach server: $e';
    }
  }
}
