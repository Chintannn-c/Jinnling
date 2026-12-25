import 'dart:async';
import 'dart:convert';
import 'dart:ui' show VoidCallback;
import 'package:http/http.dart' as http;
import '../config/api_config.dart';
import '../models/stream_chunk.dart';

/// Abstract streaming interface so real SSE backends and mock/offline streams
/// can be swapped without changing UI or provider logic.
abstract class AiStreamService {
  static const String fallbackMessage =
      "AI can't generate answer, please try later";
  static const Duration defaultInitialTimeout = Duration(seconds: 10);

  /// Validates whether an AI endpoint base URL and provider are configured.
  static bool isEndpointConfigured(
    String baseUrl, {
    String? provider,
    bool enabled = true,
  }) {
    if (!enabled) return false;
    final trimmed = baseUrl.trim();
    if (trimmed.isEmpty) return false;
    final uri = Uri.tryParse(trimmed);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) return false;
    if (provider != null && provider.trim().isEmpty) return false;
    return true;
  }

  /// Wraps any [source] AI stream with:
  /// - Immediate [fallbackMessage] emission when [isConfigured] is false.
  /// - Strict [initialTimeout] (default 10s) for Time-to-First-Token (TTFT).
  /// - Optional [idleTimeout] after the first chunk arrives.
  /// - Active cancellation via `sub.cancel()` and [onAbort] on expiry.
  /// - [fallbackMessage] emission when a stream errors or completes empty.
  static Stream<StreamChunk> guardStream(
    Stream<StreamChunk> source, {
    VoidCallback? onAbort,
    Duration initialTimeout = defaultInitialTimeout,
    Duration? idleTimeout,
    bool isConfigured = true,
  }) {
    if (!isConfigured) {
      return Stream<StreamChunk>.value(StreamChunk.error(fallbackMessage));
    }

    late final StreamController<StreamChunk> controller;
    StreamSubscription<StreamChunk>? sub;
    Timer? ttftTimer;
    Timer? idleTimer;
    var receivedContent = false;
    var finished = false;

    void cancelTimers() {
      ttftTimer?.cancel();
      ttftTimer = null;
      idleTimer?.cancel();
      idleTimer = null;
    }

    void closeCleanly() {
      if (!controller.isClosed) {
        controller.close();
      }
    }

    void abortWithFallback() {
      if (finished) return;
      finished = true;
      cancelTimers();
      final activeSub = sub;
      sub = null;
      if (activeSub != null) {
        unawaited(activeSub.cancel());
      }
      onAbort?.call();
      if (!controller.isClosed) {
        controller.add(StreamChunk.error(fallbackMessage));
      }
      closeCleanly();
    }

    void armIdleTimer() {
      if (idleTimeout == null) return;
      idleTimer?.cancel();
      idleTimer = Timer(idleTimeout, abortWithFallback);
    }

    controller = StreamController<StreamChunk>(
      onListen: () {
        ttftTimer = Timer(initialTimeout, abortWithFallback);

        sub = source.listen(
          (chunk) {
            if (finished) return;

            if (chunk.error != null) {
              finished = true;
              cancelTimers();
              controller.add(chunk);
              closeCleanly();
              return;
            }

            if (chunk.text.isNotEmpty) {
              if (!receivedContent) {
                receivedContent = true;
                ttftTimer?.cancel();
                ttftTimer = null;
              }
              armIdleTimer();
              controller.add(chunk);
              return;
            }

            if (chunk.done) {
              finished = true;
              cancelTimers();
              if (!receivedContent) {
                controller.add(StreamChunk.error(fallbackMessage));
              } else {
                controller.add(chunk);
              }
              closeCleanly();
              return;
            }

            // Liveness / progress event (agent_status, web_search, ping, status):
            // reset silence timers so long-running Deep roles are never aborted.
            final isProgressEvent = chunk.eventType == 'agent_status' ||
                chunk.eventType == 'web_search' ||
                chunk.eventType == 'ping' ||
                (chunk.status != null && chunk.status!.isNotEmpty);
            if (isProgressEvent) {
              if (!receivedContent) {
                ttftTimer?.cancel();
                ttftTimer = Timer(idleTimeout ?? const Duration(seconds: 60), abortWithFallback);
              } else {
                armIdleTimer();
              }
            } else if (receivedContent) {
              armIdleTimer();
            }
            controller.add(chunk);
          },
          onError: (Object error, StackTrace stackTrace) {
            if (finished) return;
            finished = true;
            cancelTimers();
            onAbort?.call();
            if (!controller.isClosed) {
              controller.addError(error, stackTrace);
            }
            closeCleanly();
          },
          onDone: () {
            if (finished) return;
            finished = true;
            cancelTimers();
            if (!receivedContent && !controller.isClosed) {
              controller.add(StreamChunk.error(fallbackMessage));
            }
            closeCleanly();
          },
        );
      },
      onCancel: () {
        finished = true;
        cancelTimers();
        final activeSub = sub;
        sub = null;
        if (activeSub != null) {
          unawaited(activeSub.cancel());
        }
        onAbort?.call();
      },
    );

    return controller.stream;
  }

  /// Whether this stream service has a valid configuration ready to dispatch requests.
  bool get isConfigured => true;

  void setToken(String? token);

  Stream<StreamChunk> streamResponse({
    required String userId,
    required String type,
    required String language,
    String prompt = '',
    String code = '',
    String error = '',
    String? chatId,
    String difficulty = 'beginner',
    String provider = 'gemini',
    String? modelName,
    List<String>? fileIds,
    double? temperature,
    int? maxTokens,
    Map<String, String>? customApiKeys,
    bool planMode = false,
    bool deepMode = false,
    bool webSearch = false,
    String? requestId,
    bool skipSaveUserMessage = false,
    bool bypassCache = false,
  });

  Stream<StreamChunk> resumeStream({required String chatId});

  Stream<StreamChunk> streamFileAnalysis({
    required String userId,
    required String fileId,
    String type = 'summary',
    String? chatId,
    String difficulty = 'beginner',
  });

  Stream<StreamChunk> streamFileDebug({
    required String userId,
    required String fileId,
    required String error,
    String? chatId,
    String difficulty = 'beginner',
  });

  void cancel();

  void dispose();
}

