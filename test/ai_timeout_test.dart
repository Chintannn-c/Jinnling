import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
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
import 'package:jinnling/screens/chat_screen.dart';
import 'package:jinnling/services/api_service.dart';
import 'package:jinnling/services/auth_service.dart';
import 'package:jinnling/services/mock_stream_service.dart';
import 'package:jinnling/services/stream_service.dart';
import 'package:jinnling/services/websocket_service.dart';
import 'package:jinnling/theme/app_palette.dart';

class _RecordingHttpClient extends http.BaseClient {
  final Future<http.StreamedResponse> Function(http.BaseRequest request)
      handler;
  final VoidCallback? onClose;
  int sendCount = 0;
  bool closed = false;

  _RecordingHttpClient(this.handler, {this.onClose});

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    sendCount++;
    return handler(request);
  }

  @override
  void close() {
    closed = true;
    onClose?.call();
    super.close();
  }
}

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
  }) async => throw AiUnavailableException();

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

class _StubSettingsProvider extends ChangeNotifier implements SettingsProvider {
  @override
  String get geminiApiKey => '';
  @override
  String get groqApiKey => '';
  @override
  String get openrouterApiKey => '';
  @override
  double get temperature => 0.7;
  @override
  double get maxTokens => 2048;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _StubPlanningProvider extends ChangeNotifier implements PlanningProvider {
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

Widget _wrapChat(ChatProvider chatProvider) {
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<ThemeProvider>(create: (_) => ThemeProvider()),
      ChangeNotifierProvider<AuthProvider>.value(value: _StubAuthProvider()),
      ChangeNotifierProvider<SettingsProvider>.value(
        value: _StubSettingsProvider(),
      ),
      ChangeNotifierProvider<PlanningProvider>.value(
        value: _StubPlanningProvider(),
      ),
      ChangeNotifierProvider<ChatProvider>(create: (_) => chatProvider),
    ],
    child: MediaQuery(
      data: const MediaQueryData(
        size: Size(900, 800),
        disableAnimations: true,
      ),
      child: MaterialApp(
      theme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.light,
        scaffoldBackgroundColor: AppPalette.light.background,
        extensions: const <ThemeExtension<dynamic>>[AppPalette.light],
      ),
      home: const ChatScreen(),
      ),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  GoogleFonts.config.allowRuntimeFetching = false;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('AI 10-second timeout & missing-API guard (service layer)', () {
    test('unconfigured StreamService and ApiService immediately return fallback without HTTP dispatch', () async {
      var httpDispatched = false;
      final streamService = StreamService(
        baseUrl: '',
        clientFactory: () => _RecordingHttpClient((_) async {
          httpDispatched = true;
          throw StateError('Should not dispatch');
        }),
      );

      final chunks = await streamService
          .streamResponse(
            userId: 'u1',
            type: 'generate',
            language: 'dart',
            prompt: 'hi',
          )
          .toList();

      expect(httpDispatched, isFalse);
      expect(chunks, hasLength(1));
      expect(chunks.single.error, "AI can't generate answer, please try later");

      final disabledApi = ApiService(baseUrl: '');
      expect(
        () => disabledApi.generateCode(
          userId: 'u1',
          prompt: 'hi',
          language: 'dart',
        ),
        throwsA(
          isA<AiUnavailableException>().having(
            (e) => e.message,
            'message',
            "AI can't generate answer, please try later",
          ),
        ),
      );
    });

    test('StreamService aborts HTTP client and emits fallback on 5xx / 429 / 408 or empty body', () async {
      for (final statusCode in [408, 429, 500, 503]) {
        final client = _RecordingHttpClient(
          (_) async => http.StreamedResponse(
            const Stream<List<int>>.empty(),
            statusCode,
          ),
        );
        final service = StreamService(
          baseUrl: 'http://localhost:8000',
          clientFactory: () => client,
        );

        final chunks = await service
            .streamResponse(
              userId: 'u1',
              type: 'generate',
              language: 'dart',
              prompt: 'fail $statusCode',
            )
            .toList();

        expect(chunks.last.error, "AI can't generate answer, please try later");
        expect(client.closed, isTrue);
      }

      // Empty 200 SSE stream
      final emptyClient = _RecordingHttpClient(
        (_) async => http.StreamedResponse(
          Stream.value(utf8.encode('data: [DONE]\n\n')),
          200,
        ),
      );
      final emptyService = StreamService(
        baseUrl: 'http://localhost:8000',
        clientFactory: () => emptyClient,
      );
      final emptyChunks = await emptyService
          .streamResponse(
            userId: 'u1',
            type: 'generate',
            language: 'dart',
            prompt: 'empty',
          )
          .toList();
      expect(
        emptyChunks.last.error,
        "AI can't generate answer, please try later",
      );
      expect(emptyClient.closed, isTrue);
    });

    test('StreamService closes hung HTTP request on TTFT timeout and emits fallback', () async {
      final hangingCompleter = Completer<http.StreamedResponse>();
      late _RecordingHttpClient activeClient;

      final service = StreamService(
        baseUrl: 'http://localhost:8000',
        initialTimeout: const Duration(milliseconds: 60),
        clientFactory: () {
          activeClient = _RecordingHttpClient(
            (_) => hangingCompleter.future,
            onClose: () {
              if (!hangingCompleter.isCompleted) {
                hangingCompleter.completeError(
                  http.ClientException('Client closed'),
                );
              }
            },
          );
          return activeClient;
        },
      );

      final chunks = await service
          .streamResponse(
            userId: 'u1',
            type: 'generate',
            language: 'dart',
            prompt: 'slow network',
          )
          .toList();

      expect(activeClient.closed, isTrue);
      expect(chunks, hasLength(1));
      expect(
        chunks.single.error,
        "AI can't generate answer, please try later",
      );
    });

    test('StreamService streams fast SSE response cleanly and closes client when done', () async {
      final client = _RecordingHttpClient((_) async {
        final sse = [
          'data: ${jsonEncode({'text': 'Hello '})}\n\n',
          'data: ${jsonEncode({'text': 'world', 'done': true, 'message_id': 'm1'})}\n\n',
        ].join();
        return http.StreamedResponse(Stream.value(utf8.encode(sse)), 200);
      });

      final service = StreamService(
        baseUrl: 'http://localhost:8000',
        clientFactory: () => client,
      );

      final chunks = await service
          .streamResponse(
            userId: 'u1',
            type: 'generate',
            language: 'dart',
            prompt: 'hi',
          )
          .toList();

      expect(chunks.where((c) => c.error != null), isEmpty);
      expect(chunks.map((c) => c.text).join(), 'Hello world');
      expect(client.closed, isTrue);
    });
  });

  group('ChatScreen & ChatProvider 10-second timeout UI flow', () {
    testWidgets('missing/unconfigured AI API immediately displays fallback and keeps Retry', (tester) async {
      final chatProvider = ChatProvider(
        apiService: _StubApiService(),
        streamService: MockStreamService(isConfigured: false),
        wsService: _StubWsService(),
      );

      await tester.pumpWidget(_wrapChat(chatProvider));
      await tester.pump();

      await chatProvider.sendMessage(prompt: 'Hello');
      await tester.pump();

      expect(chatProvider.isStreaming, isFalse);
      expect(find.text('Thinking'), findsNothing);
      expect(
        find.text("AI can't generate answer, please try later"),
        findsOneWidget,
      );
      expect(find.widgetWithText(OutlinedButton, 'Retry'), findsOneWidget);
      expect(find.bySemanticsLabel('Send message'), findsOneWidget);
    });

    testWidgets(
      'delayed API (> 10 s) times out, cancels request, resets Thinking/Stop, and shows fallback',
      (tester) async {
      final mockSlowService = MockStreamService(
        chunkDelay: const Duration(seconds: 12),
        customChunks: const ['Too late!'],
      );
      final chatProvider = ChatProvider(
        apiService: _StubApiService(),
        streamService: mockSlowService,
        wsService: _StubWsService(),
      );

      await tester.pumpWidget(_wrapChat(chatProvider));
      await tester.pump();

      await chatProvider.sendMessage(prompt: 'Explain isolates');
      await tester.pump();

      expect(chatProvider.isStreaming, isTrue);
      expect(find.text('Thinking'), findsOneWidget);
      expect(find.bySemanticsLabel('Stop generating'), findsOneWidget);

      await tester.pump(const Duration(seconds: 9));
      expect(chatProvider.isStreaming, isTrue);

      // Cross the 10-second TTFT limit.
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();

      expect(mockSlowService.isCancelled, isTrue);
      expect(chatProvider.isStreaming, isFalse);
      expect(find.text('Thinking'), findsNothing);
      expect(find.bySemanticsLabel('Stop generating'), findsNothing);
      expect(find.bySemanticsLabel('Send message'), findsOneWidget);
      expect(
        find.text("AI can't generate answer, please try later"),
        findsOneWidget,
      );
      expect(find.widgetWithText(OutlinedButton, 'Retry'), findsOneWidget);
      expect(find.text('Too late!'), findsNothing);

      // Advance past the original 12 s mock delay to confirm clean abort and
      // ensure late emissions cannot overwrite the fallback message.
      await tester.pump(const Duration(seconds: 3));
      expect(find.text('Too late!'), findsNothing);
      expect(
        find.text("AI can't generate answer, please try later"),
        findsOneWidget,
      );
    });

    testWidgets('fast API (< 10 s) streams normally without triggering timeout', (tester) async {
      final mockService = MockStreamService(
        chunkDelay: const Duration(milliseconds: 80),
        customChunks: const ['Fast ', 'streamed ', 'reply.'],
      );
      final chatProvider = ChatProvider(
        apiService: _StubApiService(),
        streamService: mockService,
        wsService: _StubWsService(),
      );

      await tester.pumpWidget(_wrapChat(chatProvider));
      await tester.pump();

      await chatProvider.sendMessage(prompt: 'Quick check');
      await tester.pump(const Duration(milliseconds: 400));

      expect(chatProvider.isStreaming, isFalse);
      expect(find.text('Thinking'), findsNothing);
      expect(
        find.text("AI can't generate answer, please try later"),
        findsNothing,
      );
      expect(find.textContaining('Fast streamed reply.'), findsOneWidget);
    });
  });
}
