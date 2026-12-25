/*
 * FIXES APPLIED: 2026-05-06
 * Bug #1 — RepaintBoundary + SizeTransition — line ~170 (in ChatScreen)
 * Bug #2 — compute() isolate for regex — line ~692
 * Bug #3 — CONCURRENCY FIX: Added cancellation guard to setUserId — line ~40
 */

import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:hive/hive.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/chat.dart';
import '../models/message.dart';
import '../models/app_file.dart';
import '../models/stream_chunk.dart';
import '../services/api_service.dart';
import 'package:file_picker/file_picker.dart';
import '../services/haptic_service.dart';
import '../services/stream_service.dart';
import '../services/websocket_service.dart';
import '../utils/word_reveal_buffer.dart';

/// Top-level function for isolate-safe regex parsing.
List<Map<String, String>> _parseCodeBlocks(String content) {
  final regExp = RegExp(r'```(\w+)?\n([\s\S]*?)```');
  return regExp
      .allMatches(content)
      .map(
        (m) => {'language': m.group(1) ?? 'python', 'code': m.group(2) ?? ''},
      )
      .toList();
}

/// Main state management for chat functionality.
class ChatProvider extends ChangeNotifier {
  static const String noAiFallbackMessage = AiStreamService.fallbackMessage;

  final ApiService _apiService;
  ApiService get apiService => _apiService;
  final AiStreamService _streamService;
  final WebSocketService _wsService;
  final Duration _aiTimeout;

  ChatProvider({
    ApiService? apiService,
    AiStreamService? streamService,
    WebSocketService? wsService,
    Duration aiTimeout = AiStreamService.defaultInitialTimeout,
  }) : _apiService = apiService ?? ApiService(aiTimeout: aiTimeout),
       _streamService = streamService ?? StreamService(initialTimeout: aiTimeout),
       _wsService = wsService ?? WebSocketService(),
       _aiTimeout = aiTimeout;

  /// Maps server-assigned messageIds back to the original local widget key so
  /// swapping local→server IDs never remounts MessageBubble or replays animations.
  final Map<String, String> _widgetKeys = {};
  String widgetKeyFor(String messageId) => _widgetKeys[messageId] ?? messageId;

  void _preserveWidgetKey(String oldId, String newId) {
    if (oldId == newId || newId.isEmpty) return;
    _widgetKeys[newId] = _widgetKeys.remove(oldId) ?? oldId;
  }

  /// Emits accumulated text for only the actively streaming assistant message,
  /// avoiding full list rebuilds on every incoming token.
  final ValueNotifier<String> streamingText = ValueNotifier<String>('');
  String? _streamingMessageId;
  String? get streamingMessageId => _streamingMessageId;
  int _messagesVersion = 0;
  /// Monotonic counter bumped when message content/status changes in place so
  /// list `Selector`s repaint reliably even when `messages.length` is unchanged.
  int get messagesVersion => _messagesVersion;

  /// Live structured progress notifiers (never faked; updated directly from SSE).
  final ValueNotifier<List<Map<String, String>>> activeAgentStatuses =
      ValueNotifier<List<Map<String, String>>>(const []);
  final ValueNotifier<Map<String, dynamic>?> activeWebSearchStatus =
      ValueNotifier<Map<String, dynamic>?>(null);

  bool _isOffline = false;
  bool get isOffline => _isOffline;

  String _lastPrompt = '';
  String _lastCode = '';
  String _lastError = '';

  // State
  List<Chat> _chats = [];
  List<Message> _messages = [];
  String? _currentChatId;
  String? _userId;
  bool _isStreaming = false;
  bool _isOrchestrating = false;
  bool _isLoading = false;
  String _selectedDifficulty = 'beginner';
  String _selectedLanguage = 'python';
  String _selectedMode = 'generate';
  String _latestCode = '';
  String _latestLanguage = 'python';
  String _selectedProvider = 'gemini';
  String? _selectedModel;
  String _activityLabel = 'Ready';
  StreamSubscription? _wsSubscription;
  bool _isEditorMode = false;
  bool _isSessionExpired = false;
  Timer? _localExpiryTimer;
  VoidCallback? _onSessionExpiredCallback;
  void Function(Map<String, dynamic>)? _onAgentStatusCallback;
  VoidCallback? _onStreamCompletedCallback;
  String? _errorMessage;

  void onAgentStatusUpdate(void Function(Map<String, dynamic>)? callback) {
    _onAgentStatusCallback = callback;
  }

  void onStreamCompleted(VoidCallback? callback) {
    _onStreamCompletedCallback = callback;
  }
  StreamSubscription? _streamSubscription;
  int _activeRequestId = 0;
  VoidCallback? _cancelActiveReveal;
  WordRevealBuffer? _activeRevealBuffer;

  // Rate Limiting visual state & countdown controls
  bool _isRateLimited = false;
  int _rateLimitRemainingSeconds = 0;
  Timer? _rateLimitTimer;

  bool get isRateLimited => _isRateLimited;
  int get rateLimitRemainingSeconds => _rateLimitRemainingSeconds;

