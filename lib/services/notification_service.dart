import 'dart:async';
import 'dart:convert';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:http/http.dart' as http;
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
  bool _manuallyDisconnected = false;
  String? _connectedUserId;
  String? _connectedToken;
  String? _fcmToken;
  String? _fcmAuthToken;
  StreamSubscription<String>? _tokenRefreshSub;
  StreamSubscription<RemoteMessage>? _fcmMessageSub;
  StreamSubscription<RemoteMessage>? _fcmOpenedSub;
  final Set<String> _shownIds = {};
  Timer? _reconnectTimer;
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
      const AndroidInitializationSettings androidSettings = AndroidInitializationSettings('@mipmap/launcher_icon');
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
      // Pre-create Android channels so FCM background pushes land on a high-importance channel.
      final android = _localNotifications
          .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
      if (android != null) {
        await android.createNotificationChannel(
          const AndroidNotificationChannel(
            'main_channel',
            'Main Notifications',
            description: 'Used for app notifications with sound',
            importance: Importance.max,
            playSound: true,
          ),
        );
        await android.createNotificationChannel(
          const AndroidNotificationChannel(
            'silent_channel',
            'Silent Notifications',
            description: 'Used for muted app notifications',
            importance: Importance.high,
            playSound: false,
          ),
        );
      }
    }
    
    debugPrint('🔔 NotificationService Initialized');
  }

  /// Registers the device's FCM token with the backend and listens for foreground/tap events.
  /// Call after the first frame (once the user is signed in) so Android 13+ shows the prompt cleanly.
  Future<void> registerFcmToken(String authToken) async {
    if (kIsWeb || authToken.isEmpty) return;
    if (_fcmAuthToken == authToken && _fcmToken != null) return;
    _fcmAuthToken = authToken;
    try {
      final messaging = FirebaseMessaging.instance;
      await messaging.requestPermission(alert: true, badge: true, sound: true);
      await requestPermission();

      final token = await messaging.getToken();
      if (token != null && token.isNotEmpty) {
        _fcmToken = token;
        await _sendFcmToken(authToken, token, delete: false);
      }

      await _tokenRefreshSub?.cancel();
      _tokenRefreshSub = messaging.onTokenRefresh.listen((newToken) {
        _fcmToken = newToken;
        if (_fcmAuthToken != null) {
          unawaited(_sendFcmToken(_fcmAuthToken!, newToken, delete: false));
        }
      });

      await _fcmMessageSub?.cancel();
      _fcmMessageSub = FirebaseMessaging.onMessage.listen((msg) {
        final notif = msg.notification;
        final id = (msg.data['id'] ?? msg.messageId ?? '').toString();
        final title = notif?.title ?? (msg.data['title'] ?? '').toString();
        if (id.isEmpty || title.isEmpty) return;
        final model = NotificationModel(
          id: id,
          title: title,
          body: notif?.body ?? (msg.data['body'] ?? '').toString(),
          type: (msg.data['channel'] ?? 'ai_alerts').toString(),
          timestamp: DateTime.tryParse((msg.data['timestamp'] ?? '').toString()) ?? DateTime.now(),
          isRead: false,
          data: {'severity': msg.data['severity'] ?? 'info'},
        );
        if (Hive.isBoxOpen(boxName)) {
          unawaited(Hive.box<NotificationModel>(boxName).put(model.id, model));
        }
        _notificationStreamController.add(model);
        unawaited(_showLocalNotification(model));
      });

      await _fcmOpenedSub?.cancel();
      _fcmOpenedSub = FirebaseMessaging.onMessageOpenedApp.listen((msg) {
        _navigationStreamController.add(jsonEncode(msg.data));
      });

      final initial = await messaging.getInitialMessage();
      if (initial != null) {
        _navigationStreamController.add(jsonEncode(initial.data));
      }
    } catch (e) {
      debugPrint('⚠️ FCM registration failed: $e');
    }
  }

  /// Removes this device's FCM token from the backend (call BEFORE revoking JWT on logout).
  Future<void> unregisterFcmToken(String? authToken) async {
    final tok = _fcmToken;
    await _tokenRefreshSub?.cancel();
    await _fcmMessageSub?.cancel();
    await _fcmOpenedSub?.cancel();
    _tokenRefreshSub = null;
    _fcmMessageSub = null;
    _fcmOpenedSub = null;
    _fcmAuthToken = null;
    _fcmToken = null;
    if (!kIsWeb && authToken != null && authToken.isNotEmpty && tok != null && tok.isNotEmpty) {
      await _sendFcmToken(authToken, tok, delete: true);
    }
  }

  Future<void> _sendFcmToken(String authToken, String fcmToken, {required bool delete}) async {
    final uri = Uri.parse('${ApiConfig.baseUrl}/api/auth/fcm-token');
    final headers = ApiConfig.headers(token: authToken);
    final body = jsonEncode({'token': fcmToken});
    try {
      if (delete) {
        await http.delete(uri, headers: headers, body: body).timeout(const Duration(seconds: 5));
      } else {
        await http.post(uri, headers: headers, body: body).timeout(const Duration(seconds: 5));
      }
    } catch (e) {
      debugPrint('⚠️ Failed to ${delete ? 'remove' : 'register'} FCM token: $e');
    }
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
    if (_isConnected && _connectedUserId == userId && _connectedToken == token) return;
    if (_isConnected) disconnect();
    _connectedUserId = userId;
    _connectedToken = token;
    _manuallyDisconnected = false;
    _reconnectTimer?.cancel();

    final wsUrl = Uri.parse('${ApiConfig.wsBaseUrl}${ApiConfig.wsNotifications(userId)}${token != null ? '?token=$token' : ''}');
    final safeWsUrl = '${wsUrl.scheme}://${wsUrl.host}${wsUrl.hasPort ? ':${wsUrl.port}' : ''}${wsUrl.path}';
    debugPrint('🔌 Connecting to Notifications WebSocket: $safeWsUrl');

    try {
      final channel = WebSocketChannel.connect(wsUrl);
      _channel = channel;
      _isConnected = true;

      // In web_socket_channel 3.x, connect failures surface on `ready` and become
      // unhandled exceptions unless caught explicitly.
      unawaited(
        channel.ready.catchError((error) {
          if (_channel != channel) return;
          _isConnected = false;
          debugPrint('❌ Notifications WebSocket connect failed: $error');
          if (!_manuallyDisconnected) {
            _reconnectTimer?.cancel();
            _reconnectTimer = Timer(const Duration(seconds: 5), () => connect(userId, token));
          }
        }),
      );

      channel.stream.listen(
        (message) {
          _handleIncomingMessage(message);
        },
        onDone: () {
          _isConnected = false;
          if (_manuallyDisconnected) return;
          debugPrint('📡 Notifications WebSocket Closed. Retrying in 5s...');
          _reconnectTimer?.cancel();
          _reconnectTimer = Timer(const Duration(seconds: 5), () => connect(userId, token));
        },
        onError: (error) {
          _isConnected = false;
          debugPrint('❌ Notifications WebSocket Error: $error');
          if (_manuallyDisconnected) return;
          _reconnectTimer?.cancel();
          _reconnectTimer = Timer(const Duration(seconds: 5), () => connect(userId, token));
        },
      );
    } catch (e) {
      _isConnected = false;
      debugPrint('❌ Failed to connect to Notifications WebSocket: $e');
    }
  }

  void disconnect() {
    _manuallyDisconnected = true;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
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
    // Deduplicate when both WebSocket and foreground FCM deliver the same alert.
    if (_shownIds.length > 200) _shownIds.clear();
    if (!_shownIds.add(notification.id)) return;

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
      id: notification.id.hashCode & 0x7fffffff,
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
