import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:jinnling/models/plan_model.dart';
import 'package:jinnling/models/stream_chunk.dart';
import 'package:jinnling/providers/chat_provider.dart';
import 'package:jinnling/providers/planning_provider.dart';
import 'package:jinnling/services/api_service.dart';
import 'package:jinnling/services/stream_service.dart';
import 'package:jinnling/services/websocket_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _NoopApi extends ApiService {
  @override
  void setToken(String? token) {}
}

class _NoopWs implements WebSocketService {
  final _ctrl = StreamController<Map<String, dynamic>>.broadcast();
  @override
  Stream<Map<String, dynamic>> get stream => _ctrl.stream;
  @override
  void connect(String userId, [String? token]) {}
  @override
  void disconnect() {}
  @override
  void dispose() => _ctrl.close();
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _HoldStream implements AiStreamService {
  StreamController<StreamChunk>? ctrl;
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
    ctrl = StreamController<StreamChunk>();
    return ctrl!.stream;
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
  }) async* {}
  @override
  Stream<StreamChunk> streamFileDebug({
    required String userId,
    required String fileId,
    required String error,
    String? chatId,
    String difficulty = 'beginner',
  }) async* {}
  @override
  void cancel() {}
  @override
  void dispose() => ctrl?.close();
}

void main() {
  late Directory hiveDir;

  setUpAll(() {
    hiveDir = Directory.systemTemp.createTempSync('jinnling_mode_test_');
    Hive.init(hiveDir.path);
  });

  tearDownAll(() async {
    await Hive.close();
    if (hiveDir.existsSync()) {
      hiveDir.deleteSync(recursive: true);
    }
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('valid mode transitions enforce Plan exclusivity and Deep + Web pairing', () {
    final cp = ChatProvider(
      apiService: _NoopApi(),
      streamService: _HoldStream(),
      wsService: _NoopWs(),
    );

    // Normal
    expect(cp.activeModes, isEmpty);

    // Deep + Web allowed
    cp.setModes(deep: true);
    cp.setModes(web: true);
    expect(cp.useParallelOrchestration, isTrue);
    expect(cp.webSearchEnabled, isTrue);
    expect(cp.isMissionMode, isFalse);
    expect(cp.activeModes, ['deep', 'web']);

    // Turning Plan ON turns Deep and Web OFF
    cp.setModes(plan: true);
    expect(cp.isMissionMode, isTrue);
    expect(cp.useParallelOrchestration, isFalse);
    expect(cp.webSearchEnabled, isFalse);
    expect(cp.activeModes, ['plan']);

    // Turning Web ON turns Plan OFF
    cp.setModes(web: true);
    expect(cp.isMissionMode, isFalse);
    expect(cp.webSearchEnabled, isTrue);

    // Turning Deep ON keeps Web ON
    cp.setModes(deep: true);
    expect(cp.isMissionMode, isFalse);
    expect(cp.useParallelOrchestration, isTrue);
    expect(cp.webSearchEnabled, isTrue);
  });

  test('mode chips lock while streaming and messages store modes used', () async {
    final stream = _HoldStream();
    final cp = ChatProvider(
      apiService: _NoopApi(),
      streamService: stream,
      wsService: _NoopWs(),
    );
    cp.setModes(deep: true, web: true);

    await cp.sendMessage(prompt: 'Compare FastAPI releases');
    expect(cp.isBusy, isTrue);
    expect(cp.setModes(plan: true), isFalse); // locked while streaming
    expect(cp.useParallelOrchestration, isTrue);
    expect(cp.webSearchEnabled, isTrue);
    expect(cp.messages.first.modes, ['deep', 'web']);

    stream.ctrl!.add(StreamChunk(text: 'Answer', done: false));
    stream.ctrl!.add(StreamChunk(text: '', done: true, messageId: 'm1'));
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(cp.isBusy, isFalse);
    expect(cp.setModes(plan: true), isTrue); // unlocked once finished
  });

  test('StreamChunk filters out non-http/https citation URLs', () {
    final chunk = StreamChunk.fromJson({
      'type': 'web_search',
      'state': 'done',
      'count': 2,
      'sources': [
        {'index': 1, 'title': 'Safe', 'url': 'https://flutter.dev'},
        {'index': 2, 'title': 'Unsafe', 'url': 'javascript:alert(1)'},
        {'index': 3, 'title': 'Data', 'url': 'data:text/html,hi'},
      ],
    });
    expect(chunk.sources!.length, 1);
    expect(chunk.sources!.first['url'], 'https://flutter.dev');
  });

  test('PlanningProvider rejects reorder and delete that break dependencies', () async {
    final pp = PlanningProvider();
    await pp.ready;
    pp.setCurrentPlan(
      PlanModel(
        id: 'p1',
        goal: 'Test DAG',
        createdAt: DateTime.now(),
        steps: [
          PlanStep(id: 's1', title: 'Setup DB', description: 'Init', role: 'architect'),
          PlanStep(
            id: 's2',
            title: 'Write API',
            description: 'Routes',
            role: 'coder',
            dependsOn: ['s1'],
          ),
        ],
      ),
    );

    // Moving s2 before s1 violates dependency
    final reorderErr = pp.reorderSteps(1, 0);
    expect(reorderErr, isNotNull);
    expect(pp.currentPlan!.steps.first.id, 's1');

    // Deleting s1 while s2 depends on it is rejected
    final delErr = pp.removeStep('s1');
    expect(delErr, isNotNull);
    expect(pp.currentPlan!.steps.length, 2);

    // Deleting s2 first succeeds, then s1 can be deleted
    expect(pp.removeStep('s2'), isNull);
    expect(pp.removeStep('s1'), isNull);
  });
}
