import 'dart:convert';
import 'dart:js_interop';
import 'dart:ui_web' as ui_web;

import 'package:flutter/widgets.dart';
import 'package:web/web.dart' as web;

import 'code_editor_platform.dart';

class _WebCodeEditorController implements CodeEditorPlatformController {
  _WebCodeEditorController({
    required this.editorId,
    required this.onMessage,
  }) {
    _viewType = 'jinnling-monaco-$editorId';
    _iframe = web.HTMLIFrameElement()
      ..src = 'assets/assets/monaco/editor.html?id=$editorId'
      ..style.border = '0'
      ..style.width = '100%'
      ..style.height = '100%'
      ..style.display = 'block';

    ui_web.platformViewRegistry.registerViewFactory(
      _viewType,
      (int viewId) => _iframe,
    );

    _listener = ((web.MessageEvent event) {
      if (event.origin.isNotEmpty &&
          event.origin != web.window.location.origin) {
        return;
      }
      final raw = event.data;
      if (raw == null) return;
      String? jsonStr;
      if (raw.isA<JSString>()) {
        jsonStr = (raw as JSString).toDart;
      }
      if (jsonStr == null) return;
      try {
        final decoded = jsonDecode(jsonStr);
        if (decoded is Map<String, dynamic> &&
            decoded['editorId'] == editorId) {
          onMessage(decoded);
        }
      } catch (_) {}
    }).toJS;
    web.window.addEventListener('message', _listener);
  }

  final String editorId;
  final EditorMessageCallback onMessage;
  late final String _viewType;
  late final web.HTMLIFrameElement _iframe;
  late final JSFunction _listener;

  @override
  Widget buildView() => HtmlElementView(viewType: _viewType);

  @override
  void sendCommand(Map<String, dynamic> command) {
    final win = _iframe.contentWindow;
    if (win == null) return;
    final payload = jsonEncode({'editorId': editorId, ...command});
    final targetOrigin = web.window.location.origin;
    win.postMessage(payload.toJS, targetOrigin.toJS);
  }

  @override
  void dispose() {
    sendCommand({'type': 'dispose'});
    web.window.removeEventListener('message', _listener);
  }
}

CodeEditorPlatformController createPlatformController({
  required String editorId,
  required EditorMessageCallback onMessage,
}) =>
    _WebCodeEditorController(editorId: editorId, onMessage: onMessage);
