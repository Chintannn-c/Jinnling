import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jinnling/providers/settings_provider.dart';
import 'package:jinnling/widgets/code_editor.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('SettingsProvider persists all 10 editor settings across restarts', () async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    final first = SettingsProvider();
    await first.updateEditorSettings(
      selectedFont: 2,
      fontSize: 18.0,
      tabSize: 4,
      wordWrap: false,
      autoSave: false,
      minimap: true,
      vimMode: true,
      aiSuggestions: false,
      linting: false,
      formatOnSave: false,
    );

    final second = SettingsProvider();
    // Wait for async SharedPreferences load in constructor
    await Future<void>.delayed(const Duration(milliseconds: 50));

    expect(second.selectedFont, 2);
    expect(second.editorFontFamily, 'Cascadia Code');
    expect(second.fontSize, 18.0);
    expect(second.tabSize, 4);
    expect(second.wordWrap, false);
    expect(second.autoSave, false);
    expect(second.minimap, true);
    expect(second.vimMode, true);
    expect(second.aiSuggestions, false);
    expect(second.linting, false);
    expect(second.formatOnSave, false);
    first.dispose();
    second.dispose();
  });

  test('AutoSaveCoordinator debounces 1s and transitions Saving -> Saved -> Failed', () async {
    final saved = <String>[];
    final gate = Completer<bool>();
    bool shouldFail = false;

    final coordinator = AutoSaveCoordinator(
      debounce: const Duration(milliseconds: 120),
      onSave: (code) async {
        saved.add(code);
        if (saved.length == 1) return gate.future;
        return !shouldFail;
      },
    );

    coordinator.schedule('v1', enabled: true);
    coordinator.schedule('v2', enabled: true);
    expect(coordinator.status.value, AutoSaveStatus.idle);
    expect(coordinator.hasPending, true);

    // Wait for debounce to fire
    await Future<void>.delayed(const Duration(milliseconds: 160));
    expect(coordinator.status.value, AutoSaveStatus.saving);
    expect(saved, ['v2']);

    gate.complete(true);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(coordinator.status.value, AutoSaveStatus.saved);
    expect(coordinator.hasPending, false);

    // Failure path
    shouldFail = true;
    coordinator.schedule('v3', enabled: true);
    await coordinator.flush();
    expect(coordinator.status.value, AutoSaveStatus.failed);
    expect(coordinator.hasPending, true);

    coordinator.dispose();
  });

  test('AutoSaveCoordinator skips timer when autoSave disabled but flushes on demand', () async {
    final saved = <String>[];
    final coordinator = AutoSaveCoordinator(
      debounce: const Duration(milliseconds: 80),
      onSave: (code) async {
        saved.add(code);
        return true;
      },
    );

    coordinator.schedule('draft', enabled: false);
    await Future<void>.delayed(const Duration(milliseconds: 130));
    expect(saved, isEmpty);

    await coordinator.flush();
    expect(saved, ['draft']);
    coordinator.dispose();
  });

  test('CodeEditor capability helpers identify supported vs unsupported languages', () {
    expect(CodeEditor.supportsLinting('javascript'), true);
    expect(CodeEditor.supportsLinting('python'), true);
    expect(CodeEditor.supportsLinting('dart'), true);
    expect(CodeEditor.supportsLinting('bash'), false);
    expect(CodeEditor.lintUnsupportedReason('bash'), contains('bash'));

    expect(CodeEditor.supportsFormatting('json'), true);
    expect(CodeEditor.supportsFormatting('python'), true);
    expect(CodeEditor.supportsFormatting('dart'), true);
    expect(CodeEditor.supportsFormatting('bash'), false);
    expect(CodeEditor.formatUnsupportedReason('bash'), contains('bash'));
  });

  testWidgets('CodeEditor shows code immediately before Monaco finishes loading and updates on rebuild', (tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    final sp = SettingsProvider();

    await tester.pumpWidget(
      ChangeNotifierProvider<SettingsProvider>.value(
        value: sp,
        child: const MaterialApp(
          home: Scaffold(
            body: CodeEditor(
              code: 'def hello():\n    return 42',
              language: 'python',
              readOnly: true,
              isDark: true,
              height: 160,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('def hello():\n    return 42'), findsOneWidget);

    await tester.pumpWidget(
      ChangeNotifierProvider<SettingsProvider>.value(
        value: sp,
        child: const MaterialApp(
          home: Scaffold(
            body: CodeEditor(
              code: 'def hello():\n    return 99',
              language: 'python',
              readOnly: true,
              isDark: true,
              height: 160,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('def hello():\n    return 99'), findsOneWidget);
    sp.dispose();
  });
}
