import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jinnling/models/app_file.dart';
import 'package:jinnling/models/chat.dart';
import 'package:jinnling/models/message.dart';
import 'package:jinnling/models/plan_model.dart';
import 'package:jinnling/models/stream_chunk.dart';
import 'package:jinnling/providers/auth_provider.dart';
import 'package:jinnling/providers/chat_provider.dart';
import 'package:jinnling/providers/orchestration_provider.dart';
import 'package:jinnling/providers/planning_provider.dart';
import 'package:jinnling/providers/settings_provider.dart';
import 'package:jinnling/providers/theme_provider.dart';
import 'package:jinnling/screens/chat_screen.dart';
import 'package:jinnling/services/api_service.dart';
import 'package:jinnling/services/stream_service.dart';
import 'package:jinnling/services/websocket_service.dart';
import 'package:jinnling/theme/app_palette.dart';
import 'package:jinnling/widgets/message_bubble.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _PerfApiService extends ApiService {
  @override
  void setToken(String? token) {}

  @override
  Future<List<Chat>> getChats(String userId, {int page = 1, int limit = 20}) async => [];

  @override
  Future<List<Message>> getMessages(String chatId, {int page = 1, int limit = 50}) async => [];

  @override
  Future<List<AppFile>> getUserFiles(String userId) async => [];

  @override
  Future<bool> healthCheck() async => true;
}

class _PerfWsService implements WebSocketService {
  final _ctrl = StreamController<Map<String, dynamic>>.broadcast();

  @override
  Stream<Map<String, dynamic>> get stream => _ctrl.stream;

  @override
  void connect(String userId, [String? token]) {}

  @override
  void disconnect() {}

  @override
  void dispose() {
    _ctrl.close();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakePlanningProvider extends ChangeNotifier implements PlanningProvider {
  @override
  PlanModel? get currentPlan => null;
  @override
  List<PlanModel> get history => const [];
  @override
  bool get isLoading => false;
  @override
  bool get hasActivePlan => false;
  @override
  bool get isRunning => false;
  @override
  List<String> get clarifyingQuestions => const [];
  @override
  Future<void> loadUserPlans(String userId, String? token) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _PerfStreamService implements AiStreamService {
  StreamController<StreamChunk>? controller;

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
    controller = StreamController<StreamChunk>();
    return controller!.stream;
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
  void dispose() {
    controller?.close();
  }
}

String _buildLongMultiCodeReply() {
  final buf = StringBuffer();
  for (var section = 1; section <= 4; section++) {
    buf.writeln('Overview section $section explains how the streaming buffer paces words smoothly without blocking the UI thread. '
        'Each paragraph is kept concise so Flutter can reuse already completed markdown segments across ticks while revealing trailing tokens steadily.\n');
    buf.writeln('```dart');
    buf.writeln('class Section$section {');
    buf.writeln('  int compute(int input) {');
    buf.writeln('    final scaled = input * $section + 7;');
    buf.writeln('    return scaled.isEven ? scaled : scaled + 1;');
    buf.writeln('  }');
    buf.writeln('}');
    buf.writeln('```\n');
  }
  return buf.toString();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('long multi-code-block reply does not rebuild completed turns', (tester) async {
    final streamService = _PerfStreamService();
    final chatProvider = ChatProvider(
      apiService: _PerfApiService(),
      streamService: streamService,
      wsService: _PerfWsService(),
    );
    final themeProvider = ThemeProvider();
    await themeProvider.setThemeMode(ThemeMode.dark);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<ThemeProvider>.value(value: themeProvider),
          ChangeNotifierProvider<SettingsProvider>(create: (_) => SettingsProvider()),
          ChangeNotifierProvider<AuthProvider>(create: (_) => AuthProvider()),
          ChangeNotifierProvider<PlanningProvider>.value(value: _FakePlanningProvider()),
          ChangeNotifierProvider<OrchestrationProvider>(create: (_) => OrchestrationProvider()),
          ChangeNotifierProvider<ChatProvider>.value(value: chatProvider),
        ],
        child: MaterialApp(
          themeMode: ThemeMode.dark,
          darkTheme: ThemeData.dark().copyWith(
            extensions: const <ThemeExtension<dynamic>>[AppPalette.dark],
          ),
          home: const ChatScreen(),
        ),
      ),
    );
    await tester.pump();

    // Create one completed turn first.
    await chatProvider.sendMessage(prompt: 'Warmup turn');
    streamService.controller!.add(StreamChunk(text: 'Completed reply.', done: false));
    streamService.controller!.add(StreamChunk(text: '', done: true, messageId: 'done-1'));
    await tester.pump(const Duration(milliseconds: 250));

    // Start a long streaming reply with 4 code blocks.
    await chatProvider.sendMessage(prompt: 'Long multi-code benchmark');
    await tester.pump();

    final listBefore = tester.widget<ListView>(find.byType(ListView));
    final completedBefore = tester
        .element(
          find.byWidgetPredicate(
            (w) => w is MessageBubble && w.message.messageId == 'done-1',
          ),
        )
        .widget;

    // Verify completed turn and ListView were not rebuilt during early visible chunks.
    final payload = _buildLongMultiCodeReply();
    const chunkSize = 48;
    var checkedWhileVisible = false;
    for (var i = 0; i < payload.length; i += chunkSize) {
      final end = (i + chunkSize < payload.length) ? i + chunkSize : payload.length;
      streamService.controller!.add(
        StreamChunk(text: payload.substring(i, end), done: false),
      );
      await tester.pump(const Duration(milliseconds: 35));

      if (!checkedWhileVisible && i >= chunkSize * 2) {
        final listMid = tester.widget<ListView>(find.byType(ListView));
        final completedMid = tester
            .element(
              find.byWidgetPredicate(
                (w) => w is MessageBubble && w.message.messageId == 'done-1',
                skipOffstage: false,
              ),
            )
            .widget;
        expect(identical(listMid, listBefore), isTrue);
        expect(identical(completedMid, completedBefore), isTrue);
        checkedWhileVisible = true;
      }
    }

    expect(checkedWhileVisible, isTrue);
    final listAfter = tester.widget<ListView>(find.byType(ListView));
    expect(identical(listAfter, listBefore), isTrue);

    // Complete stream and confirm all buffered content is flushed.
    streamService.controller!.add(StreamChunk(text: '', done: true, messageId: 'done-2'));
    for (var tick = 0; tick < 600 && chatProvider.isStreaming; tick++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    expect(chatProvider.isStreaming, isFalse);
    expect(chatProvider.streamingText.value, isEmpty);
    expect(chatProvider.messages.last.content, payload);
  });
}
