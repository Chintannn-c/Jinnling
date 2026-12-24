import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jinnling/models/app_file.dart';
import 'package:jinnling/models/chat.dart';
import 'package:jinnling/models/message.dart';
import 'package:jinnling/models/plan_model.dart';
import 'package:jinnling/models/stream_chunk.dart';
import 'package:jinnling/providers/auth_provider.dart';
import 'package:jinnling/providers/chat_provider.dart';
import 'package:jinnling/providers/planning_provider.dart';
import 'package:jinnling/providers/settings_provider.dart';
import 'package:jinnling/providers/theme_provider.dart';
import 'package:jinnling/screens/chat_screen.dart';
import 'package:jinnling/screens/history_screen.dart';
import 'package:jinnling/screens/settings_screen.dart';
import 'package:jinnling/services/api_service.dart';
import 'package:jinnling/services/auth_service.dart';
import 'package:jinnling/services/stream_service.dart';
import 'package:jinnling/services/websocket_service.dart';
import 'package:jinnling/theme/app_palette.dart';
import 'package:jinnling/widgets/attachment_button.dart';
import 'package:jinnling/widgets/chat_input.dart';
import 'package:jinnling/widgets/chat_list_tile.dart';
import 'package:jinnling/widgets/file_upload_bar.dart';
import 'package:jinnling/widgets/message_bubble.dart';

