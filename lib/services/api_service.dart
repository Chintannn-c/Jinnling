import 'dart:async';
import 'package:flutter/foundation.dart';
import 'dart:convert';
import 'package:http/http.dart' as http;
import '../config/api_config.dart';
import '../models/chat.dart';
import '../models/message.dart';
import '../models/app_file.dart';
import 'package:file_picker/file_picker.dart';
import 'stream_service.dart';

class AiUnavailableException implements Exception {
  final String message;
  AiUnavailableException([this.message = AiStreamService.fallbackMessage]);
  @override
  String toString() => message;
}

class SessionExpiredException implements Exception {
  final String message;
  SessionExpiredException(this.message);
  @override
  String toString() => message;
}

class RateLimitException implements Exception {
  final String message;
  final int retryAfter;
  RateLimitException(this.message, this.retryAfter);
  @override
  String toString() => message;
}

class InterceptingClient extends http.BaseClient {
  final http.Client _inner = http.Client();

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final response = await _inner.send(request);
    if (response.statusCode == 401 || response.statusCode == 403) {
      throw SessionExpiredException('Session expired (${response.statusCode})');
    }
    if (response.statusCode == 429) {
      final retryAfterStr = response.headers['retry-after'] ?? response.headers['Retry-After'] ?? '60';
      final retryAfter = int.tryParse(retryAfterStr) ?? 60;
      throw RateLimitException('Rate limit reached. Please wait before generating again.', retryAfter);
    }
    return response;
  }

  @override
  void close() {
    _inner.close();
  }
}

/// HTTP API service for non-streaming requests.
class ApiService {
  final http.Client _client;
  final http.Client Function()? _aiClientFactory;
  final String? _baseUrlOverride;
  final Duration _aiTimeout;
  final bool _enabled;

  ApiService({
    http.Client? client,
    String? baseUrl,
    Duration aiTimeout = AiStreamService.defaultInitialTimeout,
    bool enabled = true,
  }) : _client = client ?? InterceptingClient(),
       _aiClientFactory = client == null ? http.Client.new : null,
       _baseUrlOverride = baseUrl,
       _aiTimeout = aiTimeout,
       _enabled = enabled;

  String? _token;

  void setToken(String? token) {
    _token = token;
  }

  String get _baseUrl => _baseUrlOverride ?? ApiConfig.baseUrl;

  Uri _uri(String path, [Map<String, String>? queryParams]) {
    return Uri.parse('$_baseUrl$path').replace(queryParameters: queryParams);
  }

  Map<String, String> get _headers {
    final headers = {
      'Content-Type': 'application/json',
      'Accept': 'application/json',
      'Bypass-Tunnel-Reminder': 'true', 
      'ngrok-skip-browser-warning': 'true', // Added for Ngrok
      'X-Platform': kIsWeb ? 'Web' : (defaultTargetPlatform == TargetPlatform.iOS ? 'iOS' : (defaultTargetPlatform == TargetPlatform.android ? 'Android' : 'Desktop')),
      'X-Device-Name': kIsWeb ? 'Browser' : (defaultTargetPlatform == TargetPlatform.macOS ? 'macOS Desktop' : (defaultTargetPlatform == TargetPlatform.windows ? 'Windows Desktop' : (defaultTargetPlatform == TargetPlatform.linux ? 'Linux Desktop' : 'Native Client'))),
    };
    if (_token != null) {
      headers['Authorization'] = 'Bearer $_token';
    }
    return headers;
  }

  /// Health check
  Future<bool> healthCheck() async {
    try {
      final response = await _client.get(_uri(ApiConfig.health));
      return response.statusCode == 200;
    } catch (e) {
      return false;
    }
  }

