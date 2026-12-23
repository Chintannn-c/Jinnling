/// Parses an ISO-8601 timestamp from the backend (treating naive timestamps
/// without a timezone offset as UTC) and converts it to local time.
DateTime parseServerTimestamp(dynamic raw) {
  if (raw is DateTime) return raw.toLocal();
  final str = raw?.toString().trim() ?? '';
  if (str.isEmpty) return DateTime.now();
  final hasZone = str.endsWith('Z') ||
      str.endsWith('z') ||
      RegExp(r'[+-]\d{2}:?\d{2}$').hasMatch(str);
  final normalized = hasZone ? str : '${str}Z';
  return (DateTime.tryParse(normalized) ?? DateTime.now()).toLocal();
}

/// Chat model representing a conversation session.
class Chat {
  final String chatId;
  final String title;
  final DateTime createdAt;
  final DateTime updatedAt;
  final int messageCount;
  final String? lastMessageSnippet;
  final String? folder;

  Chat({
    required this.chatId,
    required this.title,
    required this.createdAt,
    required this.updatedAt,
    required this.messageCount,
    this.lastMessageSnippet,
    this.folder,
  });

  factory Chat.fromJson(Map<String, dynamic> json) {
    return Chat(
      chatId: json['chat_id'] ?? '',
      title: json['title'] ?? 'Untitled',
      createdAt: parseServerTimestamp(json['created_at']),
      updatedAt: parseServerTimestamp(json['updated_at']),
      messageCount: json['message_count'] ?? 0,
      lastMessageSnippet: json['last_message_snippet'],
      folder: json['folder'],
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'chat_id': chatId,
      'title': title,
      'created_at': createdAt.toIso8601String(),
      'updated_at': updatedAt.toIso8601String(),
      'message_count': messageCount,
      'last_message_snippet': lastMessageSnippet,
      if (folder != null) 'folder': folder,
    };
  }
}
