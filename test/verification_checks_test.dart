import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:jinnling/providers/chat_provider.dart';
import 'package:jinnling/theme/app_palette.dart';
import 'package:jinnling/widgets/attachment_button.dart';
import 'package:jinnling/widgets/chat_input.dart';
import 'package:jinnling/widgets/thinking_indicator.dart';

void main() {
  testWidgets('typing v and Ctrl+V paste throw zero exceptions in ChatInput', (tester) async {
    final cp = ChatProvider();
    addTearDown(cp.dispose);

    await tester.pumpWidget(
      MultiProvider(
        providers: [ChangeNotifierProvider<ChatProvider>.value(value: cp)],
        child: MaterialApp(
          theme: ThemeData(
            useMaterial3: true,
            brightness: Brightness.dark,
            extensions: const <ThemeExtension<dynamic>>[AppPalette.dark],
          ),
          home: Scaffold(
            body: ChatInput(
              mode: 'generate',
              isStreaming: false,
              onStop: () {},
              onToggleTerminal: () {},
              onToggleWeb: () {},
              isTerminalOpen: false,
              isWebOpen: false,
              attachmentButton: AttachmentButton(onFilesSelected: (_) {}),
              onSend: ({required prompt, code = '', error = ''}) {},
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final field = find.byType(TextField);
    await tester.tap(field);
    await tester.pump();
    await tester.enterText(field, 'v hello pasted text');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();

    expect(find.text('Upload file'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('ChatInput has zero overflow at 1366x768 and 360x740', (tester) async {
    final cp = ChatProvider();
    addTearDown(cp.dispose);

    for (final size in const [Size(1366, 768), Size(360, 740)]) {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(
        MultiProvider(
          providers: [ChangeNotifierProvider<ChatProvider>.value(value: cp)],
          child: MaterialApp(
            theme: ThemeData(
              useMaterial3: true,
              brightness: Brightness.dark,
              extensions: const <ThemeExtension<dynamic>>[AppPalette.dark],
            ),
            home: Scaffold(
              body: Align(
                alignment: Alignment.bottomCenter,
                child: ChatInput(
                  mode: 'generate',
                  isStreaming: false,
                  onStop: () {},
                  onToggleTerminal: () {},
                  onToggleWeb: () {},
                  isTerminalOpen: false,
                  isWebOpen: false,
                  attachmentButton: AttachmentButton(onFilesSelected: (_) {}),
                  onSend: ({required prompt, code = '', error = ''}) {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull, reason: 'Overflow at $size');
    }
  });

  testWidgets('ThinkingIndicator renders and disappears when toggled off', (tester) async {
    Widget build(bool show) => MaterialApp(
          home: Scaffold(
            body: show ? const ThinkingIndicator() : const SizedBox.shrink(),
          ),
        );

    await tester.pumpWidget(build(true));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('Thinking'), findsOneWidget);

    await tester.pumpWidget(build(false));
    await tester.pump();
    expect(find.text('Thinking'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
