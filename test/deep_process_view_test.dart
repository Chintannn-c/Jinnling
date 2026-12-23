import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jinnling/theme/app_palette.dart';
import 'package:jinnling/widgets/deep_process_view.dart';

void main() {
  Widget wrap(Widget child, {Size size = const Size(360, 740), bool disableAnimations = false}) {
    return MediaQuery(
      data: MediaQueryData(size: size, disableAnimations: disableAnimations),
      child: MaterialApp(
        theme: ThemeData(
          useMaterial3: true,
          brightness: Brightness.dark,
          extensions: const <ThemeExtension<dynamic>>[AppPalette.dark],
        ),
        home: Scaffold(body: Padding(padding: const EdgeInsets.all(16), child: child)),
      ),
    );
  }

  testWidgets('streaming DeepProcessView opens live Summary bottom sheet on 360px', (tester) async {
    tester.view.physicalSize = const Size(360, 740);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    final live = ValueNotifier<List<Map<String, String>>>([
      {
        'role': 'analyzer',
        'state': 'done',
        'detail': 'Task: code · Selected: Coder, Reviewer',
      },
      {
        'role': 'coder',
        'state': 'working',
        'detail': 'Processing as Coder via gemini-2.5-flash',
      },
      {
        'role': 'reviewer',
        'state': 'waiting',
        'detail': 'Queued (gemini-2.5-flash)',
      },
    ]);
    addTearDown(live.dispose);

    await tester.pumpWidget(
      wrap(
        ValueListenableBuilder<List<Map<String, String>>>(
          valueListenable: live,
          builder: (_, roles, _) => DeepProcessView(
            roles: roles,
            liveRoles: live,
            isStreaming: true,
          ),
        ),
        size: const Size(360, 740),
        disableAnimations: true,
      ),
    );
    await tester.pump();

    expect(find.byKey(const ValueKey('deep_process_header')), findsOneWidget);
    expect(find.byKey(const ValueKey('deep_process_live_row')), findsOneWidget);
    expect(find.text('Processing as Coder via gemini-2.5-flash'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byKey(const ValueKey('deep_process_live_row')));
    await tester.pumpAndSettle();

    expect(find.text('Summary'), findsOneWidget);
    expect(find.text('Task analysis completed'), findsOneWidget);
    expect(find.text('Running Coder'), findsWidgets);
    // Working step auto-shows its live processing detail without extra tap
    expect(find.text('Processing as Coder via gemini-2.5-flash'), findsWidgets);
    expect(find.text('Waiting for Reviewer.'), findsOneWidget);
    expect(find.text('Thinking'), findsOneWidget);

    // Live update transitions Coder -> done, Reviewer -> working
    live.value = [
      {
        'role': 'analyzer',
        'state': 'done',
        'detail': 'Task: code · Selected: Coder, Reviewer',
      },
      {
        'role': 'coder',
        'state': 'done',
        'detail': 'Completed · 1.2s · gemini-2.5-flash',
      },
      {
        'role': 'reviewer',
        'state': 'working',
        'detail': 'Processing as Reviewer via gemini-2.5-flash',
      },
    ];
    await tester.pump();
    expect(find.text('Coder completed'), findsOneWidget);
    expect(find.text('Running Reviewer'), findsWidgets);
    expect(find.text('Processing as Reviewer via gemini-2.5-flash'), findsWidgets);
    // Expanding a completed step shows its recorded detail
    await tester.tap(find.text('Coder completed'));
    await tester.pump();
    expect(find.text('Completed · 1.2s · gemini-2.5-flash'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('completed DeepProcessView shows failure and opens desktop Summary panel', (tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    const roles = [
      {'role': 'coder', 'state': 'done'},
      {'role': 'auditor', 'state': 'failed', 'error': 'timed out'},
    ];

    await tester.pumpWidget(
      wrap(
        const DeepProcessView(roles: roles, isStreaming: false),
        size: const Size(1280, 720),
      ),
    );
    await tester.pump();

    expect(find.text('Deep roles · 1 done, 1 failed'), findsOneWidget);
    expect(find.byKey(const ValueKey('deep_process_live_row')), findsNothing);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byKey(const ValueKey('deep_process_header')));
    await tester.pumpAndSettle();

    expect(find.text('Summary'), findsOneWidget);
    expect(find.text('Coder completed'), findsOneWidget);
    expect(find.text('Auditor failed'), findsOneWidget);
    expect(find.text('timed out'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
