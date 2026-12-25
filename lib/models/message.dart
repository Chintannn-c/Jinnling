import 'chat.dart';

/// Message model representing a single chat message.
class Message {
  final String messageId;
  final String role; // "user" or "ai"
  final String content;
  final String type; // "generate", "debug", "explain", "image"
  final String language;
  final DateTime timestamp;
  final String? fileId;
  final List<String> fileIds;
  final bool isImage;
  final String? modelName;
  final bool isError;
  final String? retryPrompt;
  final int feedback; // -1 down, 0 none, 1 up
  final bool edited;
  final DateTime? editedAt;
  final List<String> modes;
  final List<Map<String, String>> sources;
  final bool notWebVerified;
  final List<Map<String, String>> agentStatuses;
  final String? planId;
  final Map<String, dynamic>? planData;

  Message({
    required this.messageId,
    required this.role,
    required this.content,
    required this.type,
    required this.language,
    required this.timestamp,
    this.fileId,
    this.fileIds = const [],
    this.isImage = false,
    this.modelName,
    this.isError = false,
    this.retryPrompt,
    this.feedback = 0,
    this.edited = false,
    this.editedAt,
    this.modes = const [],
    this.sources = const [],
    this.notWebVerified = false,
    this.agentStatuses = const [],
    this.planId,
    this.planData,
  });

  factory Message.fromJson(Map<String, dynamic> json) {
    return Message(
      messageId: json['message_id'] ?? '',
      role: json['role'] ?? 'user',
      content: json['content'] ?? '',
      type: json['type'] ?? 'generate',
      language: json['language'] ?? 'python',
      timestamp: parseServerTimestamp(json['timestamp']),
      fileId: json['file_id'],
      fileIds: (json['file_ids'] as List?)
              ?.map((e) => e.toString())
              .where((e) => e.isNotEmpty)
              .toList() ??
          (json['file_id'] != null ? [json['file_id'].toString()] : const []),
      isImage: json['is_image'] ?? false,
      modelName: json['model_name'],
      isError: json['is_error'] ?? false,
      retryPrompt: json['retry_prompt'],
      feedback: (json['feedback'] as num?)?.toInt() ?? 0,
      edited: json['edited'] == true,
      editedAt: json['edited_at'] != null
          ? parseServerTimestamp(json['edited_at'])
          : null,
      modes: (json['modes'] as List?)?.map((e) => e.toString()).toList() ?? const [],
      sources: (json['sources'] as List?)
              ?.whereType<Map>()
              .map((m) => m.map((k, v) => MapEntry(k.toString(), v.toString())))
              .toList() ??
          const [],
      notWebVerified: json['not_web_verified'] == true,
      agentStatuses: (json['agent_statuses'] as List?)
              ?.whereType<Map>()
              .map((m) => m.map((k, v) => MapEntry(k.toString(), v.toString())))
              .toList() ??
          const [],
      planId: json['plan_id']?.toString(),
      planData: json['plan'] is Map
          ? Map<String, dynamic>.from(json['plan'] as Map)
          : null,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'message_id': messageId,
      'role': role,
      'content': content,
      'type': type,
      'language': language,
      'timestamp': timestamp.toIso8601String(),
      'file_id': fileId,
      if (fileIds.isNotEmpty) 'file_ids': fileIds,
      'is_image': isImage,
      'model_name': modelName,
      if (isError) 'is_error': isError,
      if (retryPrompt != null) 'retry_prompt': retryPrompt,
      if (feedback != 0) 'feedback': feedback,
      if (edited) 'edited': true,
      if (editedAt != null) 'edited_at': editedAt!.toIso8601String(),
      if (modes.isNotEmpty) 'modes': modes,
      if (sources.isNotEmpty) 'sources': sources,
      if (notWebVerified) 'not_web_verified': true,
      if (agentStatuses.isNotEmpty) 'agent_statuses': agentStatuses,
      if (planId != null) 'plan_id': planId,
      if (planData != null) 'plan': planData,
    };
  }

  /// Create a local user message (before server confirms)
  factory Message.userMessage({
    required String content,
    required String type,
    required String language,
    String? fileId,
    List<String> fileIds = const [],
    bool isImage = false,
    List<String> modes = const [],
  }) {
    final resolvedIds = fileIds.isNotEmpty
        ? List<String>.unmodifiable(fileIds)
        : (fileId != null ? [fileId] : const <String>[]);
    return Message(
      messageId: DateTime.now().millisecondsSinceEpoch.toString(),
      role: 'user',
      content: content,
      type: type,
      language: language,
      timestamp: DateTime.now(),
      fileId: fileId ?? (resolvedIds.isNotEmpty ? resolvedIds.first : null),
      fileIds: resolvedIds,
      isImage: isImage,
      modes: modes,
    );
  }

  /// Create a streaming AI message (updates as tokens arrive)
  factory Message.aiStreaming({
    required String type,
    required String language,
    String? retryPrompt,
    List<String> modes = const [],
  }) {
    return Message(
      messageId: 'streaming_${DateTime.now().millisecondsSinceEpoch}',
      role: 'ai',
      content: '',
      type: type,
      language: language,
      timestamp: DateTime.now(),
      retryPrompt: retryPrompt,
      modes: modes,
    );
  }

  /// Create a copy with updated fields (for streaming updates and feedback)
  Message copyWith({
    String? content,
    String? messageId,
    String? modelName,
    bool? isError,
    String? retryPrompt,
    int? feedback,
    bool? edited,
    DateTime? editedAt,
    List<String>? modes,
    List<Map<String, String>>? sources,
    bool? notWebVerified,
    List<Map<String, String>>? agentStatuses,
    String? planId,
    Map<String, dynamic>? planData,
  }) {
    return Message(
      messageId: messageId ?? this.messageId,
      role: role,
      content: content ?? this.content,
      type: type,
      language: language,
      timestamp: timestamp,
      fileId: fileId,
      fileIds: fileIds,
      isImage: isImage,
      modelName: modelName ?? this.modelName,
      isError: isError ?? this.isError,
      retryPrompt: retryPrompt ?? this.retryPrompt,
      feedback: feedback ?? this.feedback,
      edited: edited ?? this.edited,
      editedAt: editedAt ?? this.editedAt,
      modes: modes ?? this.modes,
      sources: sources ?? this.sources,
      notWebVerified: notWebVerified ?? this.notWebVerified,
      agentStatuses: agentStatuses ?? this.agentStatuses,
      planId: planId ?? this.planId,
      planData: planData ?? this.planData,
    );
  }
}
