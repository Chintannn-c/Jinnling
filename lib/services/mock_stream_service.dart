import 'dart:async';
import '../models/stream_chunk.dart';
import 'stream_service.dart';

/// Deterministic mock implementation of [AiStreamService] for offline demos
/// and widget tests.
class MockStreamService implements AiStreamService {
  bool _cancelled = false;
  bool? lastPlanMode;
  bool? lastDeepMode;
  final Duration chunkDelay;
  final List<String>? customChunks;
  final String? failWithError;
  final bool _configured;

  MockStreamService({
    this.chunkDelay = const Duration(milliseconds: 60),
    this.customChunks,
    this.failWithError,
    bool isConfigured = true,
  }) : _configured = isConfigured;

  @override
  bool get isConfigured => _configured;

  bool get isCancelled => _cancelled;

  @override
  void setToken(String? token) {}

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
  }) async* {
    _cancelled = false;
    lastPlanMode = planMode;
    lastDeepMode = deepMode;
    final chunks = customChunks ?? _defaultReply(prompt, language);

    for (final chunk in chunks) {
      if (_cancelled) return;
      if (chunkDelay > Duration.zero) {
        await Future.delayed(chunkDelay);
      }
      if (_cancelled) return;
      yield StreamChunk(text: chunk, done: false);
    }

    if (failWithError != null) {
      yield StreamChunk.error(failWithError!);
      return;
    }

    yield StreamChunk(
      text: '',
      done: true,
      chatId: chatId ?? 'mock-chat-1',
      messageId: 'mock-msg-${DateTime.now().millisecondsSinceEpoch}',
      modelName: modelName ?? 'Jinnling Mock',
    );
  }

  @override
  Stream<StreamChunk> resumeStream({required String chatId}) async* {}

  @override
  Stream<StreamChunk> streamFileAnalysis({
    required String userId,
    required String fileId,
    String type = 'summary',
    String? chatId,
    String difficulty = 'beginner',
  }) {
    return streamResponse(
      userId: userId,
      type: type,
      language: 'markdown',
      prompt: 'Analyze file $fileId',
      chatId: chatId,
    );
  }

  @override
  Stream<StreamChunk> streamFileDebug({
    required String userId,
    required String fileId,
    required String error,
    String? chatId,
    String difficulty = 'beginner',
  }) {
    return streamResponse(
      userId: userId,
      type: 'debug',
      language: 'dart',
      prompt: 'Debug file $fileId: $error',
      chatId: chatId,
    );
  }

  @override
  void cancel() {
    _cancelled = true;
  }

  @override
  void dispose() {
    cancel();
  }

  List<String> _defaultReply(String prompt, String language) {
    final topic = prompt.trim().isEmpty ? 'your request' : '"$prompt"';
    return [
      'Here is a clean approach for $topic.\n\n',
      '### Key Steps\n',
      '- Separate state updates from rendering.\n',
      '- Keep components focused and readable.\n\n',
      '```$language\n',
      'void main() {\n',
      '  print("Ready in $language");\n',
      '}\n',
      '```\n',
    ];
  }
}
