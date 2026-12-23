import 'package:flutter/widgets.dart';

import 'code_editor_stub.dart'
    if (dart.library.js_interop) 'code_editor_web.dart'
    if (dart.library.io) 'code_editor_mobile.dart' as impl;

typedef EditorMessageCallback = void Function(Map<String, dynamic> message);

abstract class CodeEditorPlatformController {
  Widget buildView();
  void sendCommand(Map<String, dynamic> command);
  void dispose();
}

CodeEditorPlatformController createCodeEditorPlatformController({
  required String editorId,
  required EditorMessageCallback onMessage,
}) =>
    impl.createPlatformController(editorId: editorId, onMessage: onMessage);