class FakeApiService implements ApiService {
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
  Future<Map<String, dynamic>> stopGeneration(String chatId) async => {
        'status': 'stopped',
      };

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeWebSocketService implements WebSocketService {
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

class ControllableStreamService implements AiStreamService {
  StreamController<StreamChunk>? controller;
  bool cancelled = false;
  int streamCalls = 0;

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
    streamCalls++;
    cancelled = false;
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
  void cancel() {
    cancelled = true;
    controller?.close();
  }

  @override
  void dispose() {
    cancel();
  }
}

class FakeAuthProvider extends ChangeNotifier implements AuthProvider {
  @override
  AuthStatus get status => AuthStatus.authenticated;

  @override
  User? get user => User(
        userId: 'user-1',
        email: 'dev@jinnling.app',
        fullName: 'Test Developer',
        token: 'test-token',
      );

  @override
  String? get error => null;

  @override
  String? get sessionExpiredMessage => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeSettingsProvider extends ChangeNotifier implements SettingsProvider {
  @override
  String get geminiApiKey => '';
  @override
  String get groqApiKey => '';
  @override
  String get openrouterApiKey => '';
  @override
  String get githubApiKey => '';
  @override
  String get mistralApiKey => '';
  @override
  double get temperature => 0.7;
  @override
  double get maxTokens => 2048;
  @override
  int get selectedFont => 0;
  @override
  String get editorFontFamily => 'JetBrains Mono';
  @override
  double get fontSize => 14.0;
  @override
  int get tabSize => 2;
  @override
  bool get wordWrap => true;
  @override
  bool get autoSave => false;
  @override
  bool get minimap => false;
  @override
  bool get vimMode => false;
  @override
  bool get aiSuggestions => false;
  @override
  bool get linting => false;
  @override
  bool get formatOnSave => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakePlanningProvider extends ChangeNotifier implements PlanningProvider {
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

Widget _wrapChatScreen({
  required ChatProvider chatProvider,
  ThemeProvider? themeProvider,
  ThemeMode themeMode = ThemeMode.dark,
  bool disableAnimations = true,
}) {
  final tp = themeProvider ?? ThemeProvider();
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<ThemeProvider>.value(value: tp),
      ChangeNotifierProvider<AuthProvider>.value(value: FakeAuthProvider()),
      ChangeNotifierProvider<SettingsProvider>.value(
        value: FakeSettingsProvider(),
      ),
      ChangeNotifierProvider<PlanningProvider>.value(
        value: FakePlanningProvider(),
      ),
      ChangeNotifierProvider<ChatProvider>(create: (_) => chatProvider),
    ],
    child: MediaQuery(
      data: MediaQueryData(
        size: const Size(900, 800),
        disableAnimations: disableAnimations,
      ),
      child: MaterialApp(
        themeMode: themeMode,
        theme: ThemeData(
          useMaterial3: true,
          brightness: Brightness.light,
          scaffoldBackgroundColor: AppPalette.light.background,
          extensions: const <ThemeExtension<dynamic>>[AppPalette.light],
        ),
        darkTheme: ThemeData(
          useMaterial3: true,
          brightness: Brightness.dark,
          scaffoldBackgroundColor: AppPalette.dark.background,
          extensions: const <ThemeExtension<dynamic>>[AppPalette.dark],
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

  group('ChatScreen & ChatProvider reading-first UI', () {
    testWidgets('streams chunks smoothly with unclosed markdown and shows action bar on finish', (tester) async {
      final streamService = ControllableStreamService();
      final chatProvider = ChatProvider(
        apiService: FakeApiService(),
        streamService: streamService,
        wsService: FakeWebSocketService(),
      );
      final themeProvider = ThemeProvider();
      await themeProvider.setThemeMode(ThemeMode.light);

      await tester.pumpWidget(
        _wrapChatScreen(
          chatProvider: chatProvider,
          themeProvider: themeProvider,
          themeMode: ThemeMode.light,
        ),
      );
      await tester.pump();

      // Empty state shows calm greeting without starter prompt chips
      expect(find.text('Ask me anything...'), findsOneWidget);
      expect(find.byType(ActionChip), findsNothing);

      // Enter text in composer TextField and submit
      final composerField = find.descendant(
        of: find.byType(ChatInput),
        matching: find.byType(TextField),
      );
      await tester.enterText(composerField, 'Write a Dart hello function');
      await tester.pump();
      await tester.tap(find.bySemanticsLabel('Send message'));
      await tester.pump();

      // Thinking indicator + Stop button visible
      expect(find.text('Thinking'), findsOneWidget);
      expect(find.bySemanticsLabel('Stop generating'), findsOneWidget);

      // Stream unclosed bold + unclosed code fence chunks (reveals ~1 word / 90ms)
      streamService.controller!.add(StreamChunk(text: 'Here is **bold', done: false));
      await tester.pump(const Duration(milliseconds: 220));
      expect(find.textContaining('Here is'), findsOneWidget);

      streamService.controller!.add(
        StreamChunk(text: ' guide**\n\n```dart\nvoid hi() {', done: false),
      );
      await tester.pump(const Duration(milliseconds: 900));
      expect(find.text('dart'), findsOneWidget);

      // Finish stream
      streamService.controller!.add(
        StreamChunk(text: '}\n```', done: false),
      );
      streamService.controller!.add(
        StreamChunk(text: '', done: true, messageId: 'ai-1', modelName: 'Gemini'),
      );
      for (var tick = 0; tick < 40 && chatProvider.isStreaming; tick++) {
        await tester.pump(const Duration(milliseconds: 50));
      }

      // Post-stream action bar is now visible
      expect(find.byTooltip('Copy response'), findsOneWidget);
      expect(find.byTooltip('Retry'), findsOneWidget);
      expect(find.byTooltip('Helpful'), findsOneWidget);
      expect(find.byTooltip('Not helpful'), findsOneWidget);
    });

    testWidgets('does not rebuild earlier completed MessageBubbles while streaming chunks', (tester) async {
      final streamService = ControllableStreamService();
      final chatProvider = ChatProvider(
        apiService: FakeApiService(),
        streamService: streamService,
        wsService: FakeWebSocketService(),
      );
      final themeProvider = ThemeProvider();
      await themeProvider.setThemeMode(ThemeMode.dark);

      // Pump first completed turn
      await tester.pumpWidget(
        _wrapChatScreen(
          chatProvider: chatProvider,
          themeProvider: themeProvider,
          themeMode: ThemeMode.dark,
        ),
      );
      await tester.pump();

      await chatProvider.sendMessage(prompt: 'First prompt');
      streamService.controller!.add(StreamChunk(text: 'First reply', done: false));
      streamService.controller!.add(
        StreamChunk(text: '', done: true, messageId: 'ai-done-1'),
      );
      await tester.pump(const Duration(milliseconds: 250));

      // Start second turn
      await chatProvider.sendMessage(prompt: 'Second prompt');
      await tester.pump();

      final listBeforeChunks = tester.widget<ListView>(find.byType(ListView));
      final firstBubbleBeforeChunks = tester
          .element(
            find.byWidgetPredicate(
              (w) => w is MessageBubble && w.message.messageId == 'ai-done-1',
            ),
          )
          .widget;

      // Send multiple chunks into second turn (paced ~1 word / 90ms)
      streamService.controller!.add(StreamChunk(text: 'Chunk 1 ', done: false));
      await tester.pump(const Duration(milliseconds: 220));
      streamService.controller!.add(StreamChunk(text: 'Chunk 2 ', done: false));
      await tester.pump(const Duration(milliseconds: 220));
      streamService.controller!.add(StreamChunk(text: 'Chunk 3', done: false));
      await tester.pump(const Duration(milliseconds: 220));

      // Neither ListView nor completed MessageBubbles rebuilt per chunk
      final listAfterChunks = tester.widget<ListView>(find.byType(ListView));
      final firstBubbleAfterChunks = tester
          .element(
            find.byWidgetPredicate(
              (w) => w is MessageBubble && w.message.messageId == 'ai-done-1',
            ),
          )
          .widget;
      expect(identical(listAfterChunks, listBeforeChunks), isTrue);
      expect(identical(firstBubbleAfterChunks, firstBubbleBeforeChunks), isTrue);
      expect(find.textContaining('Chunk 1 Chunk 2 '), findsOneWidget);

      streamService.controller!.add(StreamChunk(text: '', done: true, messageId: 'ai-done-2'));
      for (var tick = 0; tick < 40 && chatProvider.isStreaming; tick++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(find.textContaining('Chunk 1 Chunk 2 Chunk 3'), findsOneWidget);
    });

    testWidgets('stopping mid-stream preserves partial response and shows action bar', (tester) async {
      final streamService = ControllableStreamService();
      final chatProvider = ChatProvider(
        apiService: FakeApiService(),
        streamService: streamService,
        wsService: FakeWebSocketService(),
      );
      final themeProvider = ThemeProvider();
      await themeProvider.setThemeMode(ThemeMode.dark);

      await tester.pumpWidget(
        _wrapChatScreen(
          chatProvider: chatProvider,
          themeProvider: themeProvider,
          themeMode: ThemeMode.dark,
        ),
      );
      await tester.pump();

      final composerField = find.descendant(
        of: find.byType(ChatInput),
        matching: find.byType(TextField),
      );
      await tester.enterText(composerField, 'Explain streams');
      await tester.pump();
      await tester.tap(find.bySemanticsLabel('Send message'));
      await tester.pump();

      streamService.controller!.add(
        StreamChunk(text: 'Partial explanation kept cleanly.', done: false),
      );
      await tester.pump(const Duration(milliseconds: 180));

      // Tap Stop mid-stream: keeps only already-revealed text and discards unshown buffer
      await tester.tap(find.bySemanticsLabel('Stop generating'));
      await tester.pump(const Duration(milliseconds: 50));

      expect(streamService.cancelled, isTrue);
      expect(chatProvider.isStreaming, isFalse);
      expect(find.textContaining('Partial '), findsOneWidget);
      expect(find.textContaining('cleanly.'), findsNothing);
      expect(find.byTooltip('Copy response'), findsOneWidget);
      expect(find.byTooltip('Retry'), findsOneWidget);
    });

    testWidgets('error state renders offline banner and inline retry recovers cleanly', (tester) async {
      final streamService = ControllableStreamService();
      final chatProvider = ChatProvider(
        apiService: FakeApiService(),
        streamService: streamService,
        wsService: FakeWebSocketService(),
      );
      final themeProvider = ThemeProvider();
      await themeProvider.setThemeMode(ThemeMode.light);

      await tester.pumpWidget(
        _wrapChatScreen(
          chatProvider: chatProvider,
          themeProvider: themeProvider,
          themeMode: ThemeMode.light,
        ),
      );
      await tester.pump();

      await chatProvider.sendMessage(prompt: 'Test retry');
      await tester.pump();

      streamService.controller!.add(
        StreamChunk.error('Connection error: socket closed'),
      );
      await tester.pump(const Duration(milliseconds: 50));

      // Offline banner, fallback message & inline Retry button visible
      expect(find.textContaining('Offline'), findsOneWidget);
      expect(
        find.text("AI can't generate answer, please try later"),
        findsOneWidget,
      );
      expect(find.widgetWithText(OutlinedButton, 'Retry'), findsOneWidget);

      // Tap inline Retry
      await tester.tap(find.widgetWithText(OutlinedButton, 'Retry'));
      await tester.pump();

      expect(streamService.streamCalls, 2);
      streamService.controller!.add(
        StreamChunk(text: 'Recovered successfully.', done: false),
      );
      streamService.controller!.add(
        StreamChunk(text: '', done: true, messageId: 'ai-recovered'),
      );
      await tester.pump(const Duration(milliseconds: 250));

      expect(find.text('Recovered successfully.'), findsOneWidget);
      // Prompt was not duplicated
      expect(find.text('Test retry'), findsOneWidget);
      expect(find.widgetWithText(OutlinedButton, 'Retry'), findsNothing);
    });

    testWidgets('empty AI stream returns fallback message cleanly', (tester) async {
      final streamService = ControllableStreamService();
      final chatProvider = ChatProvider(
        apiService: FakeApiService(),
        streamService: streamService,
        wsService: FakeWebSocketService(),
      );
      final themeProvider = ThemeProvider();
      await themeProvider.setThemeMode(ThemeMode.light);

      await tester.pumpWidget(
        _wrapChatScreen(
          chatProvider: chatProvider,
          themeProvider: themeProvider,
          themeMode: ThemeMode.light,
        ),
      );
      await tester.pump();

      await chatProvider.sendMessage(prompt: 'Empty AI response');
      await tester.pump();

      streamService.controller!.add(
        StreamChunk(text: '', done: true, messageId: 'ai-empty'),
      );
      await tester.pump(const Duration(milliseconds: 50));

      expect(
        find.text("AI can't generate answer, please try later"),
        findsOneWidget,
      );
      expect(find.widgetWithText(OutlinedButton, 'Retry'), findsOneWidget);
    });

    testWidgets('renders Light and Dark themes with expected palette tokens', (tester) async {
      final chatProvider = ChatProvider(
        apiService: FakeApiService(),
        streamService: ControllableStreamService(),
        wsService: FakeWebSocketService(),
      );
      chatProvider.messages.addAll([
        Message.userMessage(
          content: 'User theme check',
          type: 'generate',
          language: 'dart',
        ),
        Message(
          messageId: 'ai-theme-1',
          role: 'ai',
          content: 'Assistant response body',
          type: 'generate',
          language: 'dart',
          timestamp: DateTime.now(),
        ),
      ]);

      // Light mode
      final lightProvider = ThemeProvider();
      await lightProvider.setThemeMode(ThemeMode.light);
      await tester.pumpWidget(
        _wrapChatScreen(
          chatProvider: chatProvider,
          themeProvider: lightProvider,
          themeMode: ThemeMode.light,
        ),
      );
      await tester.pump();

      final lightScaffold = tester.widget<Scaffold>(find.byType(Scaffold).first);
      expect(lightScaffold.backgroundColor, AppPalette.light.background);

      // Dark mode (pump past MaterialApp's AnimatedTheme duration)
      final darkProvider = ThemeProvider();
      await darkProvider.setThemeMode(ThemeMode.dark);
      await tester.pumpWidget(
        _wrapChatScreen(
          chatProvider: chatProvider,
          themeProvider: darkProvider,
          themeMode: ThemeMode.dark,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      final darkScaffold = tester.widget<Scaffold>(find.byType(Scaffold).first);
      expect(darkScaffold.backgroundColor, AppPalette.dark.background);
    });
  });

  group('Inside-composer attachments & redesigned secondary screens', () {
    testWidgets(
      'FileUploadBar renders inside ChatInput with progress, ready metadata, and dismiss',
      (tester) async {
        final chatProvider = ChatProvider(
          apiService: FakeApiService(),
          streamService: ControllableStreamService(),
          wsService: FakeWebSocketService(),
        );
        chatProvider.selectedFiles.addAll([
          AppFile(
            fileId: 'file-up',
            fileName: 'spec.pdf',
            language: 'pdf',
            size: 102400,
            status: FileUploadStatus.uploading,
            progress: 0.42,
          ),
          AppFile(
            fileId: 'file-ok',
            fileName: 'main.dart',
            language: 'dart',
            size: 2048,
            status: FileUploadStatus.ready,
            progress: 1.0,
          ),
        ]);

        await tester.pumpWidget(
          _wrapChatScreen(
            chatProvider: chatProvider,
            themeMode: ThemeMode.light,
          ),
        );
        await tester.pump();

        final uploadBarFinder = find.descendant(
          of: find.byType(ChatInput),
          matching: find.byType(FileUploadBar),
        );
        expect(uploadBarFinder, findsOneWidget);
        expect(find.text('spec.pdf'), findsOneWidget);
        expect(find.text('Uploading · 42%'), findsOneWidget);
        expect(find.text('main.dart'), findsOneWidget);
        expect(find.text('DART · 2.0 KB'), findsOneWidget);
        final progressBars = find.descendant(
          of: uploadBarFinder,
          matching: find.byType(LinearProgressIndicator),
        );
        expect(progressBars, findsNWidgets(2));
        final opacities = tester
            .widgetList<AnimatedOpacity>(
              find.descendant(
                of: uploadBarFinder,
                matching: find.byType(AnimatedOpacity),
              ),
            )
            .map((w) => w.opacity)
            .toList();
        expect(opacities, containsAll(<double>[1.0, 0.0]));

        await tester.tap(find.byTooltip('Remove spec.pdf'));
        await tester.pump();
        expect(chatProvider.selectedFiles.length, 1);
        expect(chatProvider.selectedFiles.first.fileId, 'file-ok');
      },
    );

    testWidgets(
      'AttachmentButton opens responsive menu with Scan workspace and has no counter badge',
      (tester) async {
        var scanTapped = false;

        Widget buildHarness(double width) {
          return MaterialApp(
            theme: ThemeData(
              useMaterial3: true,
              brightness: Brightness.light,
              extensions: const <ThemeExtension<dynamic>>[AppPalette.light],
            ),
            home: MediaQuery(
              data: MediaQueryData(size: Size(width, 800)),
              child: Scaffold(
                body: Center(
                  child: AttachmentButton(
                    onFilesSelected: (_) {},
                    onScanWorkspace: () => scanTapped = true,
                    isDark: false,
                  ),
                ),
              ),
            ),
          );
        }

        // Mobile viewport -> bottom sheet
        await tester.pumpWidget(buildHarness(420));
        expect(find.byIcon(Icons.add_rounded), findsOneWidget);
        expect(find.text('1'), findsNothing);

        await tester.tap(find.byType(AttachmentButton));
        await tester.pumpAndSettle();

        expect(find.text('Upload file'), findsOneWidget);
        expect(find.text('Upload image'), findsOneWidget);
        expect(find.text('Scan workspace'), findsOneWidget);

        await tester.tap(find.text('Scan workspace'));
        await tester.pumpAndSettle();
        expect(scanTapped, isTrue);

        // Wide viewport -> popover menu
        scanTapped = false;
        await tester.pumpWidget(buildHarness(900));
        await tester.tap(find.byType(AttachmentButton));
        await tester.pumpAndSettle();

        expect(find.text('Scan workspace'), findsOneWidget);
        await tester.tap(find.text('Scan workspace'));
        await tester.pumpAndSettle();
        expect(scanTapped, isTrue);
      },
    );

    testWidgets(
      'SettingsScreen and HistoryScreen align with Light and Dark AppPalette',
      (tester) async {
        Widget wrapPage(Widget child, ThemeMode mode) {
          return MultiProvider(
            providers: [
              ChangeNotifierProvider<ThemeProvider>(create: (_) => ThemeProvider()),
              ChangeNotifierProvider<AuthProvider>.value(value: FakeAuthProvider()),
              ChangeNotifierProvider<SettingsProvider>.value(
                value: FakeSettingsProvider(),
              ),
              ChangeNotifierProvider<ChatProvider>(
                create: (_) => ChatProvider(
                  apiService: FakeApiService(),
                  streamService: ControllableStreamService(),
                  wsService: FakeWebSocketService(),
                ),
              ),
            ],
            child: MaterialApp(
              themeMode: mode,
              theme: ThemeData(
                useMaterial3: true,
                brightness: Brightness.light,
                scaffoldBackgroundColor: AppPalette.light.background,
                extensions: const <ThemeExtension<dynamic>>[AppPalette.light],
              ),
              darkTheme: ThemeData(
                useMaterial3: true,
                brightness: Brightness.dark,
                scaffoldBackgroundColor: AppPalette.dark.background,
                extensions: const <ThemeExtension<dynamic>>[AppPalette.dark],
              ),
              home: child,
            ),
          );
        }

        // SettingsScreen Light & Dark
        await tester.pumpWidget(wrapPage(const SettingsScreen(), ThemeMode.light));
        await tester.pump();
        expect(find.text('Settings'), findsOneWidget);
        expect(find.text('Test Developer'), findsOneWidget);
        expect(
          tester.widget<Scaffold>(find.byType(Scaffold).first).backgroundColor,
          AppPalette.light.background,
        );

        await tester.pumpWidget(wrapPage(const SettingsScreen(), ThemeMode.dark));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(
          tester.widget<Scaffold>(find.byType(Scaffold).first).backgroundColor,
          AppPalette.dark.background,
        );

        // HistoryScreen Light & Dark
        await tester.pumpWidget(wrapPage(const HistoryScreen(), ThemeMode.light));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('History'), findsOneWidget);
        expect(find.text('No conversations yet'), findsOneWidget);
        expect(
          tester.widget<Scaffold>(find.byType(Scaffold).first).backgroundColor,
          AppPalette.light.background,
        );

        await tester.pumpWidget(wrapPage(const HistoryScreen(), ThemeMode.dark));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(
          tester.widget<Scaffold>(find.byType(Scaffold).first).backgroundColor,
          AppPalette.dark.background,
        );
      },
    );

    test('parseServerTimestamp converts naive UTC timestamps to local time', () {
      final parsed = parseServerTimestamp('2026-12-17T05:30:00');
      expect(parsed, DateTime.utc(2026, 12, 17, 5, 30, 0).toLocal());
      expect(parsed.isUtc, isFalse);

      final chat = Chat.fromJson({
        'chat_id': 'c1',
        'title': 'Refactor',
        'created_at': '2026-12-17T05:30:00',
        'updated_at': '2026-12-17T05:30:00',
        'message_count': 2,
      });
      expect(chat.updatedAt, DateTime.utc(2026, 12, 17, 5, 30, 0).toLocal());
    });

    testWidgets('ChatListTile invokes onDelete on long press', (tester) async {
      var deleted = false;
      final chat = Chat(
        chatId: 'chat-lp-1',
        title: 'Refactor for readability',
        createdAt: DateTime.now(),
        updatedAt: DateTime.now(),
        messageCount: 1,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.light().copyWith(extensions: const [AppPalette.light]),
          home: Scaffold(
            body: ChatListTile(
              chat: chat,
              isSelected: false,
              isDark: false,
              onTap: () {},
              onDelete: () => deleted = true,
            ),
          ),
        ),
      );

      await tester.longPress(find.text('Refactor for readability'));
      await tester.pump();
      expect(deleted, isTrue);
    });
  });
}