/// SSE streaming service for real-time AI responses.
class StreamService implements AiStreamService {
  final String? _baseUrlOverride;
  final http.Client Function() _clientFactory;
  final Duration _initialTimeout;
  final Duration? _idleTimeout;
  final bool _enabled;

  http.Client? _client;
  String? _token;

  StreamService({
    String? baseUrl,
    http.Client Function()? clientFactory,
    Duration initialTimeout = AiStreamService.defaultInitialTimeout,
    Duration? idleTimeout = const Duration(seconds: 60),
    bool enabled = true,
  }) : _baseUrlOverride = baseUrl,
       _clientFactory = clientFactory ?? http.Client.new,
       _initialTimeout = initialTimeout,
       _idleTimeout = idleTimeout,
       _enabled = enabled;

  String get _baseUrl => _baseUrlOverride ?? ApiConfig.baseUrl;

  @override
  bool get isConfigured =>
      AiStreamService.isEndpointConfigured(_baseUrl, enabled: _enabled);

  @override
  void setToken(String? token) {
    _token = token;
  }

  Stream<StreamChunk> _openStream({
    required String path,
    Map<String, dynamic>? body,
    String? provider,
  }) {
    final configured = AiStreamService.isEndpointConfigured(
      _baseUrl,
      provider: provider,
      enabled: _enabled,
    );
    if (!configured) {
      return Stream<StreamChunk>.value(
        StreamChunk.error(AiStreamService.fallbackMessage),
      );
    }

    return AiStreamService.guardStream(
      _rawSseStream(path: path, body: body),
      onAbort: cancel,
      initialTimeout: _initialTimeout,
      idleTimeout: _idleTimeout,
    );
  }

