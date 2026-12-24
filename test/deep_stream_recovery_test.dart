import 'dart:async';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:jinnling/models/message.dart';
import 'package:jinnling/models/stream_chunk.dart';
import 'package:jinnling/providers/chat_provider.dart';
import 'package:jinnling/services/api_service.dart';
import 'package:jinnling/services/stream_service.dart';
import 'package:jinnling/services/websocket_service.dart';

class _FakeChunkedClient extends http.BaseClient {
  final Stream<List<int>> Function() streamFactory;
  _FakeChunkedClient(this.streamFactory);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    return http.StreamedResponse(streamFactory(), 200);
  }
}

class _FakeApiService implements ApiService {
  List<Message> serverMessages = [];
  int getMessagesCalls = 0;

  @override
  void setToken(String? token) {}

  @override
  Future<List<Message>> getMessages(String chatId, {int page = 1, int limit = 50}) async {
    getMessagesCalls++;
    return serverMessages;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => Future.value(<dynamic>[]);
}

class _FakeWsService implements WebSocketService {
  @override
  Stream<Map<String, dynamic>> get stream => const Stream.empty();
  @override
  void connect(String userId, [String? token]) {}
  @override
  void disconnect() {}
  @override
  void dispose() {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _ControlledStreamService implements AiStreamService {
  final Stream<StreamChunk> Function() onStream;
  int streamCalls = 0;
  int resumeCalls = 0;

  _ControlledStreamService(this.onStream);

  @override
  bool get isConfigured => true;
  @override
  void setToken(String? token) {}
  @override
  void cancel() {}
  @override
  void dispose() {}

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
    streamCalls++;
    return onStream();
  }

  @override
  Stream<StreamChunk> resumeStream({required String chatId}) {
    resumeCalls++;
    return const Stream.empty();
  }

  @override
  Stream<StreamChunk> streamFileAnalysis({
    required String userId,
    required String fileId,
    String type = 'summary',
    String? chatId,
    String difficulty = 'beginner',
  }) => const Stream.empty();

  @override
  Stream<StreamChunk> streamFileDebug({
    required String userId,
    required String fileId,
    required String error,
    String? chatId,
    String difficulty = 'beginner',
  }) => const Stream.empty();
}

void main() {
  test('agent_status failed role does NOT populate fatal StreamChunk.error', () {
    final chunk = StreamChunk.fromJson({
      'type': 'agent_status',
      'role': 'auditor',
      'state': 'failed',
      'error': 'timed out after 6.5s',
      'detail': 'Skipped after timeout',
      'text': '',
      'done': false,
    });
    expect(chunk.error, isNull);
    expect(chunk.role, 'auditor');
    expect(chunk.roleState, 'failed');
    expect(chunk.roleError, 'timed out after 6.5s');
    expect(chunk.roleDetail, 'Skipped after timeout');
  });

  test('StreamService keeps stream open after failed role event & flushes trailing line', () async {
    final ctrl = StreamController<List<int>>();
    final service = StreamService(
      baseUrl: 'https://example.com',
      clientFactory: () => _FakeChunkedClient(() => ctrl.stream),
      initialTimeout: const Duration(milliseconds: 200),
      idleTimeout: const Duration(seconds: 2),
    );

    final received = <StreamChunk>[];
    final done = Completer<void>();
    service
        .streamResponse(userId: 'u1', type: 'generate', language: 'python', deepMode: true)
        .listen(received.add, onDone: done.complete);

    // Split event across chunks + failed role + ping + final line without trailing newline
    ctrl.add(utf8.encode('data: {"type":"agent_status","role":"auditor",'));
    ctrl.add(utf8.encode('"state":"failed","error":"timeout","done":false}\n'));
    await Future<void>.delayed(const Duration(milliseconds: 120));
    ctrl.add(utf8.encode('data: {"type":"ping","done":false}\n'));
    await Future<void>.delayed(const Duration(milliseconds: 120));
    ctrl.add(utf8.encode('data: {"text":"Merged answer","done":false}\n'));
    ctrl.add(utf8.encode('data: {"text":"","done":true,"message_id":"m1"}'));
    await ctrl.close();
    await done.future;

    expect(received.any((c) => c.role == 'auditor' && c.roleState == 'failed'), isTrue);
    expect(received.any((c) => c.text == 'Merged answer'), isTrue);
    expect(received.any((c) => c.done && c.messageId == 'm1'), isTrue);
    expect(received.any((c) => c.error != null), isFalse);
  });

  test('dropped Deep stream syncs saved server message without resending', () async {
    final api = _FakeApiService();
    final ctrl = StreamController<StreamChunk>();
    final streamSvc = _ControlledStreamService(() => ctrl.stream);
    final cp = ChatProvider(
      apiService: api,
      streamService: streamSvc,
      wsService: _FakeWsService(),
      aiTimeout: const Duration(seconds: 5),
    );
    addTearDown(cp.dispose);

    // Seed an existing chatId so recovery checks GET /messages
    cp.setModes(deep: true);
    await cp.openChat('chat_1');
    cp.setModes(deep: true);
    final versionBefore = cp.messagesVersion;

    unawaited(cp.sendMessage(prompt: 'Explain CNN'));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(cp.isStreaming, isTrue);

    // Backend finished and saved the message, then connection drops before client sees done.
    api.serverMessages = [
      Message(
        messageId: 'u_msg_1',
        role: 'user',
        content: 'Explain CNN',
        type: 'generate',
        language: 'python',
        timestamp: DateTime.now(),
      ),
      Message(
        messageId: 'ai_saved_1',
        role: 'ai',
        content: 'Complete saved Deep reply',
        type: 'generate',
        language: 'python',
        timestamp: DateTime.now(),
        agentStatuses: const [{'role': 'coder', 'state': 'done'}],
      ),
    ];

    ctrl.addError(Exception('connection reset'));
    await Future<void>.delayed(const Duration(milliseconds: 80));

    expect(streamSvc.streamCalls, 1); // Never resent automatically
    expect(api.getMessagesCalls, greaterThanOrEqualTo(1));
    expect(cp.isStreaming, isFalse);
    expect(cp.messages.last.content, 'Complete saved Deep reply');
    expect(cp.messagesVersion, greaterThan(versionBefore));
    expect(cp.activeAgentStatuses.value, isEmpty);
  });

  test('turning off Deep mode after reply keeps output & agentStatuses intact', () async {
    final api = _FakeApiService();
    final ctrl = StreamController<StreamChunk>();
    final streamSvc = _ControlledStreamService(() => ctrl.stream);
    final cp = ChatProvider(
      apiService: api,
      streamService: streamSvc,
      wsService: _FakeWsService(),
      aiTimeout: const Duration(seconds: 5),
    );
    addTearDown(cp.dispose);

    cp.setModes(deep: true);
    unawaited(cp.sendMessage(prompt: 'Explain CNN'));
    await Future<void>.delayed(const Duration(milliseconds: 20));

    ctrl.add(StreamChunk(
      text: '',
      done: false,
      eventType: 'agent_status',
      role: 'coder',
      roleState: 'done',
      roleDetail: 'Completed · 1.1s',
    ));
    ctrl.add(StreamChunk(text: 'Deep CNN answer', done: false));
    ctrl.add(StreamChunk(
      text: '',
      done: true,
      chatId: 'chat_deep_1',
      messageId: 'ai_deep_1',
    ));
    for (var i = 0; i < 40 && cp.isStreaming; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }

    expect(cp.isStreaming, isFalse);
    expect(cp.messages.last.content, 'Deep CNN answer');
    expect(cp.messages.last.agentStatuses.any((r) => r['role'] == 'coder' && r['state'] == 'done'), isTrue);

    // Turn Deep mode OFF after generation finishes — message MUST remain intact.
    expect(cp.setModes(deep: false), isTrue);
    expect(cp.useParallelOrchestration, isFalse);
    expect(cp.messages.last.content, 'Deep CNN answer');
    expect(cp.messages.last.modes, contains('deep'));
    expect(cp.messages.last.agentStatuses.any((r) => r['role'] == 'coder' && r['state'] == 'done'), isTrue);

    // Message.copyWith must preserve planId and planData.
    final withPlan = cp.messages.last.copyWith(
      planId: 'p_keep',
      planData: const {'id': 'p_keep', 'title': 'Keep Me'},
    );
    final copied = withPlan.copyWith(content: 'Updated');
    expect(copied.planId, 'p_keep');
    expect(copied.planData?['title'], 'Keep Me');
  });

  test('loadMessages does not overwrite active streaming reply', () async {
    final api = _FakeApiService();
    final ctrl = StreamController<StreamChunk>();
    final streamSvc = _ControlledStreamService(() => ctrl.stream);
    final cp = ChatProvider(
      apiService: api,
      streamService: streamSvc,
      wsService: _FakeWsService(),
      aiTimeout: const Duration(seconds: 5),
    );
    addTearDown(cp.dispose);

    await cp.openChat('chat_race');
    cp.setModes(deep: true);
    unawaited(cp.sendMessage(prompt: 'Run deep task'));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(cp.isStreaming, isTrue);

    // Server only has the saved user message so far.
    api.serverMessages = [
      Message(
        messageId: 'u_only',
        role: 'user',
        content: 'Run deep task',
        type: 'generate',
        language: 'python',
        timestamp: DateTime.now(),
      ),
    ];
    await cp.loadMessages('chat_race');

    // Active streaming AI placeholder must NOT be wiped.
    expect(cp.messages.any((m) => m.role == 'ai'), isTrue);
    await ctrl.close();
  });
}