  Future<Map<String, dynamic>> _postAiJson(
    String path,
    Map<String, dynamic> body, {
    String? provider,
  }) async {
    if (!AiStreamService.isEndpointConfigured(
      _baseUrl,
      provider: provider,
      enabled: _enabled,
    )) {
      throw AiUnavailableException();
    }

    final perCallClient = _aiClientFactory?.call();
    final activeClient = perCallClient ?? _client;
    try {
      final response = await activeClient
          .post(
            _uri(path),
            headers: _headers,
            body: jsonEncode(body),
          )
          .timeout(
            _aiTimeout,
            onTimeout: () {
              perCallClient?.close();
              throw AiUnavailableException();
            },
          );

      if (response.statusCode == 401 || response.statusCode == 403) {
        throw SessionExpiredException('Session expired (${response.statusCode})');
      }
      if (response.statusCode != 200 || response.body.trim().isEmpty) {
        throw AiUnavailableException();
      }
      final decoded = jsonDecode(response.body);
      if (decoded is! Map<String, dynamic> || decoded.isEmpty) {
        throw AiUnavailableException();
      }
      return decoded;
    } on SessionExpiredException {
      rethrow;
    } on AiUnavailableException {
      rethrow;
    } catch (_) {
      throw AiUnavailableException();
    } finally {
      perCallClient?.close();
    }
  }

  /// Generate code (non-streaming)
  Future<Map<String, dynamic>> generateCode({
    required String userId,
    required String prompt,
    required String language,
    String? chatId,
    List<String>? fileIds,
    bool planMode = false,
    bool deepMode = false,
  }) {
    return _postAiJson(ApiConfig.generate, {
      'user_id': userId,
      'chat_id': chatId,
      'prompt': prompt,
      'language': language,
      'plan_mode': planMode,
      'deep_mode': deepMode,
      if (fileIds != null && fileIds.isNotEmpty) 'file_ids': fileIds,
    });
  }

  /// Debug code (non-streaming)
  Future<Map<String, dynamic>> debugCode({
    required String userId,
    required String code,
    required String error,
    required String language,
    String? chatId,
    bool planMode = false,
    bool deepMode = false,
  }) {
    return _postAiJson(ApiConfig.debug, {
      'user_id': userId,
      'chat_id': chatId,
      'code': code,
      'error': error,
      'language': language,
      'plan_mode': planMode,
      'deep_mode': deepMode,
    });
  }

  /// Explain code (non-streaming)
  Future<Map<String, dynamic>> explainCode({
    required String userId,
    required String code,
    required String language,
    String? chatId,
    bool planMode = false,
    bool deepMode = false,
  }) {
    return _postAiJson(ApiConfig.explain, {
      'user_id': userId,
      'chat_id': chatId,
      'code': code,
      'language': language,
      'plan_mode': planMode,
      'deep_mode': deepMode,
    });
  }

  /// Parallel AI Orchestration (Queries multiple models simultaneously)
  Future<Map<String, dynamic>> orchestrate({
    required String userId,
    required String prompt,
    String? language,
    String? chatId,
    String provider = 'gemini',
    String? modelName,
    List<String>? fileIds,
    bool planMode = false,
    bool deepMode = true,
  }) {
    return _postAiJson(
      ApiConfig.orchestrate,
      {
        'user_id': userId,
        'chat_id': chatId,
        'prompt': prompt,
        'language': language ?? 'python',
        'provider': provider,
        'model_name': modelName,
        'plan_mode': planMode,
        'deep_mode': deepMode,
        if (fileIds != null && fileIds.isNotEmpty) 'file_ids': fileIds,
      },
      provider: provider,
    );
  }

  /// Get user's chat list (paginated)
  Future<List<Chat>> getChats(
    String userId, {
    int page = 1,
    int limit = 20,
  }) async {
    final response = await _client.get(
      _uri(ApiConfig.chats(userId), {'page': '$page', 'limit': '$limit'}),
      headers: _headers,
    );

    if (response.statusCode != 200) {
      throw Exception('Failed to load chats: ${response.body}');
    }

    final data = jsonDecode(response.body);
    return (data['chats'] as List).map((c) => Chat.fromJson(c)).toList();
  }