  Stream<StreamChunk> _rawSseStream({
    required String path,
    Map<String, dynamic>? body,
  }) async* {
    cancel();
    final client = _clientFactory();
    _client = client;

    try {
      final uri = path.startsWith('http://') || path.startsWith('https://')
          ? Uri.parse(path)
          : Uri.parse('$_baseUrl$path');
      final method = body != null ? 'POST' : 'GET';
      final request = http.Request(method, uri);
      final headers = <String, String>{
        'Accept': 'text/event-stream',
        'Cache-Control': 'no-cache',
        if (body != null) ...{
          'Content-Type': 'application/json',
          'Bypass-Tunnel-Reminder': 'true',
          'ngrok-skip-browser-warning': 'true',
        },
        if (_token != null) 'Authorization': 'Bearer $_token',
      };
      request.headers.addAll(headers);
      if (body != null) {
        request.body = jsonEncode(body);
      }

      final response = await client.send(request);

      if (response.statusCode == 401) {
        yield StreamChunk.error('Server error: 401');
        return;
      }

      if (response.statusCode == 403) {
        try {
          final bodyStr = await response.stream.bytesToString();
          final json = jsonDecode(bodyStr) as Map<String, dynamic>;
          if (json['locked'] == true) {
            yield StreamChunk(
              text: '',
              done: true,
              error: json['error']?.toString() ?? 'Upgrade required for this model.',
              modelUnavailable: true,
              agentStatus: json['agent_status'] is Map
                  ? Map<String, dynamic>.from(json['agent_status'] as Map)
                  : null,
            );
            return;
          }
        } catch (_) {}
        yield StreamChunk.error('Server error: 403');
        return;
      }

      if (response.statusCode == 429) {
        try {
          final bodyStr = await response.stream.bytesToString();
          final decoded = jsonDecode(bodyStr);
          if (decoded is Map<String, dynamic> &&
              (decoded['limit_reached'] == true ||
                  decoded['deep_unavailable'] == true ||
                  decoded['error'] != null)) {
            yield StreamChunk(
              text: '',
              done: true,
              error: decoded['error']?.toString() ?? 'Limit reached',
              limitReached: decoded['limit_reached'] == true ||
                  decoded['deep_unavailable'] != true,
              deepUnavailable: decoded['deep_unavailable'] == true,
              nextRefreshAt: decoded['next_refresh_at']?.toString(),
              agentStatus: decoded['agent_status'] is Map
                  ? Map<String, dynamic>.from(decoded['agent_status'] as Map)
                  : null,
            );
            return;
          }
        } catch (_) {}
        yield StreamChunk.error(AiStreamService.fallbackMessage);
        return;
      }

      if (response.statusCode != 200) {
        String? detail;
        try {
          final bodyStr = await response.stream.bytesToString();
          if (bodyStr.trim().isNotEmpty) {
            final decoded = jsonDecode(bodyStr);
            if (decoded is Map) {
              final raw = decoded['detail'] ?? decoded['error'];
              if (raw is String && raw.trim().isNotEmpty) {
                detail = raw.trim();
              }
            }
          }
        } catch (_) {}
        yield StreamChunk.error(detail ?? AiStreamService.fallbackMessage);
        return;
      }

      var buffer = '';
      var hasEmittedToken = false;
      final stream = response.stream.transform(utf8.decoder);

      await for (final chunkStr in stream) {
        buffer += chunkStr;
        final lines = buffer.split(RegExp(r'\r?\n'));
        buffer = lines.removeLast();

        for (final line in lines) {
          final trimmedLine = line.trim();
          if (!trimmedLine.startsWith('data:')) continue;
          final data = trimmedLine.substring(5).trim();
          if (data.isEmpty) continue;
          if (data == '[DONE]') {
            if (!hasEmittedToken) {
              yield StreamChunk.error(AiStreamService.fallbackMessage);
            }
            return;
          }

          final chunk = StreamChunk.fromSSEData(data);
          if (chunk.error != null) {
            final err = chunk.error!;
            if (chunk.limitReached ||
                chunk.modelUnavailable ||
                chunk.deepUnavailable ||
                err == 'Limit reached' ||
                err.contains('401') ||
                err.contains('403')) {
              yield chunk;
            } else {
              yield StreamChunk.error(AiStreamService.fallbackMessage);
            }
            return;
          }
          if (chunk.text.isNotEmpty) {
            hasEmittedToken = true;
          }
          yield chunk;
          if (chunk.done) return;
        }
      }

      // Flush a trailing data line if the server closed without a final newline.
      final trailing = buffer.trim();
      if (trailing.startsWith('data:')) {
        final data = trailing.substring(5).trim();
        if (data.isNotEmpty && data != '[DONE]') {
          final chunk = StreamChunk.fromSSEData(data);
          if (chunk.error != null) {
            yield StreamChunk.error(
              chunk.error!.contains('401') || chunk.error!.contains('403')
                  ? chunk.error!
                  : AiStreamService.fallbackMessage,
            );
            return;
          }
          if (chunk.text.isNotEmpty) hasEmittedToken = true;
          yield chunk;
          if (chunk.done) return;
        }
      }

      if (!hasEmittedToken && _client != null) {
        yield StreamChunk.error(AiStreamService.fallbackMessage);
      }
    } catch (_) {
      // Only emit fallback if not already torn down via cancel().
      if (_client == client) {
        yield StreamChunk.error(AiStreamService.fallbackMessage);
      }
    } finally {
      if (_client == client) {
        _client = null;
      }
      client.close();
    }
  }

