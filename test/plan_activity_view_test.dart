import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:provider/provider.dart';
import 'package:jinnling/models/message.dart';
import 'package:jinnling/models/plan_model.dart';
import 'package:jinnling/providers/auth_provider.dart';
import 'package:jinnling/providers/chat_provider.dart';
import 'package:jinnling/providers/planning_provider.dart';
import 'package:jinnling/theme/app_palette.dart';
import 'package:jinnling/widgets/chat_input.dart';
import 'package:jinnling/widgets/message_bubble.dart';
import 'package:jinnling/widgets/plan_questions_sheet.dart';

void main() {
  late Directory tempDir;
  late PlanningProvider pp;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('jinnling_activity_test_');
    Hive.init(tempDir.path);
    pp = PlanningProvider();
    await pp.ready;
  });

  tearDownAll(() async {
    pp.dispose();
    await Hive.close();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  Widget wrap(Widget child, ChatProvider cp, PlanningProvider pp, AuthProvider ap,
      {Size size = const Size(360, 740), double keyboardInset = 0}) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider<ChatProvider>.value(value: cp),
        ChangeNotifierProvider<PlanningProvider>.value(value: pp),
        ChangeNotifierProvider<AuthProvider>.value(value: ap),
      ],
      child: MaterialApp(
        theme: ThemeData(
          useMaterial3: true,
          brightness: Brightness.dark,
          extensions: const <ThemeExtension<dynamic>>[AppPalette.dark],
        ),
        home: MediaQuery(
          data: MediaQueryData(
            size: size,
            viewInsets: EdgeInsets.only(bottom: keyboardInset),
          ),
          child: Scaffold(body: child),
        ),
      ),
    );
  }

  testWidgets('questions sheet fits 360px with keyboard open', (tester) async {
    final cp = ChatProvider();
    final ap = AuthProvider();
    addTearDown(() {
      cp.dispose();
      ap.dispose();
    });

    await tester.pumpWidget(
      wrap(
        Builder(
          builder: (ctx) => ElevatedButton(
            onPressed: () => showPlanQuestionsSheet(ctx, questions: const [
              'What platforms should the chat app target (iOS, Android, Web)?',
              'Will it need real-time backend sync or local storage?',
            ]),
            child: const Text('Open'),
          ),
        ),
        cp, pp, ap,
        size: const Size(360, 740),
        keyboardInset: 300,
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    expect(find.text('Skip'), findsOneWidget);
    expect(find.text('Generate plan'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('ordered reply blocks handle 0, 1, 10 files, long names, failure, 360px & desktop',
      (tester) async {
    final cp = ChatProvider();
    final ap = AuthProvider();
    addTearDown(() {
      pp.setCurrentPlan(PlanModel.fromJson({
        'id': 'prun',
        'title': 'Idle',
        'goal': 'Idle',
        'run_state': 'completed',
        'steps': const [],
      }));
      cp.dispose();
      ap.dispose();
    });

    for (final size in const [Size(360, 740), Size(1280, 720)]) {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      // 0 files (done) -> no file cards, no Download all, says Not verified
      final msg0 = Message(
        messageId: 'm0',
        role: 'ai',
        content: 'Plan: Zero Files',
        type: 'generate',
        language: 'python',
        timestamp: DateTime.now(),
        planData: {
          'id': 'p0',
          'title': 'Zero Files',
          'goal': 'Explain architecture only',
          'run_state': 'completed',
          'elapsed_s': 4,
          'summary': 'Completed 1 step · 4s',
          'steps': [
            {'id': 's1', 'title': 'Draft summary', 'status': 'done'},
          ],
          'files': [],
          'checks': [],
        },
      );
      await tester.pumpWidget(
        wrap(SingleChildScrollView(child: MessageBubble(message: msg0, isDark: true)), cp, pp, ap, size: size),
      );
      await tester.pump();
      expect(find.text('Completed 1 step · 4s'), findsOneWidget);
      expect(find.text('Download all'), findsNothing);
      expect(find.textContaining('Not verified'), findsOneWidget);
      expect(tester.takeException(), isNull, reason: '0 files overflow at $size');

      // 1 file -> 1 card, NO Download all
      final msg1 = Message(
        messageId: 'm1',
        role: 'ai',
        content: 'Plan: One File',
        type: 'generate',
        language: 'python',
        timestamp: DateTime.now(),
        planData: {
          'id': 'p1',
          'title': 'One File',
          'goal': 'Create prompt file',
          'run_state': 'completed',
          'elapsed_s': 8,
          'summary': 'Completed 1 step · 8s',
          'steps': [
            {'id': 's1', 'title': 'Write prompt', 'status': 'done'},
          ],
          'files': [
            {'path': '1_ui_prompt.md', 'badge': 'new', 'size': 40, 'content': '# UI'},
          ],
        },
      );
      await tester.pumpWidget(
        wrap(SingleChildScrollView(child: MessageBubble(message: msg1, isDark: true)), cp, pp, ap, size: size),
      );
      await tester.pump();
      expect(find.text('1 ui prompt'), findsOneWidget);
      expect(find.text('Document · MD'), findsOneWidget);
      expect(find.text('Download all'), findsNothing);
      expect(tester.takeException(), isNull, reason: '1 file overflow at $size');

      // 10 files with very long file name -> shows Download all, zero overflow
      final tenFiles = List.generate(
        10,
        (i) => {
          'path': i == 0
              ? 'very_long_nested_directory_with_extremely_descriptive_component_name_${i}_implementation.dart'
              : 'file_$i.py',
          'badge': 'new',
          'size': 20,
          'content': 'x = $i',
        },
      );
      final msg10 = Message(
        messageId: 'm10',
        role: 'ai',
        content: 'Plan: Ten Files',
        type: 'generate',
        language: 'python',
        timestamp: DateTime.now(),
        planData: {
          'id': 'p10',
          'title': 'Ten Files',
          'goal': 'Generate 10 files',
          'run_state': 'completed',
          'elapsed_s': 22,
          'summary': 'Completed 2 steps · 22s',
          'steps': [
            {'id': 's1', 'title': 'Generate files', 'status': 'done'},
          ],
          'files': tenFiles,
        },
      );
      await tester.pumpWidget(
        wrap(SingleChildScrollView(child: MessageBubble(message: msg10, isDark: true)), cp, pp, ap, size: size),
      );
      await tester.pump();
      expect(find.text('Download all'), findsOneWidget);
      expect(tester.takeException(), isNull, reason: '10 files overflow at $size');

      // Failed step -> activity group stays OPEN in red, tap reveals error
      final msgFail = Message(
        messageId: 'mf',
        role: 'ai',
        content: 'Plan: Failed',
        type: 'generate',
        language: 'python',
        timestamp: DateTime.now(),
        planData: {
          'id': 'pf',
          'title': 'Failed Run',
          'goal': 'Build failing module',
          'run_state': 'completed_with_issues',
          'elapsed_s': 15,
          'steps': [
            {'id': 's1', 'title': 'Compile app', 'status': 'failed', 'error': 'SyntaxError line 4'},
          ],
          'files': [],
        },
      );
      await tester.pumpWidget(
        wrap(SingleChildScrollView(child: MessageBubble(message: msgFail, isDark: true)), cp, pp, ap, size: size),
      );
      await tester.pump();
      expect(find.text('Failed: Compile app'), findsOneWidget);
      await tester.tap(find.text('Failed: Compile app'));
      await tester.pump();
      expect(find.text('SyntaxError line 4'), findsOneWidget);
      expect(tester.takeException(), isNull, reason: 'Failed step overflow at $size');

      // Draft review + Deep visible when toggle OFF + Stop button in ChatInput
      pp.setCurrentPlan(PlanModel.fromJson({
        'id': 'prun',
        'title': 'Active Run',
        'goal': 'Build',
        'run_state': 'running',
        'steps': [{'id': 's1', 'title': 'Working', 'status': 'running'}],
      }));
      await tester.pumpWidget(
        wrap(
          ChatInput(
            mode: 'generate',
            isStreaming: false,
            onStop: () {},
            onToggleTerminal: () {},
            onToggleWeb: () {},
            isTerminalOpen: false,
            isWebOpen: false,
            onSend: ({required prompt, code = '', error = ''}) {},
          ),
          cp, pp, ap,
          size: size,
        ),
      );
      await tester.pump();
      expect(find.byIcon(Icons.stop_rounded), findsOneWidget);
      expect(tester.takeException(), isNull, reason: 'Composer Stop overflow at $size');
      pp.setCurrentPlan(PlanModel.fromJson({
        'id': 'prun',
        'title': 'Active Run',
        'goal': 'Build',
        'run_state': 'completed',
        'steps': const [],
      }));

      cp.setModes(deep: false);
      final deepMsg = Message(
        messageId: 'md',
        role: 'ai',
        content: 'Deep answer',
        type: 'generate',
        language: 'python',
        timestamp: DateTime.now(),
        modes: const ['deep'],
        agentStatuses: const [{'role': 'coder', 'state': 'done'}],
      );
      await tester.pumpWidget(
        wrap(SingleChildScrollView(child: MessageBubble(message: deepMsg, isDark: true)), cp, pp, ap, size: size),
      );
      await tester.pump();
      expect(find.textContaining('Deep roles'), findsOneWidget);
      expect(tester.takeException(), isNull, reason: 'Deep off overflow at $size');
    }
  });
}