  /// Get messages for a chat (paginated)
  Future<List<Message>> getMessages(
    String chatId, {
    int page = 1,
    int limit = 50,
  }) async {
    final response = await _client
        .get(
          _uri(ApiConfig.messages(chatId), {'page': '$page', 'limit': '$limit'}),
          headers: _headers,
        )
        .timeout(const Duration(seconds: 15));

    if (response.statusCode != 200) {
      throw Exception('Failed to load messages: ${response.body}');
    }

    final data = jsonDecode(response.body);
    return (data['messages'] as List).map((m) => Message.fromJson(m)).toList();
  }

  /// Upload multiple files
  Future<List<AppFile>> uploadFiles({
    required String userId,
    required List<PlatformFile> files,
  }) async {
    var request = http.MultipartRequest('POST', _uri(ApiConfig.upload));

    // ADDED: Set headers for authentication and proxy bypass
    request.headers.addAll({
      if (_token != null) 'Authorization': 'Bearer $_token',
      'Accept': 'application/json',
      'Bypass-Tunnel-Reminder': 'true',
      'ngrok-skip-browser-warning': 'true',
    });

    request.fields['user_id'] = userId;

    for (var file in files) {
      if (kIsWeb) {
        // FIX: On Web, we MUST use bytes as path is null
        if (file.bytes != null) {
          request.files.add(http.MultipartFile.fromBytes(
            'files',
            file.bytes!,
            filename: file.name,
          ));
        }
      } else {
        // On Native, path is generally preferred
        if (file.path != null) {
          request.files.add(await http.MultipartFile.fromPath('files', file.path!));
        } else if (file.bytes != null) {
          request.files.add(http.MultipartFile.fromBytes(
            'files',
            file.bytes!,
            filename: file.name,
          ));
        }
      }
    }

    if (request.files.isEmpty) {
      throw Exception('No valid files to upload');
    }

    var streamedResponse = await request.send();
    var response = await http.Response.fromStream(streamedResponse);

    if (response.statusCode != 200) {
      throw Exception('Upload failed: ${response.body}');
    }

    final data = jsonDecode(response.body) as List;
    return data.map((f) => AppFile.fromJson(f)).toList();
  }

  /// Analyze a file
  Future<Map<String, dynamic>> analyzeFile({
    required String userId,
    required String fileId,
    String? chatId,
    String type = 'summary',
    String difficulty = 'beginner',
    String provider = 'gemini',
    String? modelName,
  }) async {
    final response = await _client.post(
      _uri(ApiConfig.analyzeFile, chatId != null ? {'chat_id': chatId} : null),
      headers: _headers,
      body: jsonEncode({
        'file_id': fileId,
        'analysis_type': type,
        'difficulty': difficulty,
        'provider': provider,
        'model_name': modelName,
      }),
    );

    if (response.statusCode != 200) {
      throw Exception('Analysis failed: ${response.body}');
    }
    return jsonDecode(response.body);
  }

  /// Debug a file
  Future<Map<String, dynamic>> debugFile({
    required String userId,
    required String fileId,
    required String error,
    String? chatId,
    String difficulty = 'beginner',
    String provider = 'gemini',
    String? modelName,
  }) async {
    final response = await _client.post(
      _uri(ApiConfig.debugFile, chatId != null ? {'chat_id': chatId} : null),
      headers: _headers,
      body: jsonEncode({
        'file_id': fileId,
        'error': error,
        'difficulty': difficulty,
        'provider': provider,
        'model_name': modelName,
      }),
    );

    if (response.statusCode != 200) {
      throw Exception('File debug failed: ${response.body}');
    }
    return jsonDecode(response.body);
  }

  /// Get list of uploaded files for a user
  Future<List<AppFile>> getUserFiles(String userId) async {
    final response = await _client.get(
      _uri(ApiConfig.userFiles(userId)),
      headers: _headers,
    );

    if (response.statusCode != 200) {
      throw Exception('Failed to load user files: ${response.body}');
    }

    final data = jsonDecode(response.body) as List;
    return data.map((f) => AppFile.fromJson(f)).toList();
  }

  /// Generate a patch
  Future<Map<String, dynamic>> generatePatch(String fileId, String issue) async {
    final response = await _client.post(
      _uri(ApiConfig.patch),
      headers: _headers,
      body: jsonEncode({'file_id': fileId, 'issue': issue}),
    );

    if (response.statusCode != 200) {
      throw Exception('Patch generation failed: ${response.body}');
    }
    return jsonDecode(response.body);
  }

