import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:hive/hive.dart';
import 'package:http/http.dart' as http;

import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:jinnling/models/chat.dart';
import 'package:jinnling/models/message.dart';
import 'package:jinnling/models/plan_model.dart';
import 'package:jinnling/providers/auth_provider.dart';
import 'package:jinnling/providers/chat_provider.dart';

import 'package:jinnling/providers/planning_provider.dart';
import 'package:jinnling/providers/settings_provider.dart';
import 'package:jinnling/providers/theme_provider.dart';
import 'package:jinnling/services/api_service.dart';
import 'package:jinnling/services/auth_service.dart';
import 'package:jinnling/services/mock_stream_service.dart';

import 'package:jinnling/services/stream_service.dart';
import 'package:jinnling/services/websocket_service.dart';
import 'package:jinnling/theme/app_palette.dart';
import 'package:jinnling/widgets/chat_input.dart';
import 'package:jinnling/widgets/planning_timeline.dart';

class _StubApiService implements ApiService {
  @override
  void setToken(String? token) {}

  @override
  Future<List<Chat>> getChats(
    String userId, {
    int page = 1,
    int limit = 50,
  }) async => [];

  @override
  Future<List<Message>> getMessages(
    String chatId, {
    int page = 1,
    int limit = 50,
  }) async => [];

  @override
  Future<Map<String, dynamic>> orchestrate({
    required String userId,
    required String prompt,
    String? language,
    String? chatId,
    String provider = 'gemini',
    String? modelName,
    List<String>? fileIds,
    bool planMode = false,
    bool deepMode = true,
  }) async => {
        'chat_id': chatId ?? 'chat-orch',
        'message_id': 'm-orch',
        'content': 'Orchestrated reply',
      };

