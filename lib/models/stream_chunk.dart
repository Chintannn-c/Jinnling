import 'dart:convert';

/// Represents a single chunk or structured progress event from the SSE stream.
class StreamChunk {
  final String text;
  final bool done;
  final String? chatId;
  final String? messageId;
  final String? userMessageId;
  final String? error;
  final String? modelName;
  final String? status;

  /// Optional structured event type: `'agent_status'`, `'web_search'`, or `null`.
  final String? eventType;
  final String? role;
  final String? roleState; // waiting, working, done, failed
  final String? roleError;
  final String? roleDetail;
  final String? webState; // searching, done, empty, error
  final int? webCount;
  final List<Map<String, String>>? sources;
  final bool notWebVerified;
  final Map<String, dynamic>? agentStatus;
  final bool limitReached;
  final bool modelUnavailable;
  final bool deepUnavailable;
  final String? nextRefreshAt;

  StreamChunk({
    required this.text,
    required this.done,
    this.chatId,
    this.messageId,
    this.userMessageId,
    this.error,
    this.modelName,
    this.status,
    this.eventType,
    this.role,
    this.roleState,
    this.roleError,
    this.roleDetail,
    this.webState,
    this.webCount,
    this.sources,
    this.notWebVerified = false,
    this.agentStatus,
    this.limitReached = false,
    this.modelUnavailable = false,
    this.deepUnavailable = false,
    this.nextRefreshAt,
  });

  static bool isSafeHttpUrl(String url) {
    final uri = Uri.tryParse(url.trim());
    return uri != null &&
        (uri.scheme == 'http' || uri.scheme == 'https') &&
        uri.host.isNotEmpty;
  }

  factory StreamChunk.fromJson(Map<String, dynamic> json) {
    List<Map<String, String>>? parsedSources;
    if (json['sources'] is List) {
      parsedSources = [];
      for (final raw in json['sources'] as List) {
        if (raw is Map) {
          final url = (raw['url'] ?? '').toString().trim();
          if (!isSafeHttpUrl(url)) continue;
          parsedSources.add({
            'index': (raw['index'] ?? (parsedSources.length + 1)).toString(),
            'title': (raw['title'] ?? url).toString(),
            'url': url,
          });
        }
      }
    }

    final isAgentStatus = json['type'] == 'agent_status';
    return StreamChunk(
      text: json['text'] ?? json['token'] ?? '',
      done: json['done'] ?? false,
      chatId: json['chat_id'],
      messageId: json['message_id'],
      userMessageId: json['user_message_id']?.toString(),
      error: isAgentStatus ? null : json['error'] as String?,
      modelName: json['model_name'],
      status: json['status'],
      eventType: json['type'] as String?,
      role: json['role'] as String?,
      roleState: json['state'] as String?,
      roleError: isAgentStatus && json['error'] is String
          ? json['error'] as String
          : null,
      roleDetail: isAgentStatus && json['detail'] is String
          ? json['detail'] as String
          : null,
      webState: json['type'] == 'web_search' ? json['state'] as String? : null,
      webCount: (json['count'] as num?)?.toInt(),
      sources: parsedSources,
      notWebVerified: json['not_verified'] == true,
      agentStatus: json['agent_status'] is Map
          ? Map<String, dynamic>.from(json['agent_status'] as Map)
          : null,
      limitReached: json['limit_reached'] == true,
      modelUnavailable: json['model_unavailable'] == true,
      deepUnavailable: json['deep_unavailable'] == true,
      nextRefreshAt: json['next_refresh_at']?.toString(),
    );
  }

  factory StreamChunk.fromSSEData(String data) {
    try {
      final json = jsonDecode(data) as Map<String, dynamic>;
      return StreamChunk.fromJson(json);
    } catch (e) {
      return StreamChunk(text: data, done: false);
    }
  }

  factory StreamChunk.error(String message) {
    return StreamChunk(text: '', done: true, error: message);
  }
}