  /// Create a new chat
  Future<String> createChat(String userId, String title) async {
    final response = await _client.post(
      _uri(ApiConfig.chats(userId)),
      headers: { ..._headers, 'Bypass-Tunnel-Reminder': 'true' },
      body: jsonEncode({'title': title}),
    );

    if (response.statusCode != 200) {
      throw Exception('Failed to create chat: ${response.body}');
    }

    final data = jsonDecode(response.body);
    return data['chat_id'];
  }

  /// Save a message to a chat
  Future<String> saveMessage({
    required String chatId,
    required String role,
    required String content,
    String? type,
    String? language,
    String? fileId,
    bool? isImage,
  }) async {
    final response = await _client.post(
      _uri(ApiConfig.messages(chatId)),
      headers: _headers,
      body: jsonEncode({
        'role': role,
        'content': content,
        'type': type ?? 'generate',
        'language': language ?? 'text',
        'file_id': fileId,
        'is_image': isImage ?? false,
      }),
    );

    if (response.statusCode != 200) {
      throw Exception('Failed to save message: ${response.body}');
    }

    final data = jsonDecode(response.body);
    return data['message_id'];
  }

  /// Delete a chat session
  Future<bool> deleteChat(String chatId) async {
    final response = await _client.delete(
      _uri(ApiConfig.chat(chatId)),
      headers: _headers,
    );

    if (response.statusCode != 200) {
      throw Exception('Failed to delete chat: ${response.body}');
    }

    return true;
  }

  /// Terminate active AI generation for a chat session (memory leak prevention & cross-device sync).
  Future<Map<String, dynamic>> stopGeneration(String chatId) async {
    final response = await _client.post(
      _uri('/api/chat/stop'),
      headers: _headers,
      body: jsonEncode({'chat_id': chatId}),
    );

    if (response.statusCode != 200) {
      throw Exception('Failed to stop generation: ${response.body}');
    }
    return jsonDecode(response.body);
  }

  /// Get metadata for a specific file
  Future<AppFile> getFileMetadata(String fileId) async {
    final response = await _client.get(
      _uri('/api/file-metadata/$fileId'),
      headers: _headers,
    );

    if (response.statusCode != 200) {
      throw Exception('Failed to load file metadata: ${response.body}');
    }

    return AppFile.fromJson(jsonDecode(response.body));
  }

  /// Download the raw string contents of an uploaded file (or extracted doc text when preview=true).
  Future<String> downloadFileContent(String fileId, {bool preview = false}) async {
    final path = preview ? '/api/file/$fileId?preview=true' : '/api/file/$fileId';
    final response = await _client.get(
      _uri(path),
      headers: _headers,
    );

    if (response.statusCode != 200) {
      throw Exception('Failed to download file content: ${response.body}');
    }

    return response.body;
  }

  /// Search workspace semantically via ChromaDB
  Future<List<Map<String, dynamic>>> searchWorkspace(String query, {int limit = 10}) async {
    final response = await _client.post(
      _uri(ApiConfig.search),
      headers: _headers,
      body: jsonEncode({'query': query, 'limit': limit}),
    );

    if (response.statusCode != 200) {
      throw Exception('Search failed: ${response.body}');
    }

    final data = jsonDecode(response.body);
    return List<Map<String, dynamic>>.from(data['results'] ?? []);
  }

  /// Critique code via Dual-Pass AI review endpoint
  Future<Map<String, dynamic>> critiqueCode(String code, String language) async {
    final response = await _client.post(
      _uri(ApiConfig.critic),
      headers: _headers,
      body: jsonEncode({'code': code, 'language': language}),
    );

    if (response.statusCode != 200) {
      throw Exception('Critique failed: ${response.body}');
    }

    return jsonDecode(response.body);
  }

