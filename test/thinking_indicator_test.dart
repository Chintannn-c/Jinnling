import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jinnling/widgets/thinking_indicator.dart';

List<double> _dotAlphas(WidgetTester tester) {
  return tester
      .widgetList<Container>(find.byType(Container))
      .where((c) => c.decoration is BoxDecoration)
      .map((c) => (c.decoration! as BoxDecoration).color!.a)
      .toList();
}

void main() {
  testWidgets('ThinkingIndicator renders accessible label and respects reduced motion',
      (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: true),
          child: Scaffold(body: ThinkingIndicator()),
        ),
      ),
    );

    expect(find.text('Thinking'), findsOneWidget);
    final semantics = tester.getSemantics(find.byType(ThinkingIndicator));
    expect(semantics.label, contains('Thinking'));
    expect(semantics.flagsCollection.isLiveRegion, isTrue);

    final alphas = _dotAlphas(tester);
    expect(alphas.length, 3);
    for (final a in alphas) {
      expect(a, closeTo(0.65, 0.01));
    }
  });

  testWidgets('ThinkingIndicator fades in and pulses dots left to right',
      (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: ThinkingIndicator()),
      ),
    );

    await tester.pump(const Duration(milliseconds: 200));
    final alphas = _dotAlphas(tester);
    expect(alphas.length, 3);
    expect(alphas.toSet().length, greaterThan(1));
  });
}