  @override
  Stream<StreamChunk> streamResponse({
    required String userId,
    required String type,
    required String language,
    String prompt = '',
    String code = '',
    String error = '',
    String? chatId,
    String difficulty = 'beginner',
    String provider = 'gemini',
    String? modelName,
    List<String>? fileIds,
    double? temperature,
    int? maxTokens,
    Map<String, String>? customApiKeys,
    bool planMode = false,
    bool deepMode = false,
    bool webSearch = false,
    String? requestId,
    bool skipSaveUserMessage = false,
    bool bypassCache = false,
  }) {
    return _openStream(
      path: ApiConfig.stream,
      provider: provider,
      body: {
        'user_id': userId,
        'chat_id': chatId,
        'prompt': prompt,
        'code': code,
        'error': error,
        'language': language,
        'type': type,
        'difficulty': difficulty,
        'provider': provider,
        'plan_mode': planMode,
        'deep_mode': deepMode,
        if (webSearch) 'web_search': true,
        'request_id': ?requestId,
        if (skipSaveUserMessage) 'skip_save_user_message': true,
        if (bypassCache) 'bypass_cache': true,
        'model_name': ?modelName,
        if (fileIds != null && fileIds.isNotEmpty) 'file_ids': fileIds,
        'temperature': ?temperature,
        'max_tokens': ?maxTokens,
        if (customApiKeys != null && customApiKeys.isNotEmpty)
          'custom_api_keys': customApiKeys,
      },
    );
  }

  @override
  Stream<StreamChunk> resumeStream({required String chatId, int fromIndex = 0}) {
    final safeIdx = fromIndex < 0 ? 0 : fromIndex;
    return _openStream(
      path: '/api/resume-stream?chat_id=${Uri.encodeQueryComponent(chatId)}&from_index=$safeIdx',
    );
  }

  /// Stream file analysis
  @override
  Stream<StreamChunk> streamFileAnalysis({
    required String userId,
    required String fileId,
    String type = 'summary',
    String? chatId,
    String difficulty = 'beginner',
  }) {
    return _openStream(
      path: ApiConfig.streamAnalyzeFile,
      body: {
        'user_id': userId,
        'file_id': fileId,
        'analysis_type': type,
        'chat_id': chatId,
        'difficulty': difficulty,
      },
    );
  }

  /// Stream file debugging
  @override
  Stream<StreamChunk> streamFileDebug({
    required String userId,
    required String fileId,
    required String error,
    String? chatId,
    String difficulty = 'beginner',
  }) {
    return _openStream(
      path: ApiConfig.streamDebugFile,
      body: {
        'user_id': userId,
        'file_id': fileId,
        'error': error,
        'chat_id': chatId,
        'difficulty': difficulty,
      },
    );
  }

  /// Cancel the current stream and abort any active HTTP client.
  @override
  void cancel() {
    final active = _client;
    _client = null;
    active?.close();
  }

  @override
  void dispose() {
    cancel();
  }
}
