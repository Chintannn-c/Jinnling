import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:jinnling/models/stream_chunk.dart';
import 'package:jinnling/providers/chat_provider.dart';
import 'package:jinnling/services/stream_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _TestStreamService implements AiStreamService {
  final List<StreamController<StreamChunk>> controllers = [];
  int calls = 0;
  bool cancelled = false;
  bool? lastSkipSaveUserMessage;
  bool failNext = false;

  @override
  bool get isConfigured => true;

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
  }) {
    calls++;
    lastSkipSaveUserMessage = skipSaveUserMessage;
    cancelled = false;
    final ctrl = StreamController<StreamChunk>();
    controllers.add(ctrl);
    if (failNext) {
      failNext = false;
      ctrl.add(StreamChunk.error('AI failed'));
      ctrl.close();
    }
    return ctrl.stream;
  }

  @override
  Stream<StreamChunk> resumeStream({required String chatId}) => const Stream.empty();

  @override
  Stream<StreamChunk> streamFileAnalysis({
    required String userId,
    required String fileId,
    String type = 'summary',
    String? chatId,
    String difficulty = 'beginner',
  }) =>
      const Stream.empty();

  @override
  Stream<StreamChunk> streamFileDebug({
    required String userId,
    required String fileId,
    required String error,
    String? chatId,
    String difficulty = 'beginner',
  }) =>
      const Stream.empty();

  @override
  void cancel() {
    cancelled = true;
  }

  @override
  void dispose() {
    for (final c in controllers) {
      if (!c.isClosed) c.close();
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('Edit latest/older message marks Edited, truncates later, skips unchanged, regenerates', () async {
    final stream = _TestStreamService();
    final cp = ChatProvider(streamService: stream);

    // Send 1st turn
    await cp.sendMessage(prompt: 'First Q');
    stream.controllers.last.add(StreamChunk(text: 'First A', done: false));
    stream.controllers.last.add(StreamChunk(text: '', done: true, messageId: 'a1'));
    for (var i = 0; i < 40 && cp.isStreaming; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }

    // Send 2nd turn
    await cp.sendMessage(prompt: 'Second Q');
    stream.controllers.last.add(StreamChunk(text: 'Second A', done: false));
    stream.controllers.last.add(StreamChunk(text: '', done: true, messageId: 'a2'));
    for (var i = 0; i < 40 && cp.isStreaming; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }

    expect(cp.messages.length, 4);
    final firstId = cp.messages.first.messageId;

    // Unchanged text is a no-op
    final prevCalls = stream.calls;
    final noop = await cp.editUserMessage(firstId, 'First Q');
    expect(noop, false);
    expect(stream.calls, prevCalls);
    expect(cp.messages.length, 4);

    // Edit older message -> truncates a1, u2, a2, marks edited, regenerates with skipSaveUserMessage
    final ok = await cp.editUserMessage(firstId, 'Edited First Q');
    expect(ok, true);
    expect(stream.lastSkipSaveUserMessage, true);
    expect(cp.messages.first.content, 'Edited First Q');
    expect(cp.messages.first.edited, true);
    expect(cp.messages.length, 2); // edited user + new streaming AI reply

    stream.controllers.last.add(StreamChunk(text: 'New A', done: false));
    stream.controllers.last.add(StreamChunk(text: '', done: true, messageId: 'a1_new'));
    for (var i = 0; i < 40 && cp.isStreaming; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
    expect(cp.messages.last.content, 'New A');
    cp.dispose();
  });

  test('Unsend during streaming cancels request, ignores stale chunks, and does not regenerate', () async {
    final stream = _TestStreamService();
    final cp = ChatProvider(streamService: stream);

    await cp.sendMessage(prompt: 'Hello');
    final staleCtrl = stream.controllers.last;
    final userMsgId = cp.messages.first.messageId;
    final callsBefore = stream.calls;

    final ok = await cp.unsendMessage(userMsgId);
    expect(ok, true);
    expect(stream.cancelled, true);
    expect(stream.calls, callsBefore);
    expect(cp.messages, isEmpty);

    // Late chunk from cancelled stream must be ignored
    staleCtrl.add(StreamChunk(text: 'LATE STALE CHUNK', done: false));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(cp.messages, isEmpty);
    await staleCtrl.close();
    cp.dispose();
  });

  test('Failed regeneration keeps edited message and shows Retry-able error bubble', () async {
    final stream = _TestStreamService();
    final cp = ChatProvider(streamService: stream);

    await cp.sendMessage(prompt: 'Orig Q');
    stream.controllers.last.add(StreamChunk(text: 'Orig A', done: false));
    stream.controllers.last.add(StreamChunk(text: '', done: true, messageId: 'a1'));
    await Future<void>.delayed(const Duration(milliseconds: 20));

    stream.failNext = true;
    await cp.editUserMessage(cp.messages.first.messageId, 'Edited Q');
    await Future<void>.delayed(const Duration(milliseconds: 30));

    expect(cp.messages.first.content, 'Edited Q');
    expect(cp.messages.first.edited, true);
    expect(cp.messages.last.isError, true);
    expect(cp.messages.last.retryPrompt, 'Edited Q');
    cp.dispose();
  });

  test('SSE user_message_id syncs local ID to server UUID while preserving widget key', () async {
    final stream = _TestStreamService();
    final cp = ChatProvider(streamService: stream);

    await cp.sendMessage(prompt: 'Sync ID test');
    final initialKey = cp.widgetKeyFor(cp.messages.first.messageId);
    final initialId = cp.messages.first.messageId;

    stream.controllers.last.add(
      StreamChunk(text: '', done: false, chatId: 'c-sync', userMessageId: 'srv-u-123'),
    );
    stream.controllers.last.add(StreamChunk(text: 'Reply', done: false));
    stream.controllers.last.add(StreamChunk(text: '', done: true, messageId: 'srv-a-456'));
    for (var i = 0; i < 40 && cp.isStreaming; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }

    expect(cp.messages.first.messageId, 'srv-u-123');
    expect(cp.messages.first.messageId, isNot(initialId));
    expect(cp.widgetKeyFor('srv-u-123'), initialKey);
    expect(cp.messages.last.messageId, 'srv-a-456');
    cp.dispose();
  });
}
