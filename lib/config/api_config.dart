import 'package:flutter/foundation.dart';

/// API configuration for connecting to the FastAPI backend.
class ApiConfig {
  // Toggle this to true ONLY for local dev debugging
  static const bool useNgrok = false;
  static const String railwayUrl = 'https://code-genie.up.railway.app';
  static const String localUrl = 'http://localhost:8000';

  /// Shared request headers (includes ngrok bypass only when targeting ngrok).
  static Map<String, String> headers({String? token, bool json = true}) => {
        if (json) 'Content-Type': 'application/json',
        if (useNgrok || baseUrl.contains('ngrok'))
          'ngrok-skip-browser-warning': 'true',
        if (token != null && token.isNotEmpty) 'Authorization': 'Bearer $token',
      };

  // Allow overriding the base URL via --dart-define=BASE_URL=https://your-api.com
  static String get baseUrl {
    const envUrl = String.fromEnvironment('BASE_URL');
    if (envUrl.isNotEmpty) return envUrl;
    if (useNgrok) return localUrl;

    // In debug mode, route to the local FastAPI backend so `flutter run` works out of the box
    if (kDebugMode) {
      return kIsWeb || defaultTargetPlatform != TargetPlatform.android
          ? 'http://localhost:8000'
          : 'http://10.0.2.2:8000';
    }

    return railwayUrl;
  }

  static String get wsBaseUrl {
    return baseUrl.replaceAll('http://', 'ws://').replaceAll('https://', 'wss://');
  }

  // Endpoints
  static const String generate = '/api/generate';
  static const String debug = '/api/debug';
  static const String explain = '/api/explain';
  static const String stream = '/api/stream';
  static const String orchestrate = '/api/orchestrate';
  static const String health = '/api/health';
  static const String execute = '/api/execute';
  static const String hotpatch = '/api/execute/hotpatch';
  static const String search = '/api/search';
  static const String webSearch = '/api/web-search';
  static const String voiceTranscribe = '/api/voice/transcribe';
  static const String supportTickets = '/api/support/tickets';
  static const String reportAi = '/api/support/report-ai';
  static const String appVersion = String.fromEnvironment('APP_VERSION', defaultValue: '1.0.0');
  static const String termsUrl = String.fromEnvironment('TERMS_URL');
  static const String privacyPolicyUrl = String.fromEnvironment('PRIVACY_POLICY_URL');
  static const String critic = '/api/critic';
  static const String editorLint = '/api/editor/lint';
  static const String editorFormat = '/api/editor/format';
  static const String aiComplete = '/api/ai/complete';
  static const String agentStatus = '/api/agent/status';
  static const String plans = '/api/plans';
  static const String subscription = '/api/subscription';
  
  // File Upload & Analysis
  static const String upload = '/api/upload';
  static const String analyzeFile = '/api/analyze-file';
  static const String debugFile = '/api/debug-file';
  static const String streamAnalyzeFile = '/api/stream-analyze-file';
  static const String streamDebugFile = '/api/stream-debug-file';
  static const String patch = '/api/generate-patch';
  
  // Auth Endpoints (JWT)
  static const String checkEmail = '/api/auth/check-email';
  static const String login = '/api/auth/login';
  static const String register = '/api/auth/register';
  static const String googleLogin = '/api/auth/google';
  static const String firebaseLogin = '/api/auth/firebase';
  static const String logout = '/api/auth/logout';
  static const String deleteAccount = '/api/auth/account';

  // WebSocket Endpoints
  static String wsNotifications(String userId) => '/ws/$userId';

  // Dynamic Routes
  static String chats(String userId) => '/api/chats/$userId';
  static String userFiles(String userId) => '/api/user-files/$userId';
  static String messages(String chatId) => '/api/chats/$chatId/messages';
  static String chat(String chatId) => '/api/chats/$chatId';
  static String deleteChat(String chatId) => '/api/chats/$chatId';
  static String file(String fileId) => '/api/file/$fileId';
}
