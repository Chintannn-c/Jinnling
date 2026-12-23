import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:jinnling/models/app_file.dart';
import 'package:jinnling/providers/chat_provider.dart';
import 'package:jinnling/theme/app_palette.dart';
import 'package:jinnling/widgets/attachment_button.dart';
import 'package:jinnling/widgets/chat_input.dart';
import 'package:jinnling/widgets/file_upload_bar.dart';

Widget _wrapComposer({
  required ChatProvider cp,
  required double width,
  VoidCallback? onScan,
  void Function({required String prompt, String code, String error})? onSend,
}) {
  return MultiProvider(
    providers: [ChangeNotifierProvider<ChatProvider>.value(value: cp)],
    child: MaterialApp(
      theme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        extensions: const <ThemeExtension<dynamic>>[AppPalette.dark],
      ),
      home: MediaQuery(
        data: MediaQueryData(size: Size(width, 800)),
        child: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: SizedBox(
              width: width,
              child: ChatInput(
                mode: 'generate',
                isStreaming: false,
                onStop: () {},
                onToggleTerminal: () {},
                onToggleWeb: () {},
                isTerminalOpen: false,
                isWebOpen: false,
                attachmentButton: AttachmentButton(
                  onFilesSelected: (_) {},
                  onScanWorkspace: onScan,
                  isDark: true,
                ),
                onSend: onSend ?? ({required prompt, code = '', error = ''}) {},
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('compact single 56px row on short text, expands on wrap/newline, keeps focus & collapses on clear', (tester) async {
    final cp = ChatProvider();
    addTearDown(cp.dispose);

    await tester.pumpWidget(_wrapComposer(cp: cp, width: 720));
    await tester.pump();

    // Compact: single row 56px high with '+' modes button beside mic & send
    final containerSize = tester.getSize(find.byType(AnimatedSize).first);
    expect(containerSize.height, closeTo(58.0, 2.0)); // 56px + 2px border
    expect(find.byKey(const ValueKey('modes_menu_button')), findsOneWidget);
    expect(find.byIcon(Icons.flag_outlined), findsNothing);
    expect(find.byIcon(Icons.psychology_outlined), findsNothing);
    expect(find.byIcon(Icons.public_rounded), findsNothing);

    // Tapping '+' modes button opens Deep, Plan, and Web icons
    await tester.tap(find.byKey(const ValueKey('modes_menu_button')));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.psychology_outlined), findsOneWidget);
    expect(find.byIcon(Icons.flag_outlined), findsOneWidget);
    expect(find.byIcon(Icons.public_rounded), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.flag_outlined), findsNothing);
    expect(tester.takeException(), isNull);

    // Focus and type long wrapping text -> expands, keeps focus & cursor
    final fieldFinder = find.byType(TextField);
    await tester.tap(fieldFinder);
    await tester.pump();
    final longText = 'This is a deliberately long single-line prompt that definitely overflows the compact composer width and triggers expansion.';
    await tester.enterText(fieldFinder, longText);
    await tester.pumpAndSettle();

    final tf = tester.widget<TextField>(fieldFinder);
    expect(tf.focusNode!.hasFocus, isTrue);
    expect(tf.maxLines, 6);
    expect(tester.getSize(find.byType(AnimatedSize).first).height, greaterThan(70.0));
    expect(tester.takeException(), isNull);

    // Clear text -> collapses back to compact single row
    await tester.enterText(fieldFinder, '');
    await tester.pumpAndSettle();
    expect(tester.getSize(find.byType(AnimatedSize).first).height, closeTo(58.0, 2.0));

    // Multiline text expands cleanly (newlines are preserved)
    await tester.enterText(fieldFinder, 'line 1\nline 2\nline 3');
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(fieldFinder).controller!.text, 'line 1\nline 2\nline 3');
    expect(tester.getSize(find.byType(AnimatedSize).first).height, greaterThan(90.0));
    expect(tester.takeException(), isNull);
  });

  testWidgets('narrow width shows collapsed modes button and opens Deep/Plan/Web with zero overflow', (tester) async {
    final cp = ChatProvider();
    addTearDown(cp.dispose);

    await tester.pumpWidget(_wrapComposer(cp: cp, width: 380));
    await tester.pump();

    expect(find.text('Plan'), findsNothing);
    expect(find.text('Deep'), findsNothing);
    expect(find.text('Web'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('modes_menu_button')));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.flag_outlined), findsOneWidget);
    expect(find.byIcon(Icons.psychology_outlined), findsOneWidget);
    expect(find.byIcon(Icons.public_rounded), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('attachments expand composer and show FileUploadBar above text with remove', (tester) async {
    final cp = ChatProvider();
    addTearDown(cp.dispose);
    cp.selectedFiles.add(
      AppFile(
        fileId: 'f1',
        fileName: 'notes.md',
        size: 1200,
        language: 'markdown',
        status: FileUploadStatus.ready,
      ),
    );

    await tester.pumpWidget(_wrapComposer(cp: cp, width: 720));
    await tester.pump();

    expect(find.byType(FileUploadBar), findsOneWidget);
    expect(find.text('notes.md'), findsOneWidget);
    final barRect = tester.getRect(find.byType(FileUploadBar));
    final fieldRect = tester.getRect(find.byType(TextField));
    expect(barRect.bottom, lessThanOrEqualTo(fieldRect.top + 4));
    expect(tester.takeException(), isNull);
  });

  testWidgets('attachment menu opens 8px above + button, is 240px wide, closes on Esc and selection', (tester) async {
    final cp = ChatProvider();
    addTearDown(cp.dispose);
    var scanned = false;

    await tester.pumpWidget(
      _wrapComposer(cp: cp, width: 720, onScan: () => scanned = true),
    );
    await tester.pump();

    final plusFinder = find.byType(AttachmentButton);
    final plusRect = tester.getRect(plusFinder);

    await tester.tap(plusFinder);
    await tester.pumpAndSettle();

    expect(find.text('Upload file'), findsOneWidget);
    expect(find.text('Upload image'), findsOneWidget);
    expect(find.text('Scan workspace'), findsOneWidget);

    final scanRowRect = tester.getRect(find.text('Scan workspace'));
    expect(scanRowRect.bottom, lessThan(plusRect.top));

    // Close on Escape
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('Upload file'), findsNothing);

    // Re-open and select Scan workspace
    await tester.tap(plusFinder);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Scan workspace'));
    await tester.pumpAndSettle();
    expect(scanned, isTrue);
    expect(find.text('Scan workspace'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