  /// Edit a user message in a chat (truncates reply + later messages atomically on server)
  Future<Map<String, dynamic>> editMessage(String chatId, String messageId, String content) async {
    final response = await _client.patch(
      _uri('/api/chats/$chatId/messages/$messageId'),
      headers: _headers,
      body: jsonEncode({'content': content}),
    );
    if (response.statusCode != 200) {
      throw Exception('Failed to edit message: ${response.body}');
    }
    return jsonDecode(response.body) as Map<String, dynamic>;
  }

  /// Unsend (soft-delete) a user message, its reply, and every later message
  Future<Map<String, dynamic>> deleteMessage(String chatId, String messageId) async {
    final response = await _client.delete(
      _uri('/api/chats/$chatId/messages/$messageId'),
      headers: _headers,
    );
    if (response.statusCode != 200) {
      throw Exception('Failed to unsend message: ${response.body}');
    }
    return jsonDecode(response.body) as Map<String, dynamic>;
  }

  /// Persist thumbs up/down feedback (-1, 0, 1) for a message (best-effort)
  Future<void> saveMessageFeedback(String chatId, String messageId, int feedback) async {
    try {
      await _client.post(
        _uri('/api/chats/$chatId/messages/$messageId/feedback'),
        headers: _headers,
        body: jsonEncode({'feedback': feedback}),
      );
    } catch (_) {}
  }

  /// Assign or clear a folder on a chat
  Future<Map<String, dynamic>> setChatFolder(String chatId, String? folder) async {
    final response = await _client.patch(
      _uri('/api/chats/$chatId/folder'),
      headers: _headers,
      body: jsonEncode({'folder': folder}),
    );
    if (response.statusCode != 200) {
      throw Exception('Failed to update folder: ${response.body}');
    }
    return jsonDecode(response.body) as Map<String, dynamic>;
  }

  /// Search the web via Tavily (server-side API key)
  Future<List<Map<String, dynamic>>> webSearch(String query, {int maxResults = 5}) async {
    final response = await _client.post(
      _uri(ApiConfig.webSearch),
      headers: _headers,
      body: jsonEncode({'query': query, 'max_results': maxResults}),
    );
    if (response.statusCode != 200) {
      throw Exception(_parseErrorDetail(response.body, 'Web search failed'));
    }
    final data = jsonDecode(response.body) as Map<String, dynamic>;
    return List<Map<String, dynamic>>.from(data['results'] ?? []);
  }

  /// Transcribe recorded audio via Groq Whisper (works on both web & Android)
  Future<String> transcribeAudio(
    Uint8List bytes, {
    String filename = 'audio.webm',
    String? language,
  }) async {
    final request = http.MultipartRequest('POST', _uri(ApiConfig.voiceTranscribe));
    request.headers.addAll({
      if (_token != null) 'Authorization': 'Bearer $_token',
      'Bypass-Tunnel-Reminder': 'true',
      'ngrok-skip-browser-warning': 'true',
    });
    if (language != null && language.trim().isNotEmpty) {
      request.fields['language'] = language.trim();
    }
    request.files.add(http.MultipartFile.fromBytes('file', bytes, filename: filename));
    final streamed = await _client.send(request);
    final response = await http.Response.fromStream(streamed);
    if (response.statusCode != 200) {
      throw Exception(_parseErrorDetail(response.body, 'Voice transcription failed'));
    }
    final data = jsonDecode(response.body) as Map<String, dynamic>;
    return (data['text'] ?? '').toString().trim();
  }

  /// Create a support ticket for human handoff
  Future<Map<String, dynamic>> createSupportTicket({
    required String subject,
    required String description,
    String category = 'general',
    String priority = 'normal',
    String? chatId,
  }) async {
    final response = await _client.post(
      _uri(ApiConfig.supportTickets),
      headers: _headers,
      body: jsonEncode({
        'subject': subject,
        'description': description,
        'category': category,
        'priority': priority,
        if (chatId != null && chatId.isNotEmpty) 'chat_id': chatId,
      }),
    );
    if (response.statusCode != 201 && response.statusCode != 200) {
      throw Exception(_parseErrorDetail(response.body, 'Could not create ticket'));
    }
    return jsonDecode(response.body) as Map<String, dynamic>;
  }

