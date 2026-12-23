import 'package:flutter/foundation.dart';
import 'package:flutter_tts/flutter_tts.dart';

/// Lightweight on-device/browser Text-to-Speech controller (no backend needed).
class TtsService {
  TtsService._();
  static final TtsService instance = TtsService._();

  final FlutterTts _tts = FlutterTts();
  final ValueNotifier<String?> speakingMessageId = ValueNotifier<String?>(null);
  bool _initialized = false;

  Future<void> _ensureInitialized() async {
    if (_initialized) return;
    _initialized = true;
    try {
      await _tts.setSpeechRate(kIsWeb ? 1.0 : 0.5);
      await _tts.setPitch(1.0);
      _tts.setCompletionHandler(() => speakingMessageId.value = null);
      _tts.setCancelHandler(() => speakingMessageId.value = null);
      _tts.setErrorHandler((_) => speakingMessageId.value = null);
    } catch (e) {
      debugPrint('TTS init warning: $e');
    }
  }

  /// Toggle speech playback for [messageId].
  Future<void> toggleSpeak(String messageId, String rawMarkdown) async {
    if (speakingMessageId.value == messageId) {
      await stop();
      return;
    }

    final cleanText = _stripMarkdown(rawMarkdown);
    if (cleanText.isEmpty) return;

    await _ensureInitialized();
    try {
      await _tts.stop();
      speakingMessageId.value = messageId;
      await _tts.speak(cleanText);
    } catch (e) {
      debugPrint('TTS speak error: $e');
      speakingMessageId.value = null;
    }
  }

  Future<void> stop() async {
    speakingMessageId.value = null;
    try {
      await _tts.stop();
    } catch (_) {}
  }

  /// Simplify Markdown so spoken output skips code syntax and formatting tokens.
  String _stripMarkdown(String input) {
    var text = input;
    text = text.replaceAll(RegExp(r'```[\s\S]*?```'), ' Code block omitted. ');
    text = text.replaceAllMapped(RegExp(r'`([^`]+)`'), (m) => m.group(1) ?? '');
    text = text.replaceAllMapped(
      RegExp(r'\[([^\]]+)\]\([^)]+\)'),
      (m) => m.group(1) ?? '',
    );
    text = text.replaceAll(RegExp(r'[*_~>#]+'), ' ');
    text = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    return text;
  }
}
