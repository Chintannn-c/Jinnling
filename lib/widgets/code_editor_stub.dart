import 'package:flutter/widgets.dart';

import 'code_editor_platform.dart';

class _StubController implements CodeEditorPlatformController {
  @override
  Widget buildView() => const SizedBox.shrink();

  @override
  void sendCommand(Map<String, dynamic> command) {}

  @override
  void dispose() {}
}

CodeEditorPlatformController createPlatformController({
  required String editorId,
  required EditorMessageCallback onMessage,
}) =>
    _StubController();