  /// List caller's support tickets or the staff queue
  Future<Map<String, dynamic>> fetchSupportTickets({
    String scope = 'mine',
    String? status,
    int limit = 20,
    int skip = 0,
  }) async {
    final params = <String, String>{
      'scope': scope,
      'limit': limit.toString(),
      'skip': skip.toString(),
      if (status != null && status.isNotEmpty) 'status': status,
    };
    final response = await _client.get(
      _uri(ApiConfig.supportTickets, params),
      headers: _headers,
    );
    if (response.statusCode != 200) {
      throw Exception(_parseErrorDetail(response.body, 'Could not load tickets'));
    }
    return jsonDecode(response.body) as Map<String, dynamic>;
  }

  /// Append a reply to a support ticket
  Future<Map<String, dynamic>> replySupportTicket(String ticketId, String body) async {
    final response = await _client.post(
      _uri('${ApiConfig.supportTickets}/$ticketId/messages'),
      headers: _headers,
      body: jsonEncode({'body': body}),
    );
    if (response.statusCode != 200) {
      throw Exception(_parseErrorDetail(response.body, 'Could not send reply'));
    }
    return jsonDecode(response.body) as Map<String, dynamic>;
  }

  /// Update support ticket status
  Future<Map<String, dynamic>> updateSupportTicketStatus(String ticketId, String status) async {
    final response = await _client.patch(
      _uri('${ApiConfig.supportTickets}/$ticketId/status'),
      headers: _headers,
      body: jsonEncode({'status': status}),
    );
    if (response.statusCode != 200) {
      throw Exception(_parseErrorDetail(response.body, 'Could not update status'));
    }
    return jsonDecode(response.body) as Map<String, dynamic>;
  }

  /// Fork a conversation up to [fromMessageId] into an independent branch chat.
  Future<Map<String, dynamic>> branchChat(
    String chatId,
    String fromMessageId, {
    String? title,
  }) async {
    final response = await _client.post(
      _uri('/api/chat/$chatId/branch'),
      headers: _headers,
      body: jsonEncode({
        'from_message_id': fromMessageId,
        if (title != null && title.trim().isNotEmpty) 'title': title.trim(),
      }),
    );
    if (response.statusCode != 200) {
      throw Exception(_parseErrorDetail(response.body, 'Failed to branch conversation'));
    }
    return jsonDecode(response.body) as Map<String, dynamic>;
  }

  /// List reusable RAG knowledge collections for the signed-in user.
  Future<List<Map<String, dynamic>>> listCollections() async {
    final response = await _client.get(
      _uri('/api/collections'),
      headers: _headers,
    );
    if (response.statusCode != 200) {
      throw Exception(_parseErrorDetail(response.body, 'Failed to load collections'));
    }
    final data = jsonDecode(response.body) as Map<String, dynamic>;
    return List<Map<String, dynamic>>.from(data['collections'] ?? const []);
  }

  /// Create a reusable RAG knowledge collection.
  Future<Map<String, dynamic>> createCollection(String name, List<String> fileIds) async {
    final response = await _client.post(
      _uri('/api/collections'),
      headers: _headers,
      body: jsonEncode({'name': name.trim(), 'file_ids': fileIds}),
    );
    if (response.statusCode != 200) {
      throw Exception(_parseErrorDetail(response.body, 'Failed to create collection'));
    }
    final data = jsonDecode(response.body) as Map<String, dynamic>;
    return Map<String, dynamic>.from(data['collection'] ?? const {});
  }

  /// Resolve a pending human-in-the-loop approval request (pre-write diff gate).
  Future<bool> resolveApproval(String requestId, bool approved) async {
    final response = await _client.post(
      _uri('/api/orchestration/approvals/$requestId?approved=$approved'),
      headers: _headers,
    );
    return response.statusCode == 200;
  }

  String _parseErrorDetail(String rawBody, String fallback) {
    try {
      final decoded = jsonDecode(rawBody);
      if (decoded is Map && decoded['detail'] is String) {
        return decoded['detail'] as String;
      }
    } catch (_) {}
    return fallback;
  }

  void dispose() {
    _client.close();
  }
}
