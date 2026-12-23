import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:provider/provider.dart';
import 'package:jinnling/models/plan_model.dart';
import 'package:jinnling/providers/auth_provider.dart';
import 'package:jinnling/providers/chat_provider.dart';
import 'package:jinnling/providers/planning_provider.dart';
import 'package:jinnling/widgets/planning_timeline.dart';

void main() {
  late Directory tempDir;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('jinnling_plan_ui_test_');
    Hive.init(tempDir.path);
  });

  tearDownAll(() async {
    await Hive.close();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  test('PlanModel JSON round-trip preserves all step states and run states', () {
    final original = PlanModel.fromJson({
      'id': 'p1',
      'run_id': 'r1',
      'title': 'Sample App',
      'goal': 'Build sample app',
      'success_criteria': ['Passes syntax'],
      'run_state': 'completed_with_issues',
      'summary': 'Completed with issues · 2 steps · 1 retry · 12s',
      'run_instructions': 'python app.py',
      'elapsed_s': 12.4,
      'retry_count': 1,
      'seq': 7,
      'steps': [
        {'id': 's1', 'title': 'A', 'description': '', 'status': 'done', 'expected_files': ['a.py']},
        {'id': 's2', 'title': 'B', 'description': '', 'status': 'retrying', 'depends_on': ['s1']},
        {'id': 's3', 'title': 'C', 'description': '', 'status': 'skipped'},
        {'id': 's4', 'title': 'D', 'description': '', 'status': 'failed', 'error': 'boom'},
      ],
      'files': [
        {'path': 'a.py', 'badge': 'modified', 'size': 42, 'diff': '+print(1)'},
      ],
      'checks': [
        {'type': 'syntax', 'path': 'a.py', 'status': 'passed', 'detail': 'ok'},
      ],
    });

    expect(original.runState, PlanRunState.completedWithIssues);
    expect(original.steps[0].status, PlanStepStatus.completed);
    expect(original.steps[0].status.wireValue, 'done');
    expect(original.steps[1].status, PlanStepStatus.retrying);
    expect(original.steps[2].status, PlanStepStatus.skipped);
    expect(original.steps[3].status, PlanStepStatus.failed);
    expect(original.files.first.badge, 'modified');

    final encoded = original.toJson();
    expect(encoded['run_state'], 'completed_with_issues');
    expect((encoded['steps'] as List)[0]['status'], 'done');
  });

  test('PlanningProvider rejects dependency cycles and invalid step order', () async {
    final pp = PlanningProvider();
    await pp.ready;

    final cycleError = pp.validateStepOrder([
      PlanStep(id: 'a', title: 'A', description: '', dependsOn: const ['b']),
      PlanStep(id: 'b', title: 'B', description: '', dependsOn: const ['a']),
    ]);
    expect(cycleError, contains('cycle'));

    final orderError = pp.validateStepOrder([
      PlanStep(id: 'b', title: 'B', description: '', dependsOn: const ['a']),
      PlanStep(id: 'a', title: 'A', description: ''),
    ]);
    expect(orderError, contains('must stay after'));

    final selfError = pp.validateStepOrder([
      PlanStep(id: 'a', title: 'A', description: '', dependsOn: const ['a']),
    ]);
    expect(selfError, contains('itself'));

    pp.dispose();
  });

  testWidgets('PlanningTimeline renders desktop split, paused card, and finished summary with zero overflow', (tester) async {
    final pp = PlanningProvider();
    await pp.ready;
    final cp = ChatProvider();
    final ap = AuthProvider();
    cp.setModes(plan: true);

    pp.setCurrentPlan(PlanModel.fromJson({
      'id': 'plan_ui_1',
      'title': 'Weather CLI',
      'goal': 'Build weather CLI',
      'run_state': 'paused',
      'elapsed_s': 9,
      'paused_info': {
        'step_id': 's1',
        'tried': ['Attempt 1: write parser (Syntax error)'],
        'why_failed': 'SyntaxError at line 1',
        'what_needed': 'Edit step or retry.',
      },
      'steps': [
        {
          'id': 's1',
          'title': 'Create CLI',
          'description': 'Parse arguments and print forecast',
          'status': 'failed',
          'role': 'coder',
          'error': 'SyntaxError at line 1',
        },
      ],
      'files': [
        {
          'id': 'f1',
          'path': 'cli.py',
          'badge': 'new',
          'size': 20,
          'content': 'print("weather")\n',
          'diff': '',
        },
      ],
    }));

    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<PlanningProvider>.value(value: pp),
          ChangeNotifierProvider<ChatProvider>.value(value: cp),
          ChangeNotifierProvider<AuthProvider>.value(value: ap),
        ],
        child: const MaterialApp(
          home: Scaffold(body: PlanningTimeline()),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Weather CLI'), findsOneWidget);
    expect(find.text('Paused — needs your input'), findsOneWidget);
    expect(find.text('Files (1)'), findsOneWidget);
    expect(find.text('cli.py'), findsWidgets);
    expect(tester.takeException(), isNull);

    // Narrow mobile layout switches to Steps | Files tabs with zero overflow
    tester.view.physicalSize = const Size(420, 760);
    await tester.pump();
    expect(find.text('Steps'), findsOneWidget);
    expect(find.text('Files'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // Finished state collapses steps into one summary row
    pp.setCurrentPlan(PlanModel.fromJson({
      'id': 'plan_ui_2',
      'title': 'Done App',
      'goal': 'Build done app',
      'run_state': 'completed',
      'summary': 'Completed · 2 steps · 1 retry · 14s',
      'elapsed_s': 14,
      'run_instructions': 'python main.py',
      'steps': [
        {'id': 's1', 'title': 'Hidden Step', 'description': '', 'status': 'done'},
      ],
    }));
    await tester.pump();
    expect(find.text('Completed · 2 steps · 1 retry · 14s'), findsOneWidget);
    expect(find.text('Hidden Step'), findsNothing);
    expect(find.text('Run instructions: python main.py'), findsOneWidget);

    await tester.tap(find.text('Completed · 2 steps · 1 retry · 14s'));
    await tester.pump();
    expect(find.text('Hidden Step'), findsOneWidget);
    expect(tester.takeException(), isNull);

    pp.dispose();
    cp.dispose();
    ap.dispose();
  });
}
