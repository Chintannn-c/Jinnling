import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

import 'code_editor_platform.dart';

class _MobileCodeEditorController implements CodeEditorPlatformController {
  _MobileCodeEditorController({
    required this.editorId,
    required this.onMessage,
  }) {
    if (WebViewPlatform.instance == null) {
      _controller = null;
      return;
    }
    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setNavigationDelegate(
        NavigationDelegate(
          onNavigationRequest: (request) {
            final url = request.url;
            if (url == 'about:blank' ||
                url.startsWith('file://') ||
                url.startsWith('data:')) {
              return NavigationDecision.navigate;
            }
            return NavigationDecision.prevent;
          },
        ),
      )
      ..addJavaScriptChannel(
        'JinnlingEditor',
        onMessageReceived: (JavaScriptMessage message) {
          try {
            final decoded = jsonDecode(message.message);
            if (decoded is Map<String, dynamic>) {
              onMessage(decoded);
            }
          } catch (_) {}
        },
      )
      ..loadFlutterAsset('assets/monaco/editor.html');
  }

  final String editorId;
  final EditorMessageCallback onMessage;
  WebViewController? _controller;
  String _fallbackText = '';

  @override
  Widget buildView() {
    final c = _controller;
    if (c == null) {
      return SingleChildScrollView(
        padding: const EdgeInsets.all(12),
        child: SelectableText(
          _fallbackText,
          style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
        ),
      );
    }
    return WebViewWidget(
      controller: c,
      // Let Monaco handle vertical/horizontal drags inside scrollable Flutter parents.
      gestureRecognizers: const {
        Factory<OneSequenceGestureRecognizer>(EagerGestureRecognizer.new),
      },
    );
  }

  @override
  void sendCommand(Map<String, dynamic> command) {
    final c = _controller;
    if (c == null) {
      if (command['type'] == 'configure' && command['value'] is String) {
        _fallbackText = command['value'] as String;
      }
      return;
    }
    final encoded = jsonEncode(command);
    // Double-encode as a JS string literal so quotes/newlines never break evaluation.
    final jsArg = jsonEncode(encoded);
    c.runJavaScript(
      'if (window.__jinnlingEditorCommand) { window.__jinnlingEditorCommand($jsArg); }',
    );
  }

  @override
  void dispose() {
    if (_controller != null) {
      sendCommand({'type': 'dispose'});
    }
  }
}

CodeEditorPlatformController createPlatformController({
  required String editorId,
  required EditorMessageCallback onMessage,
}) =>
    _MobileCodeEditorController(editorId: editorId, onMessage: onMessage);
