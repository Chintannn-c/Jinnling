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
  final bool isImage;
  final String? modelName;
  final bool isError;
  final String? retryPrompt;
  final int feedback; // -1 down, 0 none, 1 up
  final bool edited;
  final DateTime? editedAt;

  Message({
    required this.messageId,
    required this.role,
    required this.content,
    required this.type,
    required this.language,
    required this.timestamp,
    this.fileId,
    this.isImage = false,
    this.modelName,
    this.isError = false,
    this.retryPrompt,
    this.feedback = 0,
    this.edited = false,
    this.editedAt,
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
      isImage: json['is_image'] ?? false,
      modelName: json['model_name'],
      isError: json['is_error'] ?? false,
      retryPrompt: json['retry_prompt'],
      feedback: (json['feedback'] as num?)?.toInt() ?? 0,
      edited: json['edited'] == true,
      editedAt: json['edited_at'] != null
          ? parseServerTimestamp(json['edited_at'])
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
      'is_image': isImage,
      'model_name': modelName,
      if (isError) 'is_error': isError,
      if (retryPrompt != null) 'retry_prompt': retryPrompt,
      if (feedback != 0) 'feedback': feedback,
      if (edited) 'edited': true,
      if (editedAt != null) 'edited_at': editedAt!.toIso8601String(),
    };
  }

  /// Create a local user message (before server confirms)
  factory Message.userMessage({
    required String content,
    required String type,
    required String language,
    String? fileId,
    bool isImage = false,
  }) {
    return Message(
      messageId: DateTime.now().millisecondsSinceEpoch.toString(),
      role: 'user',
      content: content,
      type: type,
      language: language,
      timestamp: DateTime.now(),
      fileId: fileId,
      isImage: isImage,
    );
  }

  /// Create a streaming AI message (updates as tokens arrive)
  factory Message.aiStreaming({
    required String type,
    required String language,
    String? retryPrompt,
  }) {
    return Message(
      messageId: 'streaming_${DateTime.now().millisecondsSinceEpoch}',
      role: 'ai',
      content: '',
      type: type,
      language: language,
      timestamp: DateTime.now(),
      retryPrompt: retryPrompt,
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
  }) {
    return Message(
      messageId: messageId ?? this.messageId,
      role: role,
      content: content ?? this.content,
      type: type,
      language: language,
      timestamp: timestamp,
      fileId: fileId,
      isImage: isImage,
      modelName: modelName ?? this.modelName,
      isError: isError ?? this.isError,
      retryPrompt: retryPrompt ?? this.retryPrompt,
      feedback: feedback ?? this.feedback,
      edited: edited ?? this.edited,
      editedAt: editedAt ?? this.editedAt,
    );
  }
}