  @override
  Future<Map<String, dynamic>> stopGeneration(String chatId) async => {};

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _StubWsService implements WebSocketService {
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

class _StubAuthProvider extends ChangeNotifier implements AuthProvider {
  @override
  AuthStatus get status => AuthStatus.authenticated;

  @override
  User? get user => User(
        userId: 'user-1',
        email: 'dev@jinnling.app',
        fullName: 'Dev User',
        token: 'token-1',
      );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _CapturingHttpClient extends http.BaseClient {
  final List<Map<String, dynamic>> sentBodies = [];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (request is http.Request && request.body.isNotEmpty) {
      sentBodies.add(jsonDecode(request.body) as Map<String, dynamic>);
    }
    final sse =
        'data: ${jsonEncode({'text': 'ok', 'done': true, 'message_id': 'm1'})}\n\n';
    return http.StreamedResponse(Stream.value(utf8.encode(sse)), 200);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  GoogleFonts.config.allowRuntimeFetching = false;

  late Directory tempHiveDir;

  setUpAll(() async {
    tempHiveDir = await Directory.systemTemp.createTemp('plan_mode_hive_test_');
    Hive.init(tempHiveDir.path);
    if (!Hive.isAdapterRegistered(1)) Hive.registerAdapter(PlanStepStatusAdapter());
    if (!Hive.isAdapterRegistered(2)) Hive.registerAdapter(PlanStepAdapter());
    if (!Hive.isAdapterRegistered(3)) Hive.registerAdapter(PlanModelAdapter());
    await Hive.openBox<PlanModel>(PlanningProvider.boxName);
  });

  tearDownAll(() async {
    try {
      await Hive.close().timeout(const Duration(milliseconds: 500));
    } catch (_) {}
    try {
      if (await tempHiveDir.exists()) {
        await tempHiveDir.delete(recursive: true);
      }
    } catch (_) {}
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    if (Hive.isBoxOpen(PlanningProvider.boxName)) {
      await Hive.box<PlanModel>(PlanningProvider.boxName).clear();
    }
  });

  group('Plan & Deep mode lifecycle, persistence, chat switch & payloads', () {
    test('toggle ON -> OFF persists false across chat switches and app restart', () async {
      final streamService = MockStreamService(chunkDelay: Duration.zero);
      final provider = ChatProvider(
        apiService: _StubApiService(),
        streamService: streamService,
        wsService: _StubWsService(),
      );

      await provider.initialize();
      expect(provider.isMissionMode, isFalse);
      expect(provider.useParallelOrchestration, isFalse);

      // Open chat A, turn Plan ON -> active in chat A
      await provider.openChat('chat-a');
      provider.toggleMissionMode();
      expect(provider.isMissionMode, isTrue);
      expect(provider.useParallelOrchestration, isFalse);

      // Switching to chat B must NOT bleed Plan from chat A
      await provider.openChat('chat-b');
      expect(provider.isMissionMode, isFalse);
      expect(provider.useParallelOrchestration, isFalse);

      // Turn Deep ON then OFF in chat B -> persisted false
      provider.toggleParallelOrchestration();
      expect(provider.useParallelOrchestration, isTrue);
      provider.toggleParallelOrchestration();
      expect(provider.useParallelOrchestration, isFalse);

      // Back to chat A -> turn Plan OFF cleanly
      await provider.openChat('chat-a');
      expect(provider.isMissionMode, isTrue);
      provider.toggleMissionMode();
      expect(provider.isMissionMode, isFalse);

      // Brand new chat starts inactive
      provider.newChat();
      expect(provider.isMissionMode, isFalse);
      expect(provider.useParallelOrchestration, isFalse);

      // Allow unawaited pref writes to flush before simulating cold restart
      await Future<void>.delayed(const Duration(milliseconds: 20));
      provider.dispose();

      // Simulate app restart with fresh ChatProvider + SharedPreferences still intact
      final restarted = ChatProvider(
        apiService: _StubApiService(),
        streamService: MockStreamService(chunkDelay: Duration.zero),
        wsService: _StubWsService(),
      );
      await restarted.initialize();
      expect(restarted.isMissionMode, isFalse);
      expect(restarted.useParallelOrchestration, isFalse);

      await restarted.openChat('chat-a');
      expect(restarted.isMissionMode, isFalse);
      expect(restarted.useParallelOrchestration, isFalse);

      await restarted.openChat('chat-b');
      expect(restarted.isMissionMode, isFalse);
      expect(restarted.useParallelOrchestration, isFalse);

      restarted.dispose();
    });

    test('StreamService request payload explicitly sends plan_mode: false and deep_mode: false when off', () async {
      final httpClient = _CapturingHttpClient();
      final streamService = StreamService(
        baseUrl: 'http://localhost:8000',
        clientFactory: () => httpClient,
      );
      final provider = ChatProvider(
        apiService: _StubApiService(),
        streamService: streamService,
        wsService: _StubWsService(),
      );

      // Toggle Deep ON -> routes over SSE StreamService with deep_mode: true
      provider.toggleParallelOrchestration();
      expect(provider.useParallelOrchestration, isTrue);
      await provider.sendMessage(prompt: 'Deep question');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(httpClient.sentBodies, hasLength(1));
      expect(httpClient.sentBodies.last['deep_mode'], isTrue);

      // Toggle Deep OFF before sending -> sends deep_mode: false
      provider.toggleParallelOrchestration();
      expect(provider.useParallelOrchestration, isFalse);

      await provider.sendMessage(prompt: 'Standard question');
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(httpClient.sentBodies, hasLength(2));
      expect(httpClient.sentBodies.last['plan_mode'], isFalse);
      expect(httpClient.sentBodies.last['deep_mode'], isFalse);

      provider.dispose();
    });

    testWidgets('UI Plan/Deep chips & PlanningTimeline respect toggle OFF, chat switch, and restart', (tester) async {
      final chatProvider = ChatProvider(
        apiService: _StubApiService(),
        streamService: MockStreamService(chunkDelay: Duration.zero),
        wsService: _StubWsService(),
      );
      late PlanningProvider planningProvider;
      await tester.runAsync(() async {
        planningProvider = PlanningProvider();
        await planningProvider.ready;
      });
      await tester.pump();

      await chatProvider.openChat('chat-1');
      final plan = PlanModel(
        id: 'plan-1',
        goal: 'Refactor widget tree',
        createdAt: DateTime.now(),
        chatId: 'chat-1',
        isApproved: false,
        steps: [
          PlanStep(id: 's1', title: 'Step 1', description: 'Check widgets'),
        ],
      );
      planningProvider.setCurrentPlan(plan);
      await tester.runAsync(
        () => Hive.box<PlanModel>(PlanningProvider.boxName).put(plan.id, plan),
      );

      Widget buildApp(PlanningProvider pp, ChatProvider cp) {
        return MultiProvider(
          providers: [
            ChangeNotifierProvider<ThemeProvider>(create: (_) => ThemeProvider()),
            ChangeNotifierProvider<AuthProvider>.value(value: _StubAuthProvider()),
            ChangeNotifierProvider<SettingsProvider>(create: (_) => SettingsProvider()),
            ChangeNotifierProvider<PlanningProvider>.value(value: pp),
            ChangeNotifierProvider<ChatProvider>.value(value: cp),
          ],
          child: MaterialApp(
            theme: ThemeData(
              useMaterial3: true,
              brightness: Brightness.light,
              extensions: const <ThemeExtension<dynamic>>[AppPalette.light],
            ),
            home: Scaffold(
              body: Column(
                children: [
                  const PlanningTimeline(),
                  const Spacer(),
                  ChatInput(
                    mode: cp.selectedMode,
                    isStreaming: false,
                    onStop: () {},
                    onSend: ({required prompt, code = '', error = ''}) {},
                    onToggleTerminal: () {},
                    onToggleWeb: () {},
                    isTerminalOpen: false,
                    isWebOpen: false,
                    isDark: false,
                  ),
                ],
              ),
            ),
          ),
        );
      }

      await tester.pumpWidget(buildApp(planningProvider, chatProvider));
      await tester.pump();

      // Initially Plan is OFF -> PlanningTimeline must NOT show stale plan
      expect(chatProvider.isMissionMode, isFalse);
      expect(find.text('Refactor widget tree'), findsNothing);

      // Open '+' modes menu and toggle Plan ON -> active + timeline shows for chat-1
      await tester.tap(find.byKey(const ValueKey('modes_menu_button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.flag_outlined));
      await tester.pump();
      expect(chatProvider.isMissionMode, isTrue);
      expect(find.text('Refactor widget tree'), findsOneWidget);

      // Switch to chat-2 -> Plan chip and PlanningTimeline both turn off cleanly
      await chatProvider.openChat('chat-2');
      await tester.pump();
      expect(chatProvider.isMissionMode, isFalse);
      expect(find.text('Refactor widget tree'), findsNothing);

      // Switch back to chat-1, then toggle Plan OFF via chip -> dismisses and deletes from Hive
      await chatProvider.openChat('chat-1');
      await tester.pump();
      expect(find.text('Refactor widget tree'), findsOneWidget);

      await tester.tap(find.byIcon(Icons.flag_outlined));
      await tester.pump();
      expect(chatProvider.isMissionMode, isFalse);
      expect(find.text('Refactor widget tree'), findsNothing);
      expect(
        Hive.box<PlanModel>(PlanningProvider.boxName).containsKey('plan-1'),
        isFalse,
      );

      // Toggle Deep ON then OFF via chip (menu is still open)
      await tester.tap(find.byIcon(Icons.psychology_outlined));
      await tester.pump();
      expect(chatProvider.useParallelOrchestration, isTrue);
      await tester.tap(find.byIcon(Icons.psychology_outlined));
      await tester.pump();
      expect(chatProvider.useParallelOrchestration, isFalse);

      // Simulate restart with fresh PlanningProvider -> dismissed plan must NOT resurrect
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await tester.runAsync(() => planningProvider.clearActivePlan());
      planningProvider.dispose();
      chatProvider.dispose();

      late PlanningProvider restartedPlanning;
      await tester.runAsync(() async {
        restartedPlanning = PlanningProvider();
        await restartedPlanning.ready;
      });
      await tester.pump();
      expect(restartedPlanning.hasActivePlan, isFalse);
      expect(restartedPlanning.currentPlan, isNull);
      restartedPlanning.dispose();
    });
  });
}