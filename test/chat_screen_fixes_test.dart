import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jinnling/models/agent_status.dart';
import 'package:jinnling/models/app_file.dart';
import 'package:jinnling/models/chat.dart';
import 'package:jinnling/models/message.dart';
import 'package:jinnling/models/plan_model.dart';
import 'package:jinnling/services/auth_service.dart';
import 'package:jinnling/providers/agent_status_provider.dart';
import 'package:jinnling/providers/auth_provider.dart';
import 'package:jinnling/providers/chat_provider.dart';
import 'package:jinnling/providers/orchestration_provider.dart';
import 'package:jinnling/providers/planning_provider.dart';
import 'package:jinnling/providers/settings_provider.dart';
import 'package:jinnling/screens/chat_screen.dart';
import 'package:jinnling/theme/app_palette.dart';
import 'package:jinnling/widgets/chat_input.dart';
import 'package:provider/provider.dart';

class _FakeAuth extends ChangeNotifier implements AuthProvider {
  @override
  User? get user => User(
        userId: 'u1',
        email: 'dev@jinnling.app',
        fullName: 'Dev',
        token: 'tok',
      );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeSettings extends ChangeNotifier implements SettingsProvider {
  @override
  String get geminiApiKey => '';
  @override
  String get groqApiKey => '';
  @override
  double get temperature => 0.7;
  @override
  double get maxTokens => 1024;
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

class _FakeAgentStatus extends ChangeNotifier implements AgentStatusProvider {
  int fetchCalls = 0;

  @override
  AgentStatus? get status => null;
  @override
  bool get isLoading => false;
  @override
  String? get error => 'network down';
  @override
  String? get modelFallbackNotice => null;
  @override
  List<AgentModelOption> get allowedModelOptions => const [];
  @override
  AgentModelOption? get selectedModelOption => null;

  @override
  Future<void> fetchStatus({bool silent = false}) async {
    fetchCalls++;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _SpyOrch extends ChangeNotifier implements OrchestrationProvider {
  int starts = 0;
  int stops = 0;

  @override
  void startPolling() => starts++;
  @override
  void stopPolling() => stops++;
  @override
  int get totalOrchestrations => 0;
  @override
  int get totalAgentCalls => 0;
  @override
  int get blocked => 0;
  @override
  int get clean => 0;
  @override
  int get flagged => 0;
  @override
  int get totalScanned => 0;
  @override
  List<dynamic> get approvals => const [];
  @override
  Map<String, dynamic> get auditData => const {};
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _SpyChat extends ChangeNotifier implements ChatProvider {
  int sendMessageCalls = 0;
  int openChatCalls = 0;
  int loadMessagesCalls = 0;
  int loadChatsCalls = 0;
  int clearPlaceholderCalls = 0;
  int clearFilesCalls = 0;
  String? activeChatId = 'c1';
  bool missionMode = true;
  bool throwOnReload = false;
  List<AppFile> files = [
    AppFile(fileId: 'f1', fileName: 'spec.pdf', language: 'pdf', size: 100),
  ];

  @override
  bool get isMissionMode => missionMode;
  @override
  bool get isWebMode => false;
  @override
  bool get isStreaming => false;
  @override
  bool get isLoading => false;
  @override
  bool get isUploading => false;
  @override
  bool get isOffline => false;
  @override
  bool get isBusy => false;
  @override
  bool get isRateLimited => false;
  @override
  bool get isLimitReached => false;
  @override
  bool get deepAvailable => true;
  @override
  bool get deepDisabled => false;
  @override
  bool get webSearchEnabled => false;
  @override
  bool get isSessionExpired => false;
  @override
  bool get isOrchestrating => false;
  @override
  bool get useParallelOrchestration => false;
  @override
  String get selectedMode => 'plan';
  @override
  String get searchQuery => '';
  @override
  String get latestCode => '';
  @override
  String get latestLanguage => 'python';
  @override
  int get rateLimitSecondsRemaining => 0;
  @override
  int get rateLimitRemainingSeconds => 0;
  @override
  List<Map<String, dynamic>> get collections => const [];
  @override
  Set<String> get activeCollectionIds => const {};
  @override
  String get limitCountdownLabel => '';
  @override
  DateTime? get limitResetAt => null;
  @override
  String? get currentChatId => activeChatId;
  @override
  String? get streamingMessageId => null;
  @override
  String? get errorMessage => null;
  @override
  Map<String, dynamic>? get activeApproval => null;
  @override
  int get messagesVersion => 0;
  @override
  List<Chat> get filteredChats => const [];
  @override
  List<Message> get messages => const [];
  @override
  List<AppFile> get selectedFiles => files;
  @override
  final ValueNotifier<String> streamingText = ValueNotifier<String>('');
  @override
  void setLanguage(String lang) {}
  @override
  void toggleMissionMode() {}
  @override
  void toggleParallelOrchestration() {}
  @override
  void toggleWebSearch() {}
  @override
  void removeFile(String id) {}
  @override
  void removeCollectionId(String id) {}
  @override
  void toggleCollectionId(String id) {}
  @override
  void retryUpload(String id) {}
  @override
  void clearError() {}

  @override
  Future<void> initialize() async {}
  @override
  void beginPlanDraftPlaceholder(String prompt) {}
  @override
  void updatePlanDraftStages(List<Map<String, String>> stages) {}
  @override
  void clearPlanDraftPlaceholder({bool removeUserMessage = false}) {
    clearPlaceholderCalls++;
  }
  @override
  void clearFiles() {
    clearFilesCalls++;
    files = [];
    notifyListeners();
  }
  @override
  void setWebMode(bool v) {}
  @override
  void toggleWebMode() {}
  @override
  void stopStreaming() {}
  @override
  Future<void> openChat(String chatId) async {
    openChatCalls++;
    if (throwOnReload) throw Exception('reload failed');
    activeChatId = chatId;
  }
  @override
  Future<void> loadMessages(String chatId) async {
    loadMessagesCalls++;
    if (throwOnReload) throw Exception('reload failed');
  }
  @override
  Future<void> loadChats() async {
    loadChatsCalls++;
    if (throwOnReload) throw Exception('reload failed');
  }
  @override
  Future<void> sendMessage({
    required String prompt,
    String code = '',
    String error = '',
    double? temperature,
    int? maxTokens,
    Map<String, String>? customApiKeys,
  }) async {
    sendMessageCalls++;
  }
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakePlanning extends ChangeNotifier implements PlanningProvider {
  int generateCalls = 0;
  Completer<void>? pendingGenerate;
  bool shouldFail = false;
  PlanModel? plan;

  @override
  bool get isRunning => false;
  @override
  PlanModel? get currentPlan => plan;

  @override
  Future<List<String>> fetchQuestions(
    String prompt,
    String userId,
    String? token, {
    String? chatId,
  }) async =>
      const [];

  @override
  Future<void> generatePlan(
    String prompt,
    String userId,
    String? token, {
    String? chatId,
    Map<String, String>? answers,
  }) async {
    generateCalls++;
    if (pendingGenerate != null) await pendingGenerate!.future;
    if (shouldFail) throw Exception('plan failed');
  }

  @override
  void dismissQuestions() {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Widget _wrap({
  required _SpyChat chat,
  required _FakePlanning planning,
  required _FakeAgentStatus agent,
  required _SpyOrch orch,
}) {
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AuthProvider>.value(value: _FakeAuth()),
      ChangeNotifierProvider<SettingsProvider>.value(value: _FakeSettings()),
      ChangeNotifierProvider<AgentStatusProvider>.value(value: agent),
      ChangeNotifierProvider<OrchestrationProvider>.value(value: orch),
      ChangeNotifierProvider<ChatProvider>.value(value: chat),
      ChangeNotifierProvider<PlanningProvider>.value(value: planning),
    ],
    child: MaterialApp(
      theme: ThemeData.dark().copyWith(extensions: const [AppPalette.dark]),
      home: const ChatScreen(),
    ),
  );
}

void main() {
  testWidgets('plan error clears placeholder, shows Retry, clears file, and never sends normal chat', (tester) async {
    final chat = _SpyChat();
    final planning = _FakePlanning()..shouldFail = true;
    final agent = _FakeAgentStatus();
    final orch = _SpyOrch();

    await tester.pumpWidget(_wrap(chat: chat, planning: planning, agent: agent, orch: orch));
    await tester.pump();

    expect(find.text('How can I help you?'), findsOneWidget);
    // Failed AgentStatusProvider must not trigger repeated fetchStatus loops.
    expect(agent.fetchCalls, 0);

    final field = find.descendant(of: find.byType(ChatInput), matching: find.byType(TextField));
    await tester.enterText(field, 'Build API');
    await tester.pump();
    await tester.tap(find.bySemanticsLabel('Send message'));
    await tester.pump();
    await tester.pump();

    expect(planning.generateCalls, 1);
    expect(chat.sendMessageCalls, 0);
    expect(chat.clearPlaceholderCalls, 1);
    expect(chat.clearFilesCalls, 1);
    expect(find.text('Retry'), findsOneWidget);
  });

  testWidgets('plan reload failure never resends and switching chats skips openChat', (tester) async {
    final chat = _SpyChat()..throwOnReload = true;
    final pending = Completer<void>();
    final planning = _FakePlanning()
      ..pendingGenerate = pending
      ..plan = PlanModel.fromJson({
        'id': 'p1',
        'chat_id': 'c_new',
        'title': 'Plan',
        'goal': 'Goal',
        'run_state': 'draft',
        'steps': const [],
      });
    final agent = _FakeAgentStatus();
    final orch = _SpyOrch();

    await tester.pumpWidget(_wrap(chat: chat, planning: planning, agent: agent, orch: orch));
    await tester.pump();

    final field = find.descendant(of: find.byType(ChatInput), matching: find.byType(TextField));
    await tester.enterText(field, 'Build app');
    await tester.pump();
    await tester.tap(find.bySemanticsLabel('Send message'));
    await tester.pump();

    // Repeat send while planning is blocked.
    await tester.enterText(field, 'Second send');
    await tester.pump();
    await tester.tap(find.bySemanticsLabel('Send message'));
    await tester.pump();
    expect(planning.generateCalls, 1);

    // Finish plan while still on origin chat -> reload throws, still never resends.
    pending.complete();
    await tester.pump();
    await tester.pump();
    expect(chat.openChatCalls, 1);
    expect(chat.sendMessageCalls, 0);

    // User moves away while planning -> must not switch back to c_new.
    final pending2 = Completer<void>();
    planning.pendingGenerate = pending2;
    await tester.enterText(field, 'Build again');
    await tester.pump();
    await tester.tap(find.bySemanticsLabel('Send message'));
    await tester.pump();
    chat.activeChatId = 'c_other';
    pending2.complete();
    await tester.pump();
    await tester.pump();
    expect(chat.openChatCalls, 1);
  });

  testWidgets('RightCockpitPanel stops telemetry polling when closed and supports mobile close', (tester) async {
    final orch = _SpyOrch();
    final chat = _SpyChat();
    bool closed = false;

    Widget buildPanel(bool active) => MultiProvider(
          providers: [
            ChangeNotifierProvider<OrchestrationProvider>.value(value: orch),
            ChangeNotifierProvider<ChatProvider>.value(value: chat),
            ChangeNotifierProvider<SettingsProvider>.value(value: _FakeSettings()),
          ],
          child: MaterialApp(
            theme: ThemeData.dark().copyWith(extensions: const [AppPalette.dark]),
            home: Scaffold(
              body: RightCockpitPanel(
                code: 'print(1)',
                language: 'python',
                isDark: true,
                isActive: active,
                onClose: () => closed = true,
              ),
            ),
          ),
        );

    await tester.pumpWidget(buildPanel(false));
    expect(orch.starts, 0);

    await tester.tap(find.text('Telemetry'));
    await tester.pumpAndSettle();
    expect(orch.starts, 0);

    await tester.pumpWidget(buildPanel(true));
    await tester.pumpAndSettle();
    expect(orch.starts, 1);

    await tester.pumpWidget(buildPanel(false));
    await tester.pumpAndSettle();
    expect(orch.stops, greaterThanOrEqualTo(1));

    await tester.tap(find.byTooltip('Close panel'));
    expect(closed, isTrue);
  });
}