  void setRateLimitCooldown(int seconds) {
    _isRateLimited = true;
    _rateLimitRemainingSeconds = seconds;
    _errorMessage = 'Rate limit reached. Please wait before generating again.';
    
    // Remove the empty streaming placeholder AI message
    if (_messages.isNotEmpty && _messages.last.role == 'ai' && _messages.last.content.isEmpty) {
      _messages.removeLast();
    }
    
    _streamingMessageId = null;
    streamingText.value = '';
    _isStreaming = false;
    _isOrchestrating = false;
    _isOffline = false;
    _currentContextStatus = null;
    _cancelHeartbeat();
    _activityLabel = 'Rate Limited';
    notifyListeners();

    _rateLimitTimer?.cancel();
    _rateLimitTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (_rateLimitRemainingSeconds > 1) {
        _rateLimitRemainingSeconds--;
        notifyListeners();
      } else {
        _isRateLimited = false;
        _rateLimitRemainingSeconds = 0;
        _errorMessage = null;
        _activityLabel = 'Ready';
        timer.cancel();
        _onStreamCompletedCallback?.call();
        notifyListeners();
      }
    });
  }

  /// Syncs backend shared daily limit state into chat send button disablement.
  void syncLimitState({
    required bool limitReached,
    DateTime? resetAt,
    Duration clockOffset = Duration.zero,
  }) {
    if (!limitReached) {
      if (_isRateLimited && _activityLabel == 'Limit reached') {
        _rateLimitTimer?.cancel();
        _isRateLimited = false;
        _rateLimitRemainingSeconds = 0;
        _errorMessage = null;
        _activityLabel = 'Ready';
        notifyListeners();
      }
      return;
    }
    final nowUtc = DateTime.now().toUtc().add(clockOffset);
    final secs = resetAt != null
        ? resetAt.difference(nowUtc).inSeconds.clamp(1, 86400 * 7)
        : 60;
    if (_isRateLimited && (_rateLimitRemainingSeconds - secs).abs() <= 2) {
      return;
    }
    _isRateLimited = true;
    _rateLimitRemainingSeconds = secs;
    _errorMessage = 'Limit reached';
    _activityLabel = 'Limit reached';
    _rateLimitTimer?.cancel();
    _rateLimitTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (_rateLimitRemainingSeconds > 1) {
        _rateLimitRemainingSeconds--;
        notifyListeners();
      } else {
        _isRateLimited = false;
        _rateLimitRemainingSeconds = 0;
        _errorMessage = null;
        _activityLabel = 'Ready';
        timer.cancel();
        _onStreamCompletedCallback?.call();
        notifyListeners();
      }
    });
    notifyListeners();
  }

  // Context awareness & heartbeat watchdog states
  String? _currentContextStatus;
  Timer? _heartbeatTimer;
  bool _isStalled = false;

  // CONCURRENCY FIX: Token to cancel delayed initialization on logout
  Timer? _bootTimer;

  final Map<String, List<Map<String, String>>> _codeCache = {};

  void setUserId(String? id, String? token) {
    if (_userId == id) return;

    // CONCURRENCY FIX: Cancel any pending boot timer to prevent ghost subscriptions
    _bootTimer?.cancel();
    _bootTimer = null;

    _localExpiryTimer?.cancel();
    _localExpiryTimer = null;

    _rateLimitTimer?.cancel();
    _rateLimitTimer = null;
    _isRateLimited = false;
    _rateLimitRemainingSeconds = 0;

    // HEARTBEAT & STREAM FIX: Cleanly abort and release active timers & stream networks
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
    _isStalled = false;
    _currentContextStatus = null;
    _streamingMessageId = null;
    streamingText.value = '';
    _isStreaming = false;
    _isOrchestrating = false;
    _isOffline = false;
    _streamSubscription?.cancel();
    _streamSubscription = null;

    _userId = id;
    _apiService.setToken(token);
    _streamService.setToken(token);

    _chats = [];
    _messages = [];
    _currentChatId = null;
    _useParallelOrchestration = false;
    _isMissionMode = false;
    _chatModeCache.clear();
    _codeCache.clear();
    _errorMessage = null;
    _latestCode = '';
    _latestLanguage = 'python';
    _selectedFiles = [];
    _codeCache.clear();

    _wsSubscription?.cancel();
    _wsSubscription = null;

    if (id != null) {
      _isSessionExpired = false;
      if (token != null) {
        _startLocalExpiryCheck(token);
      }
      // CONCURRENCY FIX: Assign to timer for explicit lifecycle management
      _bootTimer = Timer(const Duration(milliseconds: 100), () {
        if (_userId == id) {
          _wsService.connect(id, token);
          _wsSubscription = _wsService.stream.listen(
            (event) => _handleSyncEvent(event),
          );
        }
      });
      loadChats();
    } else {
      _wsService.disconnect();
      notifyListeners();
    }
  }

  void _handleSyncEvent(Map<String, dynamic> event) {
    final type = event['type'];
    if (type == 'chat_updated' || type == 'chat_created') {
      loadChats();
    } else if (type == 'message_received') {
      // Never overwrite the active chat's in-progress streaming message list
      // when the backend echoes the saved user/AI message over WebSocket.
      if (_currentChatId == event['chat_id'] && !_isStreaming) {
        loadMessages(_currentChatId!);
      }
      loadChats();
    } else if (type == 'chat_deleted') {
      if (_currentChatId == event['chat_id']) {
        _currentChatId = null;
        _messages = [];
      }
      loadChats();
    } else if (type == 'task_state_update') {
      final state = event['state'];
      final message = event['message'];
      if (state == 'completed' || state == 'failed') {
        _documentReadingStage = null;
      } else {
        _documentReadingStage = message;
      }
      notifyListeners();
    } else if (type == 'orchestration_state') {
      _activityLabel = event['message'];
      notifyListeners();
    } else if (type == 'approval_request') {
      final payload = event['data'];
      if (payload is Map<String, dynamic>) {
        enqueueApprovalRequest(payload);
      }
    } else if (type == 'file_status_updated') {
      final fileId = event['file_id'];
      final statusStr = event['status'];
      final riskScore = event['risk_score'] ?? 0;
      final riskLevel = event['risk_level'];
      final quarantineReason = event['quarantine_reason'];

      final idx = _selectedFiles.indexWhere((f) => f.fileId == fileId);
      if (idx != -1) {
        final currentFile = _selectedFiles[idx];
        FileUploadStatus newStatus;
        double newProgress = currentFile.progress;
        String? newError = currentFile.errorMessage;

        switch (statusStr) {
          case 'uploading':
            newStatus = FileUploadStatus.uploading;
            newProgress = 0.25;
            break;
          case 'validating':
            newStatus = FileUploadStatus.validating;
            newProgress = 0.5;
            break;
          case 'scanning':
            newStatus = FileUploadStatus.scanning;
            newProgress = 0.75;
            break;
          case 'parsing':
            newStatus = FileUploadStatus.parsing;
            newProgress = 0.9;
            break;
          case 'safe':
            newStatus = FileUploadStatus.ready;
            newProgress = 1.0;
            newError = null;
            break;
          case 'quarantined':
            newStatus = FileUploadStatus.quarantined;
            newProgress = 1.0;
            newError = 'Quarantined: $quarantineReason (Risk: $riskLevel, Score: $riskScore/100)';
            break;
          case 'blocked':
            newStatus = FileUploadStatus.failed;
            newProgress = 0.0;
            newError = 'Blocked: $quarantineReason';
            break;
          default:
            newStatus = FileUploadStatus.failed;
            newError = quarantineReason;
        }

        _selectedFiles[idx] = currentFile.copyWith(
          status: newStatus,
          progress: newProgress,
          errorMessage: newError,
        );
        notifyListeners();
      }
    }
  }

  // Getters
  List<Chat> get chats => _chats;

  Chat? get currentChat {
    if (_currentChatId == null) return null;
    for (var chat in _chats) {
      if (chat.chatId == _currentChatId) return chat;
    }
    return null;
  }

  List<Chat> get filteredChats {
    if (_searchQuery.isEmpty) return _chats;
    return _chats
        .where(
          (chat) =>
              chat.title.toLowerCase().contains(_searchQuery.toLowerCase()),
        )
        .toList();
  }

  String _searchQuery = '';
  String get searchQuery => _searchQuery;

  void setSearchQuery(String query) {
    _searchQuery = query;
    notifyListeners();
  }

  List<Message> get messages => _messages;
  String? get currentChatId => _currentChatId;
  bool get isStreaming => _isStreaming;
  bool get isOrchestrating => _isOrchestrating;
  bool get isLoading => _isLoading;
  String get selectedLanguage => _selectedLanguage;
  String get selectedMode => _selectedMode;
  String? get errorMessage => _errorMessage;
  String get selectedDifficulty => _selectedDifficulty;
  String get latestCode => _latestCode;
  String get latestLanguage => _latestLanguage;
  String get selectedProvider => _selectedProvider;
  String? get selectedModel => _selectedModel;
  String get activityLabel => _activityLabel;
  bool get isEditorMode => _isEditorMode;
  String? get currentContextStatus => _currentContextStatus;
  bool get isStalled => _isStalled;

  void toggleEditorMode() {
    _isEditorMode = !_isEditorMode;
    if (_isEditorMode) {
      _selectedMode = 'generate';
    }
    notifyListeners();
  }

  Future<void> initialize() async {
    await _loadModePrefs(_currentChatId);
    await loadChats();
  }

  void setLanguage(String language) {
    _selectedLanguage = language;
    notifyListeners();
  }

  void setDifficulty(String difficulty) {
    _selectedDifficulty = difficulty;
    notifyListeners();
  }

  void setMode(String mode) {
    _selectedMode = mode;
    notifyListeners();
  }

  void setProvider(String provider) {
    _selectedProvider = provider;
    _selectedModel = null;
    notifyListeners();
  }

  bool _deepDisabled = false;
  bool get deepDisabled => _deepDisabled;

  void syncDeepAvailability(bool available) {
    final nextDisabled = !available;
    if (_deepDisabled == nextDisabled && (!nextDisabled || !_useParallelOrchestration)) {
      return;
    }
    _deepDisabled = nextDisabled;
    if (nextDisabled && _useParallelOrchestration) {
      _useParallelOrchestration = false;
    }
    notifyListeners();
  }

  void setModel(String? model) {
    _selectedModel = model;
    notifyListeners();
  }

  /// Syncs explicit model selection from Jinnling Agent picker without
  /// altering Deep orchestration mode (controlled in chat input bar).
  void syncSelectedModel({
    required String provider,
    required String? model,
  }) {
    final changed = _selectedProvider != provider || _selectedModel != model;
    if (!changed) return;
    _selectedProvider = provider;
    _selectedModel = model;
    notifyListeners();
  }

  void stopStreaming() {
    stopGenerating();
  }

  void clearError() {
    _errorMessage = null;
    notifyListeners();
  }

  // Workspace Search Getters & Methods
  List<Map<String, dynamic>> _workspaceSearchResults = [];
  bool _isSearchingWorkspace = false;

  List<Map<String, dynamic>> get workspaceSearchResults => _workspaceSearchResults;
  bool get isSearchingWorkspace => _isSearchingWorkspace;

  Future<void> searchWorkspace(String query) async {
    if (query.trim().isEmpty) {
      _workspaceSearchResults = [];
      notifyListeners();
      return;
    }
    _isSearchingWorkspace = true;
    _errorMessage = null;
    notifyListeners();
    try {
      final results = await _apiService.searchWorkspace(query);
      _workspaceSearchResults = results;
    } catch (e) {
      _errorMessage = 'Search failed: ${e.toString()}';
      _workspaceSearchResults = [];
    } finally {
      _isSearchingWorkspace = false;
      notifyListeners();
    }
  }

  void clearWorkspaceSearchResults() {
    _workspaceSearchResults = [];
    notifyListeners();
  }

  // Code Critique Getters & Methods
  final Map<String, Map<String, dynamic>> _codeCritiques = {};
  final Map<String, bool> _critiqueLoadingStates = {};

  Map<String, dynamic>? getCritique(String code) => _codeCritiques[code];
  bool isCritiquing(String code) => _critiqueLoadingStates[code] ?? false;

  Future<void> critiqueCode(String code, String language) async {
    _critiqueLoadingStates[code] = true;
    notifyListeners();
    try {
      final results = await _apiService.critiqueCode(code, language);
      _codeCritiques[code] = results;
    } catch (e) {
      _errorMessage = 'Critique failed: ${e.toString()}';
    } finally {
      _critiqueLoadingStates[code] = false;
      notifyListeners();
    }
  }

  // Phase 5–6 state: pre-write diff approvals & reusable RAG collections
  final List<Map<String, dynamic>> _pendingApprovals = [];
  List<Map<String, dynamic>> _collections = [];
  final Set<String> _activeCollectionIds = {};

  List<Map<String, dynamic>> get pendingApprovals =>
      List.unmodifiable(_pendingApprovals);
  Map<String, dynamic>? get activeApproval =>
      _pendingApprovals.isEmpty ? null : _pendingApprovals.first;
  List<Map<String, dynamic>> get collections => List.unmodifiable(_collections);
  Set<String> get activeCollectionIds => Set.unmodifiable(_activeCollectionIds);

  void enqueueApprovalRequest(Map<String, dynamic> data) {
    final reqId = data['request_id']?.toString();
    if (reqId == null || reqId.isEmpty) return;
    if (_pendingApprovals.any((r) => r['request_id'] == reqId)) return;
    _pendingApprovals.add(Map<String, dynamic>.from(data));
    notifyListeners();
  }

  Future<bool> resolveApproval(String requestId, bool approved) async {
    var ok = false;
    try {
      ok = await _apiService.resolveApproval(requestId, approved);
    } catch (e) {
      debugPrint('Failed to resolve approval $requestId: $e');
    }
    _pendingApprovals.removeWhere((r) => r['request_id'] == requestId);
    notifyListeners();
    return ok;
  }

  Future<void> loadCollections() async {
    if (_userId == null) return;
    try {
      _collections = await _apiService.listCollections();
      notifyListeners();
    } catch (e) {
      debugPrint('Failed to load collections: $e');
    }
  }

  void toggleCollectionId(String collectionId) {
    if (!_activeCollectionIds.remove(collectionId)) {
      _activeCollectionIds.add(collectionId);
    }
    notifyListeners();
  }

  void removeCollectionId(String collectionId) {
    if (_activeCollectionIds.remove(collectionId)) {
      notifyListeners();
    }
  }

  /// Fork the current conversation up to [messageId] into a new chat.
  Future<String?> branchFromMessage(String messageId) async {
    final chatId = _currentChatId;
    if (chatId == null || _userId == null) return null;
    try {
      final res = await _apiService.branchChat(chatId, messageId);
      final newChatId = res['chat_id']?.toString();
      if (newChatId != null && newChatId.isNotEmpty) {
        await loadChats();
        await openChat(newChatId);
        return newChatId;
      }
    } catch (e) {
      _errorMessage = 'Could not branch conversation: $e';
      notifyListeners();
    }
    return null;
  }

  bool get isSessionExpired => _isSessionExpired;

  void onSessionExpired(VoidCallback callback) {
    _onSessionExpiredCallback = callback;
  }

  int? _streamingMessageIndex() {
    final targetId = _streamingMessageId;
    if (targetId != null && targetId.isNotEmpty) {
      final idx = _messages.lastIndexWhere((m) => m.messageId == targetId);
      if (idx != -1 && _messages[idx].role == 'ai') {
        return idx;
      }
    }
    if (_messages.isNotEmpty && _messages.last.role == 'ai') {
      return _messages.length - 1;
    }
    return null;
  }

  void _updateStreamingMessage(
    Message Function(Message msg) updater, {
    bool bumpVersion = true,
  }) {
    final idx = _streamingMessageIndex();
    if (idx == null) return;
    _messages[idx] = updater(_messages[idx]);
    if (bumpVersion) {
      _messagesVersion++;
    }
  }

  void handleSessionExpired() {
    if (_isSessionExpired) return;
    _isSessionExpired = true;
    _streamingMessageId = null;
    streamingText.value = '';
    _isStreaming = false;
    _isOrchestrating = false;
    _isOffline = false;
    _activityLabel = 'Session Expired';
    _cancelHeartbeat();
    _wsSubscription?.cancel();
    _wsSubscription = null;
    _wsService.disconnect();
    notifyListeners();

    _localExpiryTimer?.cancel();
    _localExpiryTimer = Timer(const Duration(milliseconds: 2500), completeSessionExpiryNow);
  }

  /// Immediately clears local state and triggers the sign-in redirect without
  /// waiting for the session-expiry countdown timer.
  void completeSessionExpiryNow() {
    _localExpiryTimer?.cancel();
    _localExpiryTimer = null;
    clearAllState();
    if (_onSessionExpiredCallback != null) {
      _onSessionExpiredCallback!();
    }
  }

  void clearAllState() {
    _chats = [];
    _messages = [];
    _currentChatId = null;
    _useParallelOrchestration = false;
    _isMissionMode = false;
    _chatModeCache.clear();
    _codeCache.clear();
    _errorMessage = null;
    _latestCode = '';
    _latestLanguage = 'python';
    _selectedFiles = [];
    _codeCache.clear();
    _selectedFiles = [];
    _latestCode = '';
    _latestLanguage = 'python';
    _pendingApprovals.clear();
    _collections = [];
    _activeCollectionIds.clear();
    _isSessionExpired = false;
    notifyListeners();
  }

  void _startLocalExpiryCheck(String token) {
    _localExpiryTimer?.cancel();

    final expiry = _jwtExpiry(token);
    if (expiry == null) {
      handleSessionExpired();
      return;
    }

    final remaining = expiry.difference(DateTime.now().add(const Duration(seconds: 5)));
    if (remaining <= Duration.zero) {
      handleSessionExpired();
      return;
    }

    // One-shot timer instead of polling every 10 seconds
    _localExpiryTimer = Timer(remaining, () {
      if (_userId != null && !_isSessionExpired) {
        handleSessionExpired();
      }
    });
  }

  DateTime? _jwtExpiry(String token) {
    try {
      final parts = token.split('.');
      if (parts.length != 3) return null;
      final normalized = base64Url.normalize(parts[1]);
      final resp = utf8.decode(base64Url.decode(normalized));
      final map = jsonDecode(resp) as Map<String, dynamic>;
      if (map.containsKey('exp')) {
        return DateTime.fromMillisecondsSinceEpoch((map['exp'] as int) * 1000);
      }
      // Valid JWT without explicit exp claim: schedule far future check
      return DateTime.now().add(const Duration(days: 30));
    } catch (e) {
      debugPrint('Error decoding JWT token: $e');
      return null;
    }
  }

  Future<void> loadChats() async {
    if (_userId == null) return;
    
    // 1. Optimistic Local Hydration: Load cached conversations in <10ms
    try {
      final box = await Hive.openBox('cached_chats_box_$_userId');
      final cachedJson = box.get('chats_list');
      if (cachedJson != null) {
        final decoded = jsonDecode(cachedJson) as List;
        _chats = decoded.map((c) => Chat.fromJson(c)).toList();
        notifyListeners();
      }
    } catch (e) {
      debugPrint('⚠️ Error reading chats cache: $e');
    }

    // 2. Background Revalidation: Fetch fresh PostgreSQL data silently
    try {
      final freshChats = await _apiService.getChats(_userId!);
      _chats = freshChats;
      notifyListeners();

      // 3. Keep Cache database updated in the background
      await _saveChatsCache(freshChats);
    } catch (e) {
      if (e is SessionExpiredException || e.toString().contains('Session expired') || e.toString().contains('401') || e.toString().contains('403')) {
        handleSessionExpired();
        return;
      }
      _errorMessage = 'Failed to load chats: $e';
      notifyListeners();
    }
  }

  Future<void> _saveChatsCache(List<Chat> chats) async {
    try {
      final box = await Hive.openBox('cached_chats_box_$_userId');
      await box.put('chats_list', jsonEncode(chats.map((c) => c.toJson()).toList()));
    } catch (e) {
      debugPrint('⚠️ Error updating cache: $e');
    }
  }

  Future<List<Chat>> getChatsFromApi(String userId, {int page = 1, int limit = 20}) async {
    return await _apiService.getChats(userId, page: page, limit: limit);
  }

  Future<void> appendChats(List<Chat> newChats) async {
    final existingIds = _chats.map((c) => c.chatId).toSet();
    for (var chat in newChats) {
      if (!existingIds.contains(chat.chatId)) {
        _chats.add(chat);
      }
    }
    notifyListeners();

    await _saveChatsCache(_chats);
  }

  Future<void> loadMessages(String chatId) async {
    try {
      final fetched = await _apiService.getMessages(chatId);
      // Discard stale loads if user switched chats or started streaming meanwhile.
      if (_currentChatId != chatId || _isStreaming) return;
      _messages = fetched;
      _messagesVersion++;
      await _updateLatestCode();
      notifyListeners();
    } catch (e) {
      if (e is SessionExpiredException || e.toString().contains('Session expired') || e.toString().contains('401') || e.toString().contains('403')) {
        handleSessionExpired();
        return;
      }
      _errorMessage = 'Failed to load messages: $e';
      notifyListeners();
    }
  }

  Future<void> deleteChat(String chatId) async {
    final previousChats = List<Chat>.from(_chats);

    // 1. Optimistic UI: Instantly remove chat from frontend state
    _chats.removeWhere((c) => c.chatId == chatId);
    if (_currentChatId == chatId) {
      _currentChatId = null;
      _messages = [];
      _useParallelOrchestration = false;
      _isMissionMode = false;
    }
    unawaited(_removeModePrefs(chatId));
    notifyListeners();

    try {
      final success = await _apiService.deleteChat(chatId);
      if (!success) {
        // Rollback state if api reports failure
        _chats = previousChats;
        _errorMessage = 'Server refused deletion. Rolling back state...';
        notifyListeners();
      } else {
        // Silently update cache box
        await _saveChatsCache(_chats);
      }
    } catch (e) {
      if (e is SessionExpiredException || e.toString().contains('Session expired') || e.toString().contains('401') || e.toString().contains('403')) {
        handleSessionExpired();
        return;
      }
      // Rollback state on connection or parsing failure
      _chats = previousChats;
      _errorMessage = 'Connection failure: $e. Reverted optimistic delete.';
      notifyListeners();
    }
  }

  void _abortActiveStreamForSwitch() {
    _activeRequestId++;
    _cancelActiveReveal?.call();
    _cancelActiveReveal = null;
    _activeRevealBuffer = null;
    _cancelHeartbeat();
    _currentContextStatus = null;
    stopDocumentAnalysisStages();
    final sub = _streamSubscription;
    _streamSubscription = null;
    if (sub != null) {
      unawaited(sub.cancel());
    }
    if (_isStreaming) {
      _streamService.cancel();
      _isStreaming = false;
    }
    _streamingMessageId = null;
    streamingText.value = '';
    _activityLabel = 'Ready';
  }

  Future<void> openChat(String chatId) async {
    _abortActiveStreamForSwitch();
    _widgetKeys.clear();
    _currentChatId = chatId;
    _messages = []; // Clear instantly to enable immediate UI switch
    // Reset mode flags immediately so another chat's mode never bleeds over.
    _useParallelOrchestration = false;
    _isMissionMode = false;
    _webSearchEnabled = false;
    _selectedMode = 'generate';
    _isLoading = true;
    notifyListeners();
    await _loadModePrefs(chatId);
    await loadMessages(chatId);
    _isLoading = false;
    notifyListeners();
  }

  void newChat() {
    _abortActiveStreamForSwitch();
    _widgetKeys.clear();
    _currentChatId = null;
    _messages = [];
    _errorMessage = null;
    _useParallelOrchestration = false;
    _isMissionMode = false;
    _webSearchEnabled = false;
    _selectedMode = 'generate';
    unawaited(_saveModePrefs(null));
    notifyListeners();
  }

  void setOffline(bool offline) {
    if (_isOffline == offline) return;
    _isOffline = offline;
    notifyListeners();
  }

  void setMessageFeedback(String messageId, int feedback) {
    final idx = _messages.indexWhere((m) => m.messageId == messageId);
    if (idx == -1) return;
    final current = _messages[idx].feedback;
    final next = current == feedback ? 0 : feedback;
    _messages[idx] = _messages[idx].copyWith(feedback: next);
    notifyListeners();

    final chatId = _currentChatId;
    if (chatId != null && chatId.isNotEmpty) {
      unawaited(_apiService.saveMessageFeedback(chatId, messageId, next));
    }
  }

  bool _looksLikeOfflineError(Object error) {
    final msg = error.toString().toLowerCase();
    return msg.contains('connection error') ||
        msg.contains('connection timed out') ||
        msg.contains('socketexception') ||
        msg.contains('clientexception') ||
        msg.contains('failed to fetch') ||
        msg.contains('network is unreachable');
  }

  bool _useParallelOrchestration = false;
  bool _isMissionMode = false;
  bool _isWebMode = false;
  bool _webSearchEnabled = false;

  bool get useParallelOrchestration => _useParallelOrchestration;
  bool get isMissionMode => _isMissionMode;
  bool get isWebMode => _isWebMode;
  bool get webSearchEnabled => _webSearchEnabled;
  bool get isBusy => _isStreaming || _isLoading || _isOrchestrating;

  /// Active mode labels for attaching to each sent message.
  List<String> get activeModes {
    if (_isMissionMode) return const ['plan'];
    final modes = <String>[];
    if (_useParallelOrchestration) modes.add('deep');
    if (_webSearchEnabled) modes.add('web');
    return modes;
  }

  final Map<String, ({bool plan, bool deep, bool web})> _chatModeCache = {};

  static String _chatKey(String? chatId) => chatId ?? 'draft';
  static String _planKey(String? chatId) => 'chat_plan_mode_${_chatKey(chatId)}';
  static String _deepKey(String? chatId) => 'chat_deep_mode_${_chatKey(chatId)}';
  static String _webKey(String? chatId) => 'chat_web_mode_${_chatKey(chatId)}';

  Future<void> _loadModePrefs(String? chatId) async {
    final key = _chatKey(chatId);
    final cached = _chatModeCache[key];
    if (cached != null) {
      _isMissionMode = cached.plan;
      _useParallelOrchestration = cached.deep;
      _webSearchEnabled = cached.web;
      notifyListeners();
      return;
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      if (_currentChatId != chatId) return;
      final plan = prefs.getBool(_planKey(chatId)) ?? false;
      final deep = prefs.getBool(_deepKey(chatId)) ?? false;
      final web = prefs.getBool(_webKey(chatId)) ?? false;
      // Enforce valid states even if stale storage had plan + deep/web true.
      final resolvedPlan = (plan && (deep || web)) ? false : plan;
      _chatModeCache[key] = (plan: resolvedPlan, deep: deep, web: web);
      _isMissionMode = resolvedPlan;
      _useParallelOrchestration = deep;
      _webSearchEnabled = web;
      notifyListeners();
    } catch (_) {
      // Leave safe false defaults in tests or restricted storage.
    }
  }

  Future<void> _saveModePrefs(String? chatId) async {
    final key = _chatKey(chatId);
    _chatModeCache[key] = (
      plan: _isMissionMode,
      deep: _useParallelOrchestration,
      web: _webSearchEnabled,
    );
    try {
      final prefs = await SharedPreferences.getInstance();
      final latest = _chatModeCache[key];
      if (latest == null) return;
      await prefs.setBool(_planKey(chatId), latest.plan);
      await prefs.setBool(_deepKey(chatId), latest.deep);
      await prefs.setBool(_webKey(chatId), latest.web);
    } catch (_) {}
  }

  Future<void> _removeModePrefs(String chatId) async {
    _chatModeCache.remove(chatId);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_planKey(chatId));
      await prefs.remove(_deepKey(chatId));
      await prefs.remove(_webKey(chatId));
    } catch (_) {}
  }

  void _promoteDraftModePrefs(String newChatId) {
    _chatModeCache[newChatId] = (
      plan: _isMissionMode,
      deep: _useParallelOrchestration,
      web: _webSearchEnabled,
    );
    _chatModeCache['draft'] = (plan: false, deep: false, web: false);
    unawaited(() async {
      await _saveModePrefs(newChatId);
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool(_planKey(null), false);
        await prefs.setBool(_deepKey(null), false);
        await prefs.setBool(_webKey(null), false);
      } catch (_) {}
    }());
  }

  /// Single source of truth for mode transitions.
  /// Valid states: Normal, Web, Deep, Deep + Web, Plan.
  /// Locked while a request is running.
  bool setModes({bool? plan, bool? deep, bool? web}) {
    if (isBusy) return false;
    var nextPlan = plan ?? _isMissionMode;
    var nextDeep = deep ?? _useParallelOrchestration;
    var nextWeb = web ?? _webSearchEnabled;

    if (plan == true) {
      nextDeep = false;
      nextWeb = false;
    } else if (deep == true || web == true) {
      nextPlan = false;
    }

    _isMissionMode = nextPlan;
    _useParallelOrchestration = nextDeep;
    _webSearchEnabled = nextWeb;
    unawaited(_saveModePrefs(_currentChatId));
    notifyListeners();
    return true;
  }

  void setParallelOrchestration(bool active) => setModes(deep: active);

  void setMissionMode(bool active) => setModes(plan: active);

  void toggleParallelOrchestration() => setModes(deep: !_useParallelOrchestration);

  void toggleMissionMode() => setModes(plan: !_isMissionMode);

  void toggleWebSearch() => setModes(web: !_webSearchEnabled);

  void setWebMode(bool active) {
    _isWebMode = active;
    notifyListeners();
  }

  void toggleWebMode() {
    _isWebMode = !_isWebMode;
    notifyListeners();
  }

  Future<void> sendMessage({
    required String prompt,
    String code = '',
    String error = '',
    double? temperature,
    int? maxTokens,
    Map<String, String>? customApiKeys,
  }) async {
    if (_isStreaming || _isLoading) return;
    _errorMessage = null;
    _isOffline = false;
    _lastPrompt = prompt;
    _lastCode = code;
    _lastError = error;

    final effectiveMode = (_selectedMode == 'debug' || _selectedMode == 'explain') &&
            code.trim().isEmpty &&
            error.trim().isEmpty &&
            prompt.trim().isNotEmpty
        ? 'generate'
        : _selectedMode;

    final userContent = effectiveMode == 'generate'
        ? prompt
        : effectiveMode == 'debug'
        ? '**Code:**\n```$_selectedLanguage\n$code\n```\n\n**Error:** $error'
        : '```$_selectedLanguage\n$code\n```';

    final userMessage = Message.userMessage(
      content: userContent,
      type: effectiveMode,
      language: _selectedLanguage,
      fileId: _selectedFiles.isNotEmpty ? _selectedFiles.first.fileId : null,
      modes: activeModes,
    );

    _messages.add(userMessage);
    notifyListeners();

    try {
      final fileIds = _selectedFiles.map((f) => f.fileId).toList();
      await _streamMessage(
        prompt,
        code,
        error,
        fileIds: fileIds,
        temperature: temperature,
        maxTokens: maxTokens,
        customApiKeys: customApiKeys,
        modeOverride: effectiveMode,
        localUserMessageId: userMessage.messageId,
      );

      // Clear files after successful send
      _selectedFiles = [];
      notifyListeners();
    } on RateLimitException catch (e) {
      setRateLimitCooldown(e.retryAfter);
    } catch (e) {
      _activityLabel = 'Ready';
      _streamingMessageId = null;
      streamingText.value = '';
      _isStreaming = false;
      _isOrchestrating = false;
      _isOffline = _looksLikeOfflineError(e);
      _messages.add(Message(
        messageId: 'err_${DateTime.now().millisecondsSinceEpoch}',
        role: 'ai',
        content: noAiFallbackMessage,
        timestamp: DateTime.now(),
        type: _selectedMode,
        language: _selectedLanguage,
        isError: true,
        retryPrompt: prompt,
      ));
      notifyListeners();
    }
  }

  /// Retries an error or completed assistant turn without duplicating the user turn.
  Future<void> retryMessage(Message aiMessage) async {
    if (_isStreaming || _isLoading) return;
    final idx = _messages.indexWhere((m) => m.messageId == aiMessage.messageId);
    if (idx == -1) return;

    String? prompt = aiMessage.retryPrompt;
    if (prompt == null || prompt.trim().isEmpty) {
      for (int i = idx - 1; i >= 0; i--) {
        if (_messages[i].role == 'user') {
          prompt = _messages[i].content;
          break;
        }
      }
    }
    prompt ??= _lastPrompt;
    if (prompt.trim().isEmpty) return;

    _messages.removeAt(idx);
    _messagesVersion++;
    _errorMessage = null;
    _isOffline = false;
    notifyListeners();

    try {
      final fileIds = _selectedFiles.map((f) => f.fileId).toList();
      await _streamMessage(
        prompt,
        _lastCode,
        _lastError,
        fileIds: fileIds,
        skipSaveUserMessage: true,
        bypassCache: true,
      );
    } on RateLimitException catch (e) {
      setRateLimitCooldown(e.retryAfter);
    } catch (e) {
      _streamingMessageId = null;
      streamingText.value = '';
      _isStreaming = false;
      _isOrchestrating = false;
      _isOffline = _looksLikeOfflineError(e);
      _messages.add(Message(
        messageId: 'err_${DateTime.now().millisecondsSinceEpoch}',
        role: 'ai',
        content: noAiFallbackMessage,
        timestamp: DateTime.now(),
        type: _selectedMode,
        language: _selectedLanguage,
        isError: true,
        retryPrompt: prompt,
      ));
      notifyListeners();
    }
  }

  Future<void> fixCode(String code, String language) async {
    final prevMode = _selectedMode;
    _selectedLanguage = language;
    _selectedMode = 'debug';
    try {
      await sendMessage(
        prompt: "Fix this code and explain the changes.",
        code: code,
        error: "Potential issues or bugs found by user.",
      );
    } finally {
      _selectedMode = prevMode;
    }
  }

  Future<void> optimizeCode(String code, String language) async {
    _selectedLanguage = language;
    _selectedMode = 'generate';
    await sendMessage(
      prompt: "Optimize this code for better performance and readability.",
      code: code,
    );
  }

  String? _planPlaceholderUserMsgId;
  String? _planPlaceholderAiMsgId;

  /// Immediately displays the user turn and a live process placeholder when
  /// Plan mode starts fetching clarifying questions or generating a plan.
  void beginPlanDraftPlaceholder(String prompt) {
    final userMsg = Message.userMessage(
      content: prompt,
      type: 'generate',
      language: _selectedLanguage,
      modes: const ['plan'],
    );
    final aiMsg = Message.aiStreaming(
      type: 'generate',
      language: _selectedLanguage,
      retryPrompt: prompt,
      modes: const ['plan'],
    );
    _planPlaceholderUserMsgId = userMsg.messageId;
    _planPlaceholderAiMsgId = aiMsg.messageId;
    _messages.add(userMsg);
    _messages.add(aiMsg);
    _streamingMessageId = aiMsg.messageId;
    streamingText.value = '';
    activeWebSearchStatus.value = null;
    activeAgentStatuses.value = const [
      {
        'role': 'questions',
        'state': 'working',
        'detail': 'Checking if any clarifying questions are needed',
      },
    ];
    _isStreaming = true;
    _isStalled = false;
    _activityLabel = 'Preparing plan';
    notifyListeners();
  }

  /// Updates the live process rows shown while a plan draft is being prepared.
  void updatePlanDraftStages(List<Map<String, String>> stages) {
    if (_planPlaceholderAiMsgId == null) return;
    activeAgentStatuses.value = stages;
    notifyListeners();
  }

  /// Removes temporary plan-draft placeholder messages once persisted history
  /// loads, the user cancels questions, or a fallback stream starts.
  void clearPlanDraftPlaceholder({bool removeUserMessage = true}) {
    final aiId = _planPlaceholderAiMsgId;
    final userId = _planPlaceholderUserMsgId;
    _planPlaceholderAiMsgId = null;
    _planPlaceholderUserMsgId = null;
    if (aiId != null) {
      _messages.removeWhere((m) => m.messageId == aiId);
      if (_streamingMessageId == aiId) {
        _streamingMessageId = null;
        _isStreaming = false;
        streamingText.value = '';
      }
    }
    if (removeUserMessage && userId != null) {
      _messages.removeWhere((m) => m.messageId == userId);
    }
    activeAgentStatuses.value = const [];
    _activityLabel = 'Ready';
    notifyListeners();
  }

  Future<void> _streamMessage(
    String prompt,
    String code,
    String error, {
    List<String>? fileIds,
    double? temperature,
    int? maxTokens,
    Map<String, String>? customApiKeys,
    bool skipSaveUserMessage = false,
    bool bypassCache = false,
    String? modeOverride,
    String? localUserMessageId,
  }) async {
    final effectiveMode = modeOverride ??
        ((_selectedMode == 'debug' || _selectedMode == 'explain') &&
                code.trim().isEmpty &&
                error.trim().isEmpty &&
                prompt.trim().isNotEmpty
            ? 'generate'
            : _selectedMode);
    final requestId = ++_activeRequestId;
    final aiMessage = Message.aiStreaming(
      type: effectiveMode,
      language: _selectedLanguage,
      retryPrompt: prompt,
      modes: activeModes,
    );
    activeAgentStatuses.value = _useParallelOrchestration
        ? const [
            {
              'role': 'security',
              'state': 'working',
              'detail': 'Connecting to Deep orchestrator',
            },
          ]
        : const [];
    activeWebSearchStatus.value = null;
    _streamingMessageId = aiMessage.messageId;
    streamingText.value = '';
    _messages.add(aiMessage);
    _isStreaming = true;
    _isStalled = false;
    _currentContextStatus = null;
    _activityLabel =
        'Streaming from ${_providerDisplayName(_selectedProvider)}';
    _resetHeartbeat();
    notifyListeners();
    final fullBuffer = StringBuffer();
    var handledTerminalEvent = false;
    HapticService.instance.resetThrottle();
    final revealBuffer = WordRevealBuffer(
      // Batched 50ms cadence (~20Hz) with adaptive catch-up keeps streaming crisp
      // and avoids piling up Markdown rebuilds or lagging behind fast models.
      stepInterval: const Duration(milliseconds: 50),
      onEmit: (revealed, wordsAdded) {
        if (requestId != _activeRequestId) return;
        if (streamingText.value != revealed) {
          streamingText.value = revealed;
        }
        if (wordsAdded > 0) {
          HapticService.instance.onWordRevealed();
        }
      },
    );
    _activeRevealBuffer = revealBuffer;
    _cancelActiveReveal = () {
      revealBuffer.cancel();
    };

    if (fileIds != null && fileIds.isNotEmpty) {
      _documentReadingStage = "Initializing indexer...";
      notifyListeners();
    }

    try {
      final prevSub = _streamSubscription;
      _streamSubscription = null;
      await prevSub?.cancel();

      final isAiReady =
          _streamService.isConfigured && _selectedProvider.trim().isNotEmpty;
      final effectiveInitialTimeout =
          (_useParallelOrchestration || _isMissionMode) &&
                  _aiTimeout < const Duration(seconds: 30)
              ? const Duration(seconds: 30)
              : _aiTimeout;
      final effectiveIdleTimeout =
          (_useParallelOrchestration || _isMissionMode)
              ? const Duration(seconds: 25)
              : const Duration(seconds: 60);
      final stream = AiStreamService.guardStream(
        isAiReady
            ? _streamService.streamResponse(
                userId: _userId ?? 'anonymous',
                type: effectiveMode,
                language: _selectedLanguage,
                prompt: prompt,
                code: code,
                error: error,
                chatId: _currentChatId,
                difficulty: _selectedDifficulty,
                provider: _selectedProvider,
                modelName: _selectedModel,
                fileIds: fileIds,
                temperature: temperature,
                maxTokens: maxTokens,
                customApiKeys: customApiKeys,
                planMode: _isMissionMode,
                deepMode: _useParallelOrchestration,
                webSearch: _webSearchEnabled,
                requestId: requestId.toString(),
                skipSaveUserMessage: skipSaveUserMessage,
                bypassCache: bypassCache,
              )
            : const Stream<StreamChunk>.empty(),
        onAbort: _streamService.cancel,
        initialTimeout: effectiveInitialTimeout,
        idleTimeout: effectiveIdleTimeout,
        isConfigured: isAiReady,
      );

      _streamSubscription = stream.listen(
            (chunk) async {
              // Discard late chunks from cancelled/superseded requests (e.g. edit/unsend).
              if (requestId != _activeRequestId) return;

              // Capture server-assigned chat_id on the very first SSE event so
              // stopping/dropping an initial reply never splits into a second chat.
              if (chunk.chatId != null && _currentChatId == null) {
                _currentChatId = chunk.chatId;
                _promoteDraftModePrefs(chunk.chatId!);
              }

              // Sync server-assigned user_message_id so edit/unsend hit the real DB row
              // without remounting the user bubble.
              final curLocalUserId = localUserMessageId;
              final serverUserId = chunk.userMessageId;
              if (serverUserId != null &&
                  serverUserId.isNotEmpty &&
                  curLocalUserId != null) {
                final uIdx = _messages.indexWhere((m) => m.messageId == curLocalUserId);
                if (uIdx != -1 && _messages[uIdx].messageId != serverUserId) {
                  _preserveWidgetKey(curLocalUserId, serverUserId);
                  _messages[uIdx] = _messages[uIdx].copyWith(messageId: serverUserId);
                  localUserMessageId = serverUserId;
                  _messagesVersion++;
                  notifyListeners();
                }
              }

              // Server keep-alive heartbeat: reset silence watchdog without touching UI.
              if (chunk.eventType == 'ping') {
                _isStalled = false;
                _resetHeartbeat();
                return;
              }

              // Real per-role progress events from Deep orchestrator
              if (chunk.eventType == 'agent_status' && chunk.role != null) {
                final list = List<Map<String, String>>.from(activeAgentStatuses.value);
                final role = chunk.role!;
                final entry = <String, String>{
                  'role': role,
                  'state': chunk.roleState ?? 'waiting',
                  if (chunk.roleDetail != null && chunk.roleDetail!.isNotEmpty)
                    'detail': chunk.roleDetail!,
                  if (chunk.roleError != null && chunk.roleError!.isNotEmpty)
                    'error': chunk.roleError!,
                };
                final existingIdx = list.indexWhere((e) => e['role'] == role);
                if (existingIdx >= 0) {
                  list[existingIdx] = entry;
                } else {
                  list.add(entry);
                }
                activeAgentStatuses.value = list;
                _isStalled = false;
                _resetHeartbeat();
                return;
              }

              // Real web search progress & citation source events from Tavily
              if (chunk.eventType == 'web_search') {
                activeWebSearchStatus.value = {
                  'state': chunk.webState ?? 'searching',
                  'count': chunk.webCount ?? 0,
                  'sources': chunk.sources ?? const <Map<String, String>>[],
                  'not_verified': chunk.notWebVerified,
                  'status': chunk.status ?? '',
                };
                _currentContextStatus = chunk.status;
                _isStalled = false;
                _resetHeartbeat();
                return;
              }

              // Parse live context awareness status badges (no full-list rebuild needed)
              if (chunk.status != null && chunk.status!.isNotEmpty) {
                _currentContextStatus = chunk.status;
                _isStalled = false;
                _resetHeartbeat();
                return;
              }

              if (chunk.text.isNotEmpty || chunk.done || chunk.error != null) {
                stopDocumentAnalysisStages();
                _currentContextStatus = null;
                _isStalled = false;
                _resetHeartbeat();
              }

              if (chunk.agentStatus != null) {
                _onAgentStatusCallback?.call(chunk.agentStatus!);
              }

              if (chunk.error != null) {
                handledTerminalEvent = true;
                _cancelHeartbeat();
                _currentContextStatus = null;
                stopDocumentAnalysisStages();
                final errStr = chunk.error!;
                if (chunk.modelUnavailable || chunk.deepUnavailable) {
                  _streamingMessageId = null;
                  streamingText.value = '';
                  _isStreaming = false;
                  _isOrchestrating = false;
                  _updateStreamingMessage(
                    (m) => m.copyWith(
                      content: errStr,
                      isError: true,
                      retryPrompt: prompt,
                    ),
                  );
                  if (chunk.agentStatus == null) {
                    _onStreamCompletedCallback?.call();
                  }
                  final sub = _streamSubscription;
                  _streamSubscription = null;
                  notifyListeners();
                  unawaited(sub?.cancel());
                  return;
                }
                if (chunk.limitReached || errStr == 'Limit reached') {
                  _streamingMessageId = null;
                  streamingText.value = '';
                  _isStreaming = false;
                  _isOrchestrating = false;
                  final refreshDt = chunk.nextRefreshAt != null
                      ? DateTime.tryParse(chunk.nextRefreshAt!)?.toUtc()
                      : null;
                  syncLimitState(limitReached: true, resetAt: refreshDt);
                  _updateStreamingMessage(
                    (m) => m.copyWith(
                      content: 'Limit reached',
                      isError: true,
                      retryPrompt: prompt,
                    ),
                  );
                  if (chunk.agentStatus == null) {
                    _onStreamCompletedCallback?.call();
                  }
                  final sub = _streamSubscription;
                  _streamSubscription = null;
                  notifyListeners();
                  unawaited(sub?.cancel());
                  return;
                }
                if (errStr.startsWith('RATE_LIMIT_EXCEEDED:')) {
                  _streamingMessageId = null;
                  streamingText.value = '';
                  final retrySeconds = int.tryParse(errStr.split(':')[1]) ?? 60;
                  setRateLimitCooldown(retrySeconds);
                  final sub = _streamSubscription;
                  _streamSubscription = null;
                  unawaited(sub?.cancel());
                  return;
                }
                if (errStr.contains('401') || errStr.contains('403') || errStr.contains('credentials') || errStr.contains('Unauthorized') || errStr.contains('Forbidden')) {
                  _streamingMessageId = null;
                  streamingText.value = '';
                  handleSessionExpired();
                  final sub = _streamSubscription;
                  _streamSubscription = null;
                  unawaited(sub?.cancel());
                  return;
                }
                _errorMessage = errStr == noAiFallbackMessage ? null : chunk.error;
                _isOffline = _looksLikeOfflineError(errStr);
                revealBuffer.cancel();
                _cancelActiveReveal = null;
                _activeRevealBuffer = null;
                final partial = revealBuffer.revealedText.trim().isNotEmpty
                    ? revealBuffer.revealedText.trim()
                    : fullBuffer.toString().trim();
                final errorText =
                    partial.isNotEmpty ? partial : noAiFallbackMessage;
                if (_currentChatId != null && partial.isEmpty) {
                  final synced = await _trySyncCompletedMessageFromServer(
                    _currentChatId!,
                    requestId: requestId,
                  );
                  if (synced) return;
                }
                if (requestId != _activeRequestId) return;
                _updateStreamingMessage(
                  (m) => m.copyWith(
                    content: errorText,
                    isError: true,
                    retryPrompt: prompt,
                    agentStatuses: activeAgentStatuses.value,
                  ),
                );
                _streamingMessageId = null;
                streamingText.value = '';
                activeAgentStatuses.value = const [];
                activeWebSearchStatus.value = null;
                _isStreaming = false;
                _activityLabel = 'Ready';
                final errSub = _streamSubscription;
                _streamSubscription = null;
                notifyListeners();
                unawaited(errSub?.cancel());
                return;
              }

              if (chunk.done) {
                handledTerminalEvent = true;
                _cancelHeartbeat();
                _currentContextStatus = null;
                _isOffline = false;
                if (chunk.chatId != null) {
                  final wasDraft = _currentChatId == null;
                  _currentChatId = chunk.chatId;
                  if (wasDraft) {
                    _promoteDraftModePrefs(chunk.chatId!);
                  }
                }
                if (revealBuffer.hasPending) {
                  await revealBuffer.drain();
                } else {
                  revealBuffer.markStreamEnded();
                }
                if (requestId != _activeRequestId) return;
                _cancelActiveReveal = null;
                _activeRevealBuffer = null;
                final finalText = fullBuffer.toString();
                final isEmptyAnswer = finalText.trim().isEmpty;
                final ws = activeWebSearchStatus.value;
                final finalSources = (ws?['sources'] as List?)
                        ?.whereType<Map<String, String>>()
                        .toList() ??
                    const <Map<String, String>>[];
                if (chunk.messageId != null && chunk.messageId!.isNotEmpty) {
                  _preserveWidgetKey(aiMessage.messageId, chunk.messageId!);
                }
                _updateStreamingMessage(
                  (m) => m.copyWith(
                    content: isEmptyAnswer ? noAiFallbackMessage : finalText,
                    messageId: chunk.messageId,
                    modelName: chunk.modelName,
                    isError: isEmptyAnswer,
                    retryPrompt: prompt,
                    sources: finalSources,
                    notWebVerified: ws?['not_verified'] == true,
                    agentStatuses: activeAgentStatuses.value,
                  ),
                );
                _streamingMessageId = null;
                streamingText.value = '';
                activeAgentStatuses.value = const [];
                activeWebSearchStatus.value = null;
                _isStreaming = false;
                _activityLabel = 'Ready';
                final doneSub = _streamSubscription;
                _streamSubscription = null;
                notifyListeners();
                if (!isEmptyAnswer) {
                  HapticService.instance.onReplyCompleted();
                }
                if (chunk.agentStatus == null) {
                  _onStreamCompletedCallback?.call();
                }
                unawaited(doneSub?.cancel());
                await _updateLatestCode();
                if (_userId != null) {
                  loadChats();
                }
                return;
              }

              _isOffline = false;
              fullBuffer.write(chunk.text);
              revealBuffer.push(chunk.text);
            },
            onError: (e) async {
              if (requestId != _activeRequestId || handledTerminalEvent) return;
              revealBuffer.cancel();
              _cancelHeartbeat();
              _currentContextStatus = null;
              _isOffline = _looksLikeOfflineError(e);
              
              if (_currentChatId != null) {
                // First check if the server already completed and saved the reply
                // (never resends the prompt automatically).
                final synced = await _trySyncCompletedMessageFromServer(
                  _currentChatId!,
                  requestId: requestId,
                );
                if (synced) return;
                if (requestId != _activeRequestId) return;
                // Attempt Stream Recovery if the stream is still live server-side
                _activityLabel = 'Reconnecting and recovering stream...';
                notifyListeners();
                
                await Future.delayed(const Duration(milliseconds: 500));
                
                try {
                  await _streamSubscription?.cancel();
                  final recoveryStream = _streamService.resumeStream(chatId: _currentChatId!);
                  _streamSubscription = recoveryStream.listen((chunk) async {
                     if (requestId != _activeRequestId) return;
                     if (chunk.text.isNotEmpty) {
                        fullBuffer.write(chunk.text);
                        revealBuffer.push(chunk.text);
                     }
                     if (chunk.done) {
                        if (revealBuffer.hasPending) {
                          await revealBuffer.drain();
                        } else {
                          revealBuffer.markStreamEnded();
                        }
                        if (requestId != _activeRequestId) return;
                        _cancelActiveReveal = null;
                        _activeRevealBuffer = null;
                        final recovered = fullBuffer.toString();
                        _updateStreamingMessage(
                          (m) => m.copyWith(
                            content: recovered,
                            agentStatuses: activeAgentStatuses.value,
                          ),
                        );
                        _streamingMessageId = null;
                        streamingText.value = '';
                        activeAgentStatuses.value = const [];
                        activeWebSearchStatus.value = null;
                        _isStreaming = false;
                        _isOffline = false;
                        _activityLabel = 'Ready';
                        _updateLatestCode();
                        notifyListeners();
                        if (recovered.trim().isNotEmpty) {
                          HapticService.instance.onReplyCompleted();
                        }
                        if (_userId != null) {
                          loadChats();
                        }
                     }
                  }, onError: (e) {
                     if (requestId != _activeRequestId) return;
                     revealBuffer.cancel();
                     _handleFinalError(partial: revealBuffer.revealedText, prompt: prompt);
                  }, onDone: () {
                     if (requestId != _activeRequestId) return;
                     revealBuffer.cancel();
                     if (_isStreaming) {
                       final partial = revealBuffer.revealedText;
                       if (partial.isNotEmpty) {
                         _updateStreamingMessage(
                           (m) => m.copyWith(
                             content: partial,
                             agentStatuses: activeAgentStatuses.value,
                           ),
                         );
                       }
                       _streamingMessageId = null;
                       streamingText.value = '';
                       activeAgentStatuses.value = const [];
                       activeWebSearchStatus.value = null;
                       _isStreaming = false;
                       _activityLabel = 'Ready';
                       notifyListeners();
                     }
                  });
                  return;
                } catch (e) {
                  // Fallthrough to final error
                }
              }
              _handleFinalError(partial: revealBuffer.revealedText, prompt: prompt);
            },
            onDone: () async {
              // If chunk.done or chunk.error already arrived, let that handler
              // finish draining the word reveal buffer and saving final metadata
              // (never wipe activeAgentStatuses/sources mid-drain!).
              if (requestId != _activeRequestId || handledTerminalEvent) return;
              revealBuffer.cancel();
              _cancelActiveReveal = null;
              _activeRevealBuffer = null;
              _cancelHeartbeat();
              _currentContextStatus = null;
              if (_isStreaming) {
                final doneText = fullBuffer.toString();
                if (doneText.trim().isEmpty && _currentChatId != null) {
                  final synced = await _trySyncCompletedMessageFromServer(
                    _currentChatId!,
                    requestId: requestId,
                  );
                  if (synced) return;
                  if (requestId != _activeRequestId) return;
                }
                if (doneText.trim().isEmpty) {
                  _updateStreamingMessage(
                    (m) => m.copyWith(
                      content: noAiFallbackMessage,
                      isError: true,
                      retryPrompt: prompt,
                      agentStatuses: activeAgentStatuses.value,
                    ),
                  );
                } else {
                  _updateStreamingMessage(
                    (m) => m.copyWith(
                      content: doneText,
                      agentStatuses: activeAgentStatuses.value,
                    ),
                  );
                }
                _streamingMessageId = null;
                streamingText.value = '';
                activeAgentStatuses.value = const [];
                activeWebSearchStatus.value = null;
                _isStreaming = false;
                _activityLabel = 'Ready';
                notifyListeners();
              } else {
                _streamingMessageId = null;
                streamingText.value = '';
                activeAgentStatuses.value = const [];
                activeWebSearchStatus.value = null;
              }
            },
          );
    } catch (e) {
      _cancelHeartbeat();
      _currentContextStatus = null;
      _streamingMessageId = null;
      streamingText.value = '';
      _isOffline = _looksLikeOfflineError(e);
      _errorMessage = 'Failed to send message: $e';
      _isStreaming = false;
      _activityLabel = 'Ready';
      notifyListeners();
    }
  }

  /// Checks the server for an already-saved AI reply after a dropped or
  /// silent stream, without ever resending the prompt automatically.
  Future<bool> _trySyncCompletedMessageFromServer(
    String chatId, {
    required int requestId,
  }) async {
    try {
      final serverMessages = await _apiService.getMessages(chatId);
      if (requestId != _activeRequestId) return false;
      if (serverMessages.isEmpty) return false;
      final latest = serverMessages.last;
      if (latest.role != 'ai' || latest.content.trim().isEmpty) return false;

      // Only accept if the server message is newer than our last completed message
      final existingAiIds = _messages
          .where((m) => m.role == 'ai' && !m.messageId.startsWith('streaming_'))
          .map((m) => m.messageId)
          .toSet();
      if (existingAiIds.contains(latest.messageId)) return false;

      _messages = serverMessages;
      _messagesVersion++;
      _streamingMessageId = null;
      streamingText.value = '';
      activeAgentStatuses.value = const [];
      activeWebSearchStatus.value = null;
      _isStreaming = false;
      _isOffline = false;
      _errorMessage = null;
      _activityLabel = 'Ready';
      final sub = _streamSubscription;
      _streamSubscription = null;
      unawaited(sub?.cancel());
      notifyListeners();
      await _updateLatestCode();
      return true;
    } catch (_) {
      return false;
    }
  }

  void _handleFinalError({String partial = '', String? prompt}) {
    _activeRequestId++;
    _cancelActiveReveal?.call();
    _cancelActiveReveal = null;
    _activeRevealBuffer = null;
    _cancelHeartbeat();
    _currentContextStatus = null;
    stopDocumentAnalysisStages();
    final trimmed = partial.trim();
    final errorText = trimmed.isNotEmpty ? trimmed : noAiFallbackMessage;
    _updateStreamingMessage(
      (m) => m.copyWith(
        content: errorText,
        isError: true,
        retryPrompt: prompt ?? _lastPrompt,
        agentStatuses: activeAgentStatuses.value,
      ),
    );
    _streamingMessageId = null;
    streamingText.value = '';
    activeAgentStatuses.value = const [];
    activeWebSearchStatus.value = null;
    _isStreaming = false;
    _activityLabel = 'Ready';
    notifyListeners();
  }

  /// Interactive stop action: aborts streaming connections immediately while
  /// preserving any partial response already received.
  Future<void> stopGenerating() async {
    if (!_isStreaming) return;

    _activeRequestId++;
    // Cancel timer and discard unshown buffered words (keep only already revealed text).
    final targetIdx = _streamingMessageIndex();
    final partial = (_activeRevealBuffer?.revealedText.isNotEmpty ?? false)
        ? _activeRevealBuffer!.revealedText
        : (streamingText.value.isNotEmpty
            ? streamingText.value
            : (targetIdx != null ? _messages[targetIdx].content : ''));
    _cancelActiveReveal?.call();
    _cancelActiveReveal = null;
    _activeRevealBuffer = null;
    _cancelHeartbeat();
    _currentContextStatus = null;
    stopDocumentAnalysisStages();

    _streamService.cancel();
    _updateStreamingMessage(
      (m) => m.copyWith(content: partial),
      bumpVersion: false,
    );
    _streamingMessageId = null;
    streamingText.value = '';
    _isStreaming = false;
    _activityLabel = 'Ready';
    notifyListeners();

    final sub = _streamSubscription;
    _streamSubscription = null;
    await sub?.cancel();

    if (_currentChatId != null && _userId != null) {
      try {
        await _apiService.stopGeneration(_currentChatId!);
      } catch (e) {
        debugPrint('Failed to send stop signal to backend: $e');
      }
    }
  }

  /// Reset the connection heartbeat watchdog to detect stalled streams
  void _resetHeartbeat() {
    _heartbeatTimer?.cancel();
    if (!_isStreaming) return;
    _heartbeatTimer = Timer(const Duration(seconds: 10), () {
      if (_isStreaming) {
        _isStalled = true;
        notifyListeners();
      }
    });
  }

  /// Cancel and release resources occupied by the connection watchdog
  void _cancelHeartbeat() {
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
    _isStalled = false;
  }

  String _providerDisplayName(String provider) {
    switch (provider) {
      case 'local':
        return 'Local';
      case 'groq':
        return 'Groq';
      case 'openrouter':
        return 'OpenRouter';
      default:
        return 'Gemini';
    }
  }

  // --- File Logic ---
  List<AppFile> _selectedFiles = [];
  bool _isUploading = false;
  List<AppFile> get selectedFiles => _selectedFiles;
  bool get isUploading => _isUploading;

  String? _documentReadingStage;
  String? get documentReadingStage => _documentReadingStage;

  void removeFile(String fileId) {
    _selectedFiles.removeWhere((f) => f.fileId == fileId);
    notifyListeners();
  }

  void clearFiles() {
    _selectedFiles = [];
    notifyListeners();
  }

  Future<void> analyzeProject() async {
    if (_selectedFiles.isEmpty) return;
    final fileList = _selectedFiles.map((f) => f.fileName).join(', ');
    final prompt = 'Please analyze this project: $fileList.';
    setLanguage(_selectedFiles.first.language);
    setMode('explain');
    sendMessage(prompt: prompt);
  }

  void stopDocumentAnalysisStages() {
    _documentReadingStage = null;
    notifyListeners();
  }

  Future<void> uploadFiles(List<PlatformFile> files) async {
    if (files.isEmpty) return;
    _isUploading = true;
    _errorMessage = null;
    notifyListeners();

    for (var file in files) {
      await _uploadSingleFile(file);
    }

    _isUploading = false;
    notifyListeners();
  }

  Future<void> _uploadSingleFile(PlatformFile file) async {
    final tempId = 'temp_${DateTime.now().millisecondsSinceEpoch}_${file.name}';
    final optimisticFile = AppFile(
      fileId: tempId,
      fileName: file.name,
      language: file.extension ?? 'txt',
      size: file.size,
      status: FileUploadStatus.preparing,
      progress: 0.05,
      platformFile: file,
    );

    _selectedFiles.add(optimisticFile);
    notifyListeners();

    await _executeUpload(tempId, file);
  }

  Future<void> _executeUpload(String fileId, PlatformFile file) async {
    int index = _selectedFiles.indexWhere((f) => f.fileId == fileId);
    if (index == -1) return;

    try {
      // 1. Preparing
      _selectedFiles[index] = _selectedFiles[index].copyWith(
        status: FileUploadStatus.preparing,
        progress: 0.1,
      );
      notifyListeners();
      await Future.delayed(const Duration(milliseconds: 300));

      // 2. Encrypting
      if (index >= _selectedFiles.length || _selectedFiles[index].status == FileUploadStatus.paused) return;
      _selectedFiles[index] = _selectedFiles[index].copyWith(
        status: FileUploadStatus.encrypting,
        progress: 0.2,
      );
      notifyListeners();
      await Future.delayed(const Duration(milliseconds: 300));

      // 3. Uploading (Simulating chunked speed transfer indicators)
      if (index >= _selectedFiles.length || _selectedFiles[index].status == FileUploadStatus.paused) return;
      
      double progressVal = 0.2;
      final startTime = DateTime.now();
      
      while (progressVal < 0.8) {
        if (index >= _selectedFiles.length) return;
        if (_selectedFiles[index].status == FileUploadStatus.paused) return;
        
        progressVal += 0.15;
        final elapsed = DateTime.now().difference(startTime).inMilliseconds;
        final speedKb = elapsed > 0 ? (file.size * progressVal) / elapsed : 180.0;
        final remainingBytes = file.size * (1.0 - progressVal);
        final remainingSec = speedKb > 0 ? (remainingBytes / 1024) / speedKb : 2.0;

        _selectedFiles[index] = _selectedFiles[index].copyWith(
          status: FileUploadStatus.uploading,
          progress: progressVal,
          uploadSpeed: '${(speedKb / 10).toStringAsFixed(1)} KB/s',
          timeRemaining: '${remainingSec.toStringAsFixed(0)}s left',
        );
        notifyListeners();
        await Future.delayed(const Duration(milliseconds: 250));
      }

      // 4. Processing
      if (index >= _selectedFiles.length || _selectedFiles[index].status == FileUploadStatus.paused) return;
      _selectedFiles[index] = _selectedFiles[index].copyWith(
        status: FileUploadStatus.uploading,
        progress: 0.85,
        uploadSpeed: '',
        timeRemaining: '',
      );
      notifyListeners();
      await Future.delayed(const Duration(milliseconds: 200));

      // Trigger actual network upload API
      final uploadedList = await _apiService.uploadFiles(
        userId: _userId!,
        files: [file],
      );

      if (uploadedList.isEmpty) {
        throw Exception('Server rejected the attachment file content.');
      }

      // Hand off to the Live WebSocket pipeline status tracking (+ polling fallback)
      if (index >= _selectedFiles.length) return;
      final uploadedId = uploadedList.first.fileId;
      _selectedFiles[index] = _selectedFiles[index].copyWith(
        fileId: uploadedId,
        language: uploadedList.first.language,
        status: FileUploadStatus.validating,
        progress: 0.4,
      );
      notifyListeners();
      unawaited(_pollFileStatus(uploadedId));

    } catch (e) {
      if (index < _selectedFiles.length && index != -1) {
        _selectedFiles[index] = _selectedFiles[index].copyWith(
          status: FileUploadStatus.failed,
          errorMessage: e.toString().replaceAll('Exception: ', ''),
          progress: 0.0,
        );
        notifyListeners();
      }
    }
  }

  /// Fallback poll in case WebSocket misses file_status_updated events.
  Future<void> _pollFileStatus(String fileId) async {
    for (var i = 0; i < 30; i++) {
      await Future.delayed(const Duration(seconds: 1));
      final idx = _selectedFiles.indexWhere((f) => f.fileId == fileId);
      if (idx == -1) return;
      final cur = _selectedFiles[idx];
      if (cur.status == FileUploadStatus.ready ||
          cur.status == FileUploadStatus.failed ||
          cur.status == FileUploadStatus.quarantined) {
        return;
      }
      try {
        final meta = await _apiService.getFileMetadata(fileId);
        final updatedIdx = _selectedFiles.indexWhere((f) => f.fileId == fileId);
        if (updatedIdx == -1) return;
        final done = meta.status == FileUploadStatus.ready ||
            meta.status == FileUploadStatus.failed ||
            meta.status == FileUploadStatus.quarantined;
        _selectedFiles[updatedIdx] = _selectedFiles[updatedIdx].copyWith(
          status: meta.status,
          progress: done
              ? (meta.status == FileUploadStatus.failed ? 0.0 : 1.0)
              : (meta.status == FileUploadStatus.parsing
                  ? 0.9
                  : (meta.status == FileUploadStatus.scanning ? 0.75 : 0.5)),
          errorMessage: meta.errorMessage,
        );
        notifyListeners();
        if (done) return;
      } catch (_) {}
    }
    final idx = _selectedFiles.indexWhere((f) => f.fileId == fileId);
    if (idx != -1 &&
        _selectedFiles[idx].status != FileUploadStatus.ready &&
        _selectedFiles[idx].status != FileUploadStatus.quarantined) {
      _selectedFiles[idx] = _selectedFiles[idx].copyWith(
        status: FileUploadStatus.failed,
        progress: 0.0,
        errorMessage: 'Security scan timed out. Please retry.',
      );
      notifyListeners();
    }
  }

  Future<bool> editUserMessage(
    String messageId,
    String newContent, {
    bool regenerate = true,
  }) async {
    final trimmed = newContent.trim();
    if (trimmed.isEmpty) return false;
    final idx = _messages.indexWhere((m) => m.messageId == messageId);
    if (idx == -1 || _messages[idx].role != 'user') return false;
    final old = _messages[idx];
    if (trimmed == old.content.trim()) return false;

    if (_isStreaming) {
      await stopGenerating();
    } else {
      _activeRequestId++;
    }

    final backup = List<Message>.from(_messages);
    _messages[idx] = old.copyWith(
      content: trimmed,
      edited: true,
      editedAt: DateTime.now(),
    );
    if (idx + 1 < _messages.length) {
      _messages.removeRange(idx + 1, _messages.length);
    }
    _messagesVersion++;
    _errorMessage = null;
    notifyListeners();

    if (_currentChatId != null && !messageId.startsWith('temp_')) {
      try {
        await _apiService.editMessage(_currentChatId!, messageId, trimmed);
      } catch (e) {
        _messages = backup;
        _messagesVersion++;
        _errorMessage = e.toString().replaceFirst('Exception: ', '');
        notifyListeners();
        return false;
      }
    }

    if (regenerate) {
      try {
        final fileIds = old.fileId != null ? [old.fileId!] : null;
        await _streamMessage(
          trimmed,
          '',
          '',
          fileIds: fileIds,
          skipSaveUserMessage: true,
          bypassCache: true,
        );
      } on RateLimitException catch (e) {
        setRateLimitCooldown(e.retryAfter);
      } catch (_) {
        // Keep the edited message and expose Retry via error bubble.
        _isStreaming = false;
        _streamingMessageId = null;
        _messages.add(
          Message(
            messageId: 'err_${DateTime.now().millisecondsSinceEpoch}',
            role: 'ai',
            content: noAiFallbackMessage,
            timestamp: DateTime.now(),
            type: _selectedMode,
            language: _selectedLanguage,
            isError: true,
            retryPrompt: trimmed,
          ),
        );
        _messagesVersion++;
        notifyListeners();
      }
    }
    return true;
  }

  Future<bool> unsendMessage(String messageId) async {
    final idx = _messages.indexWhere((m) => m.messageId == messageId);
    if (idx == -1 || _messages[idx].role != 'user') return false;

    if (_isStreaming) {
      await stopGenerating();
    } else {
      _activeRequestId++;
    }

    final backup = List<Message>.from(_messages);
    _messages.removeRange(idx, _messages.length);
    _messagesVersion++;
    _errorMessage = null;
    notifyListeners();

    if (_currentChatId != null && !messageId.startsWith('temp_')) {
      try {
        await _apiService.deleteMessage(_currentChatId!, messageId);
      } catch (e) {
        _messages = backup;
        _messagesVersion++;
        _errorMessage = e.toString().replaceFirst('Exception: ', '');
        notifyListeners();
        return false;
      }
    }
    return true;
  }

  void pauseUpload(String fileId) {
    int index = _selectedFiles.indexWhere((f) => f.fileId == fileId);
    if (index != -1) {
      _selectedFiles[index] = _selectedFiles[index].copyWith(
        status: FileUploadStatus.paused,
      );
      notifyListeners();
    }
  }

  void resumeUpload(String fileId) {
    int index = _selectedFiles.indexWhere((f) => f.fileId == fileId);
    if (index != -1) {
      _selectedFiles[index] = _selectedFiles[index].copyWith(
        status: FileUploadStatus.uploading,
      );
      notifyListeners();
      _executeUpload(fileId, _selectedFiles[index].platformFile!);
    }
  }

  void retryUpload(String fileId) {
    int index = _selectedFiles.indexWhere((f) => f.fileId == fileId);
    if (index != -1) {
      final file = _selectedFiles[index].platformFile;
      if (file != null) {
        _executeUpload(fileId, file);
      }
    }
  }

  Future<void> analyzeFile(String fileId, {String type = 'summary'}) =>
      _runFileStream(
        messageType: 'file_analysis',
        activity: 'Analyzing file context',
        promptLabel: 'Analyze file $fileId ($type)',
        buildStream: () => _streamService.streamFileAnalysis(
          userId: _userId ?? 'anonymous',
          fileId: fileId,
          chatId: _currentChatId,
          type: type,
          difficulty: _selectedDifficulty,
        ),
      );

  Future<void> debugFile(String fileId, String error) => _runFileStream(
    messageType: 'file_debug',
    activity: 'Debugging file context',
    promptLabel: 'Debug file $fileId',
    buildStream: () => _streamService.streamFileDebug(
      userId: _userId ?? 'anonymous',
      fileId: fileId,
      chatId: _currentChatId,
      error: error,
      difficulty: _selectedDifficulty,
    ),
  );

  Future<void> _runFileStream({
    required String messageType,
    required String activity,
    required String promptLabel,
    required Stream<StreamChunk> Function() buildStream,
  }) async {
    if (_isStreaming) return;
    await _streamSubscription?.cancel();
    _isStreaming = true;
    _activityLabel = activity;
    _lastPrompt = promptLabel;
    final aiMessage = Message.aiStreaming(
      type: messageType,
      language: _selectedLanguage,
      retryPrompt: promptLabel,
    );
    _streamingMessageId = aiMessage.messageId;
    streamingText.value = '';
    _messages.add(aiMessage);
    notifyListeners();

    var fullResponse = '';
    try {
      final isAiReady = _streamService.isConfigured;
      final stream = AiStreamService.guardStream(
        isAiReady ? buildStream() : const Stream<StreamChunk>.empty(),
        onAbort: _streamService.cancel,
        initialTimeout: _aiTimeout,
        isConfigured: isAiReady,
      );
      _streamSubscription = stream.listen(
        (chunk) async {
          if (chunk.error != null) {
            _errorMessage = chunk.error;
            _handleFinalError(partial: fullResponse, prompt: promptLabel);
            final sub = _streamSubscription;
            _streamSubscription = null;
            unawaited(sub?.cancel());
            return;
          }
          if (chunk.done) {
            if (chunk.chatId != null) _currentChatId = chunk.chatId;
            if (fullResponse.trim().isEmpty) {
              _handleFinalError(prompt: promptLabel);
              return;
            }
            _updateStreamingMessage(
              (m) => m.copyWith(
                content: fullResponse,
                messageId: chunk.messageId,
              ),
              bumpVersion: false,
            );
            _streamingMessageId = null;
            streamingText.value = '';
            _isStreaming = false;
            _activityLabel = 'Ready';
            await _updateLatestCode();
            notifyListeners();
            loadChats();
            return;
          }
          fullResponse += chunk.text;
          streamingText.value = fullResponse;
          _updateStreamingMessage(
            (m) => m.copyWith(content: fullResponse),
            bumpVersion: false,
          );
          notifyListeners();
        },
        onError: (_) =>
            _handleFinalError(partial: fullResponse, prompt: promptLabel),
        onDone: () {
          if (_isStreaming) {
            _handleFinalError(partial: fullResponse, prompt: promptLabel);
          }
        },
      );
    } catch (_) {
      _handleFinalError(partial: fullResponse, prompt: promptLabel);
    }
  }

  @override
  void dispose() {
    _activeRequestId++;
    _cancelActiveReveal?.call();
    _cancelActiveReveal = null;
    _activeRevealBuffer = null;
    _streamSubscription?.cancel();
    _streamSubscription = null;
    streamingText.dispose();
    activeAgentStatuses.dispose();
    activeWebSearchStatus.dispose();
    _localExpiryTimer?.cancel();
    _rateLimitTimer?.cancel();
    _bootTimer?.cancel(); // CONCURRENCY FIX: Cleanup on provider destruction
    _heartbeatTimer?.cancel();
    _wsSubscription?.cancel();
    _streamSubscription?.cancel();
    _wsService.dispose();
    _streamService.dispose();
    super.dispose();
  }

  Future<void> _updateLatestCode() async {
    if (_messages.isEmpty) return;

    final lastMessage = _messages.last;
    final content = lastMessage.content;

    // Only proceed if the message actually contains a code block
    if (!content.contains('```')) {
      return;
    }

    final String msgId = lastMessage.messageId;

    final cacheKey = '${msgId}_${content.length}';
    if (_codeCache.containsKey(cacheKey)) {
      final cachedBlocks = _codeCache[cacheKey]!;
      if (cachedBlocks.isNotEmpty) {
        _latestLanguage = cachedBlocks.last['language'] ?? 'python';
        _latestCode = cachedBlocks.last['code'] ?? '';
      }
      return;
    }

    // MEMORY FIX: Keep cache size reasonable
    if (_codeCache.length > 20) {
      _codeCache.remove(_codeCache.keys.first);
    }

    // Plain inline regex (compute() does not spawn isolates on Flutter Web)
    final List<Map<String, String>> blocks = _parseCodeBlocks(content);
    _codeCache[cacheKey] = blocks;

    if (blocks.isNotEmpty) {
      _latestLanguage = blocks.last['language'] ?? 'python';
      _latestCode = blocks.last['code'] ?? '';
    }

    notifyListeners();
  }
}
