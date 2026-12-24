import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:web_socket_channel/web_socket_channel.dart';
import '../models/notification_model.dart';
import '../config/api_config.dart';

class NotificationService {
  static final NotificationService _instance = NotificationService._internal();
  factory NotificationService() => _instance;
  NotificationService._internal();

  final FlutterLocalNotificationsPlugin _localNotifications = FlutterLocalNotificationsPlugin();
  WebSocketChannel? _channel;
  bool _isConnected = false;
  bool pushEnabled = true;
  bool soundEnabled = true;
  
  static const String boxName = 'notifications_box';

  // Stream controller to notify UI of new notifications
  final _notificationStreamController = StreamController<NotificationModel>.broadcast();
  Stream<NotificationModel> get notificationStream => _notificationStreamController.stream;

  // Generic stream for all WebSocket messages
  final _rawMessageStreamController = StreamController<Map<String, dynamic>>.broadcast();
  Stream<Map<String, dynamic>> get rawMessageStream => _rawMessageStreamController.stream;

  // Stream controller for navigation events triggered by notification taps
  final _navigationStreamController = StreamController<String?>.broadcast();
  Stream<String?> get navigationStream => _navigationStreamController.stream;

  Future<void> init() async {
    // 1. Initialize Hive
    await Hive.initFlutter();
    if (!Hive.isAdapterRegistered(0)) {
      Hive.registerAdapter(NotificationModelAdapter());
    }
    await Hive.openBox<NotificationModel>(boxName);

    // 2. Initialize Local Notifications
    if (!kIsWeb) {
      const AndroidInitializationSettings androidSettings = AndroidInitializationSettings('@mipmap/ic_launcher');
      const DarwinInitializationSettings iosSettings = DarwinInitializationSettings();
      const InitializationSettings initSettings = InitializationSettings(
        android: androidSettings,
        iOS: iosSettings,
      );

      await _localNotifications.initialize(
        settings: initSettings,
        onDidReceiveNotificationResponse: (details) {
          // Handle notification tap by broadcasting payload for navigation
          debugPrint('🚀 Notification tapped with payload: ${details.payload}');
          _navigationStreamController.add(details.payload);
        },
      );
      await requestPermission();
    }
    
    debugPrint('🔔 NotificationService Initialized');
  }

  /// Requests Android 13+ / iOS notification runtime permission safely.
  Future<bool> requestPermission() async {
    if (kIsWeb) return false;
    try {
      final android = _localNotifications
          .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
      if (android != null) {
        return (await android.requestNotificationsPermission()) ?? false;
      }
      final ios = _localNotifications
          .resolvePlatformSpecificImplementation<IOSFlutterLocalNotificationsPlugin>();
      if (ios != null) {
        return (await ios.requestPermissions(alert: true, badge: true, sound: true)) ?? false;
      }
    } catch (e) {
      debugPrint('⚠️ Notification permission request failed: $e');
    }
    return false;
  }

  void connect(String userId, String? token) {
    if (_isConnected) return;

    final wsUrl = Uri.parse('${ApiConfig.wsBaseUrl}${ApiConfig.wsNotifications(userId)}${token != null ? '?token=$token' : ''}');
    final safeWsUrl = '${wsUrl.scheme}://${wsUrl.host}${wsUrl.hasPort ? ':${wsUrl.port}' : ''}${wsUrl.path}';
    debugPrint('🔌 Connecting to Notifications WebSocket: $safeWsUrl');

    try {
      _channel = WebSocketChannel.connect(wsUrl);
      _isConnected = true;

      _channel!.stream.listen(
        (message) {
          _handleIncomingMessage(message);
        },
        onDone: () {
          _isConnected = false;
          debugPrint('📡 Notifications WebSocket Closed. Retrying in 5s...');
          Future.delayed(const Duration(seconds: 5), () => connect(userId, token));
        },
        onError: (error) {
          _isConnected = false;
          debugPrint('❌ Notifications WebSocket Error: $error');
        },
      );
    } catch (e) {
      _isConnected = false;
      debugPrint('❌ Failed to connect to Notifications WebSocket: $e');
    }
  }

  void disconnect() {
    _channel?.sink.close();
    _isConnected = false;
    debugPrint('🔌 Notifications WebSocket Disconnected');
  }

  Future<void> _handleIncomingMessage(dynamic message) async {
    try {
      debugPrint('📥 Incoming WebSocket Message: $message');
      final Map<String, dynamic> data = jsonDecode(message);
      
      // 1. Broadcast to generic listeners (e.g., PlanningProvider)
      _rawMessageStreamController.add(data);

      // 2. Handle backend notification envelope ({type: "notification", notification: {title, message, ...}})
      //    as well as flat {title, body} payloads.
      NotificationModel? notification;
      if (data['type'] == 'notification' && data['notification'] is Map) {
        final n = Map<String, dynamic>.from(data['notification'] as Map);
        final id = (n['id'] ?? '').toString();
        final title = (n['title'] ?? '').toString();
        if (id.isNotEmpty && title.isNotEmpty) {
          notification = NotificationModel(
            id: id,
            title: title,
            body: (n['message'] ?? n['body'] ?? '').toString(),
            type: (n['channel'] ?? 'ai_alerts').toString(),
            timestamp: DateTime.tryParse((n['timestamp'] ?? '').toString()) ?? DateTime.now(),
            isRead: n['is_read'] == true,
            data: {'severity': n['severity'] ?? 'info'},
          );
        }
      } else if (data.containsKey('title') && data.containsKey('body')) {
        notification = NotificationModel.fromJson(data);
      }

      if (notification != null) {
        // Save to Hive
        if (Hive.isBoxOpen(boxName)) {
          await Hive.box<NotificationModel>(boxName).put(notification.id, notification);
        }

        // Notify notification listeners
        _notificationStreamController.add(notification);

        // Show Local Notification (System Tray) respecting push & sound toggles
        await _showLocalNotification(notification);
      }
    } catch (e) {
      debugPrint('⚠️ Error handling incoming WebSocket message: $e');
    }
  }

  Future<void> _showLocalNotification(NotificationModel notification) async {
    if (kIsWeb || !pushEnabled) {
      return;
    }

    final androidDetails = soundEnabled
        ? const AndroidNotificationDetails(
            'main_channel',
            'Main Notifications',
            channelDescription: 'Used for app notifications with sound',
            importance: Importance.max,
            priority: Priority.high,
            playSound: true,
            showWhen: true,
          )
        : const AndroidNotificationDetails(
            'silent_channel',
            'Silent Notifications',
            channelDescription: 'Used for muted app notifications',
            importance: Importance.high,
            priority: Priority.defaultPriority,
            playSound: false,
            showWhen: true,
          );
    final platformDetails = NotificationDetails(android: androidDetails);

    await _localNotifications.show(
      id: notification.id.hashCode,
      title: notification.title,
      body: notification.body,
      notificationDetails: platformDetails,
      payload: jsonEncode(notification.toJson()),
    );
  }

  void dispose() {
    _notificationStreamController.close();
    _rawMessageStreamController.close();
    disconnect();
  }

  /// Public method to show a notification manually (useful for testing)
  Future<void> showNotification(NotificationModel notification) async {
    await _showLocalNotification(notification);
  }
}
