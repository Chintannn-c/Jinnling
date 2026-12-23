import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:jinnling/models/message.dart';
import 'package:jinnling/providers/chat_provider.dart';
import 'package:jinnling/theme/app_palette.dart';
import 'package:jinnling/widgets/message_bubble.dart';

Widget _wrapMessage(Message msg, ChatProvider cp) {
  return MultiProvider(
    providers: [ChangeNotifierProvider<ChatProvider>.value(value: cp)],
    child: MaterialApp(
      theme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        extensions: const <ThemeExtension<dynamic>>[AppPalette.dark],
      ),
      home: Scaffold(
        body: SingleChildScrollView(
          child: SizedBox(
            width: 680,
            child: MessageBubble(message: msg, isDark: true),
          ),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('short user message has no expand/shrink toggle', (tester) async {
    final cp = ChatProvider();
    addTearDown(cp.dispose);
    final shortMsg = Message(
      messageId: 'u-short',
      role: 'user',
      content: 'How do I fix this Dart error?',
      type: 'generate',
      language: 'dart',
      timestamp: DateTime(2026, 12, 23),
    );

    await tester.pumpWidget(_wrapMessage(shortMsg, cp));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('expand_user_message')), findsNothing);
    expect(find.byKey(const ValueKey('shrink_user_message')), findsNothing);
    expect(find.text('Show more'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('long user message shrinks by default and toggles expand/shrink', (tester) async {
    final cp = ChatProvider();
    addTearDown(cp.dispose);
    final longText = List.generate(14, (i) => 'line ${i + 1}: import package_$i').join('\n');
    final longMsg = Message(
      messageId: 'u-long',
      role: 'user',
      content: longText,
      type: 'generate',
      language: 'python',
      timestamp: DateTime(2026, 12, 23),
    );

    await tester.pumpWidget(_wrapMessage(longMsg, cp));
    await tester.pumpAndSettle();

    // Collapsed initially
    expect(find.byKey(const ValueKey('expand_user_message')), findsOneWidget);
    expect(find.text('Show more'), findsOneWidget);
    final collapsedHeight = tester.getSize(find.byType(MessageBubble)).height;

    // Expand -> shows full text & shrink button
    await tester.tap(find.byKey(const ValueKey('expand_user_message')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('shrink_user_message')), findsOneWidget);
    expect(find.text('Show less'), findsOneWidget);
    final expandedHeight = tester.getSize(find.byType(MessageBubble)).height;
    expect(expandedHeight, greaterThan(collapsedHeight));

    // Shrink back -> returns to compact height
    await tester.tap(find.byKey(const ValueKey('shrink_user_message')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('expand_user_message')), findsOneWidget);
    expect(tester.getSize(find.byType(MessageBubble)).height, closeTo(collapsedHeight, 1.0));
    expect(tester.takeException(), isNull);
  });
}
