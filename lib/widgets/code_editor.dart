import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../config/api_config.dart';
import '../providers/auth_provider.dart';
import '../providers/settings_provider.dart';
import '../theme/app_palette.dart';
import 'code_editor_platform.dart';

enum AutoSaveStatus { idle, saving, saved, failed }

/// Testable debounced auto-save state machine (1s debounce + explicit flush).
class AutoSaveCoordinator {
  AutoSaveCoordinator({
    required this.onSave,
    this.debounce = const Duration(seconds: 1),
  });

  final Future<bool> Function(String code) onSave;
  final Duration debounce;
  final ValueNotifier<AutoSaveStatus> status = ValueNotifier(AutoSaveStatus.idle);

  Timer? _timer;
  String? _pendingCode;
  bool _dirty = false;
  bool _saving = false;
  bool _disposed = false;

  bool get hasPending => _dirty;

  void _setStatus(AutoSaveStatus next) {
    if (!_disposed) {
      status.value = next;
    }
  }

  void schedule(String code, {required bool enabled}) {
    if (_disposed) return;
    _pendingCode = code;
    _dirty = true;
    _timer?.cancel();
    if (!enabled) return;
    _timer = Timer(debounce, () => flush());
  }

  Future<bool> flush() async {
    _timer?.cancel();
    _timer = null;
    if (!_dirty || _pendingCode == null || _saving) {
      return _disposed || status.value != AutoSaveStatus.failed;
    }
    final toSave = _pendingCode!;
    _saving = true;
    _setStatus(AutoSaveStatus.saving);
    bool ok = false;
    try {
      ok = await onSave(toSave);
    } catch (_) {
      ok = false;
    }
    _saving = false;
    if (ok) {
      if (_pendingCode == toSave) {
        _dirty = false;
      }
      _setStatus(AutoSaveStatus.saved);
    } else {
      _setStatus(AutoSaveStatus.failed);
    }
    return ok;
  }

  void dispose() {
    _disposed = true;
    _timer?.cancel();
    status.dispose();
  }
}

/// Unified Monaco-based CodeEditor (Web: HtmlElementView + js_interop, Android: WebView local assets).
class CodeEditor extends StatefulWidget {
  const CodeEditor({
    super.key,
    required this.code,
    required this.language,
    this.readOnly = false,
    this.isDark,
    this.draftKey,
    this.sourceFilePath,
    this.height,
    this.onChanged,
    this.onCursorChanged,
    this.onStatusMessage,
  });

  final String code;
  final String language;
  final bool readOnly;
  final bool? isDark;
  final String? draftKey;
  final String? sourceFilePath;
  final double? height;
  final ValueChanged<String>? onChanged;
  final void Function(int line, int column)? onCursorChanged;
  final ValueChanged<String>? onStatusMessage;

  static const Set<String> monacoNativeLintLanguages = {
    'javascript', 'js', 'jsx', 'typescript', 'ts', 'tsx', 'json', 'html', 'css',
  };
  static const Set<String> backendLintLanguages = {'python', 'py', 'dart'};
  static const Set<String> monacoNativeFormatLanguages = {
    'javascript', 'js', 'jsx', 'typescript', 'ts', 'tsx', 'html', 'css',
  };
  static const Set<String> backendFormatLanguages = {'python', 'py', 'dart', 'json'};

  static bool supportsLinting(String lang) {
    final l = lang.trim().toLowerCase();
    return monacoNativeLintLanguages.contains(l) || backendLintLanguages.contains(l);
  }

  static bool supportsFormatting(String lang) {
    final l = lang.trim().toLowerCase();
    return monacoNativeFormatLanguages.contains(l) || backendFormatLanguages.contains(l);
  }

  static String? lintUnsupportedReason(String lang) {
    if (supportsLinting(lang)) return null;
    return 'Linting is not available for "${lang.isEmpty ? 'plain text' : lang}".';
  }

  static String? formatUnsupportedReason(String lang) {
    if (supportsFormatting(lang)) return null;
    return 'Formatting is not available for "${lang.isEmpty ? 'plain text' : lang}".';
  }

  @override
  State<CodeEditor> createState() => CodeEditorState();
}

class CodeEditorState extends State<CodeEditor> {
  static int _nextInstanceId = 0;

  late final String _editorId;
  late final CodeEditorPlatformController _platform;
  late final AutoSaveCoordinator _autoSave;
  AppLifecycleListener? _lifecycle;
  Timer? _lintDebounce;
  Completer<String?>? _formatCompleter;

  bool _ready = false;
  bool _contentPainted = false;
  bool _hasSuggestion = false;
  String _currentCode = '';
  int _latestCompletionReqId = 0;
  bool _lastLintingEnabled = true;
  String? _lastConfigSignature;

  @override
  void initState() {
    super.initState();
    _editorId = 'ed_${++_nextInstanceId}';
    _currentCode = widget.code;
    _autoSave = AutoSaveCoordinator(onSave: _performSave);
    _platform = createCodeEditorPlatformController(
      editorId: _editorId,
      onMessage: _handleMessage,
    );
    _lifecycle = AppLifecycleListener(
      onStateChange: (state) {
        if (state == AppLifecycleState.paused ||
            state == AppLifecycleState.inactive ||
            state == AppLifecycleState.detached) {
          if (_autoSave.hasPending) {
            _autoSave.flush();
          }
        }
      },
    );
  }

  @override
  void didUpdateWidget(covariant CodeEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    final codeChanged = oldWidget.code != widget.code && widget.code != _currentCode;
    if (codeChanged) {
      _currentCode = widget.code;
    }
    if (_ready) {
      _syncConfig(includeValue: codeChanged);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_ready) _syncConfig();
  }

  @override
  void dispose() {
    if (_autoSave.hasPending) {
      unawaited(_autoSave.flush());
    }
    _lintDebounce?.cancel();
    _lifecycle?.dispose();
    _autoSave.dispose();
    _platform.dispose();
    super.dispose();
  }

  /// Manually trigger save (optionally formatting first when `formatOnSave` is enabled).
  Future<bool> saveNow() => _autoSave.flush();

  void acceptSuggestion() {
    _platform.sendCommand({'type': 'acceptSuggestion'});
  }

  void _syncConfig({bool includeValue = false}) {
    if (!_ready || !mounted) return;
    final sp = context.read<SettingsProvider>();
    final palette = AppPalette.of(context);
    final isDark = widget.isDark ?? palette.isDark;
    final lintSupported = CodeEditor.supportsLinting(widget.language);
    final lintActive = sp.linting && lintSupported;

    final config = <String, dynamic>{
      'type': 'configure',
      if (includeValue) 'value': _currentCode,
      'language': widget.language,
      'isDark': isDark,
      'fontFamily': sp.editorFontFamily,
      'fontSize': sp.fontSize,
      'tabSize': sp.tabSize,
      'wordWrap': sp.wordWrap,
      'minimap': sp.minimap,
      'readOnly': widget.readOnly,
      'vimMode': sp.vimMode && !widget.readOnly,
      'linting': lintActive,
      'aiSuggestions': sp.aiSuggestions && !widget.readOnly,
    };

    // Skip redundant bridge messages when nothing changed (e.g. parent rebuilds)
    final signature = jsonEncode(config);
    if (!includeValue && signature == _lastConfigSignature) return;
    _lastConfigSignature = signature;

    _platform.sendCommand(config);

    if (!lintActive && _lastLintingEnabled) {
      _platform.sendCommand({'type': 'clearMarkers'});
    } else if (lintActive && CodeEditor.backendLintLanguages.contains(widget.language.toLowerCase())) {
      _scheduleBackendLint();
    }
    _lastLintingEnabled = lintActive;
  }

  void _handleMessage(Map<String, dynamic> msg) {
    if (!mounted) return;
    final type = msg['type'];
    if (type == 'ready') {
      _ready = true;
      _syncConfig(includeValue: true);
    } else if (type == 'configured') {
      if (!_contentPainted) {
        setState(() => _contentPainted = true);
      }
    } else if (type == 'change') {
      final val = (msg['value'] ?? '').toString();
      if (val == _currentCode) return;
      _currentCode = val;
      widget.onChanged?.call(val);
      if (!widget.readOnly) {
        final sp = context.read<SettingsProvider>();
        _autoSave.schedule(val, enabled: sp.autoSave);
        if (sp.linting && CodeEditor.backendLintLanguages.contains(widget.language.toLowerCase())) {
          _scheduleBackendLint();
        }
      }
    } else if (type == 'cursor') {
      final ln = (msg['line'] as num?)?.toInt() ?? 1;
      final col = (msg['column'] as num?)?.toInt() ?? 1;
      widget.onCursorChanged?.call(ln, col);
    } else if (type == 'suggestionState') {
      final active = msg['active'] == true;
      if (_hasSuggestion != active) {
        setState(() => _hasSuggestion = active);
      }
    } else if (type == 'completionRequest') {
      _handleCompletionRequest(msg);
    } else if (type == 'formatDone') {
      if (_formatCompleter != null && !_formatCompleter!.isCompleted) {
        if (msg['ok'] == true && msg['value'] is String) {
          _formatCompleter!.complete(msg['value'] as String);
        } else {
          _formatCompleter!.complete(null);
        }
      }
    }
  }

  Future<void> _handleCompletionRequest(Map<String, dynamic> msg) async {
    final reqId = (msg['requestId'] as num?)?.toInt() ?? 0;
    _latestCompletionReqId = reqId;
    final token = context.read<AuthProvider>().user?.token;
    if (token == null || token.isEmpty) {
      _platform.sendCommand({'type': 'completionResult', 'requestId': reqId, 'completion': ''});
      return;
    }

    try {
      final resp = await http
          .post(
            Uri.parse('${ApiConfig.baseUrl}${ApiConfig.aiComplete}'),
            headers: {
              'Content-Type': 'application/json',
              'Authorization': 'Bearer $token',
            },
            body: jsonEncode({
              'prefix': (msg['prefix'] ?? '').toString(),
              'suffix': (msg['suffix'] ?? '').toString(),
              'language': widget.language,
              'request_id': reqId,
            }),
          )
          .timeout(const Duration(seconds: 5));

      // Discard stale response if user kept typing
      if (!mounted || reqId != _latestCompletionReqId) return;
      if (resp.statusCode == 200) {
        final data = jsonDecode(resp.body) as Map<String, dynamic>;
        final completion = (data['completion'] ?? '').toString();
        _platform.sendCommand({
          'type': 'completionResult',
          'requestId': reqId,
          'completion': completion,
        });
      } else {
        _platform.sendCommand({'type': 'completionResult', 'requestId': reqId, 'completion': ''});
      }
    } catch (_) {
      if (mounted && reqId == _latestCompletionReqId) {
        _platform.sendCommand({'type': 'completionResult', 'requestId': reqId, 'completion': ''});
      }
    }
  }

  void _scheduleBackendLint() {
    _lintDebounce?.cancel();
    _lintDebounce = Timer(const Duration(milliseconds: 600), _runBackendLint);
  }

  Future<void> _runBackendLint() async {
    if (!mounted) return;
    final sp = context.read<SettingsProvider>();
    if (!sp.linting || !CodeEditor.backendLintLanguages.contains(widget.language.toLowerCase())) {
      _platform.sendCommand({'type': 'clearMarkers'});
      return;
    }
    final token = context.read<AuthProvider>().user?.token;
    if (token == null || token.isEmpty) return;

    try {
      final resp = await http
          .post(
            Uri.parse('${ApiConfig.baseUrl}${ApiConfig.editorLint}'),
            headers: {
              'Content-Type': 'application/json',
              'Authorization': 'Bearer $token',
            },
            body: jsonEncode({'code': _currentCode, 'language': widget.language}),
          )
          .timeout(const Duration(seconds: 6));
      if (!mounted) return;
      if (resp.statusCode == 200) {
        final data = jsonDecode(resp.body) as Map<String, dynamic>;
        _platform.sendCommand({'type': 'setMarkers', 'markers': data['markers'] ?? []});
      }
    } catch (_) {}
  }

  Future<String> _tryFormatBeforeSave(String original) async {
    if (!mounted) return original;
    final sp = context.read<SettingsProvider>();
    if (!sp.formatOnSave || !CodeEditor.supportsFormatting(widget.language)) {
      return original;
    }
    final lang = widget.language.toLowerCase();
    if (CodeEditor.monacoNativeFormatLanguages.contains(lang)) {
      _formatCompleter = Completer<String?>();
      _platform.sendCommand({'type': 'formatDocument'});
      try {
        final formatted = await _formatCompleter!.future.timeout(const Duration(seconds: 3));
        if (formatted != null) return formatted;
      } catch (_) {}
      _notify('Formatting failed — saved original code.');
      return original;
    }

    final token = context.read<AuthProvider>().user?.token;
    if (token == null || token.isEmpty) return original;
    try {
      final resp = await http
          .post(
            Uri.parse('${ApiConfig.baseUrl}${ApiConfig.editorFormat}'),
            headers: {
              'Content-Type': 'application/json',
              'Authorization': 'Bearer $token',
            },
            body: jsonEncode({
              'code': original,
              'language': widget.language,
              'tab_size': sp.tabSize,
            }),
          )
          .timeout(const Duration(seconds: 6));
      if (resp.statusCode == 200) {
        final data = jsonDecode(resp.body) as Map<String, dynamic>;
        final formatted = data['formatted'] as String?;
        if (formatted != null) {
          if (formatted != original && mounted) {
            _currentCode = formatted;
            _syncConfig(includeValue: true);
          }
          return formatted;
        }
      }
      _notify('Formatting failed — saved original code.');
    } catch (_) {
      _notify('Formatting timed out — saved original code.');
    }
    return original;
  }

  Future<bool> _performSave(String code) async {
    final finalCode = await _tryFormatBeforeSave(code);
    try {
      if (widget.draftKey != null && widget.draftKey!.isNotEmpty) {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString('editor_draft_${widget.draftKey}', finalCode);
      }
      if (widget.sourceFilePath != null && widget.sourceFilePath!.isNotEmpty && mounted) {
        final token = context.read<AuthProvider>().user?.token;
        final resp = await http
            .post(
              Uri.parse('${ApiConfig.baseUrl}${ApiConfig.hotpatch}'),
              headers: {
                'Content-Type': 'application/json',
                if (token != null) 'Authorization': 'Bearer $token',
              },
              body: jsonEncode({'file_path': widget.sourceFilePath, 'code': finalCode}),
            )
            .timeout(const Duration(seconds: 8));
        if (resp.statusCode != 200) return false;
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  void _notify(String msg) {
    if (!mounted) return;
    if (widget.onStatusMessage != null) {
      widget.onStatusMessage!(msg);
    } else {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
    }
  }

  @override
  Widget build(BuildContext context) {
    // Watch SettingsProvider so every toggle applies immediately to live Monaco editors.
    final sp = context.watch<SettingsProvider>();
    final palette = AppPalette.of(context);
    if (_ready) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _syncConfig();
      });
    }

    final isDark = widget.isDark ?? palette.isDark;
    final editorSurface = Stack(
      children: [
        Positioned.fill(child: _platform.buildView()),
        if (!_contentPainted)
          Positioned.fill(
            child: ColoredBox(
              color: isDark ? palette.codeSurface : Colors.white,
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                child: SelectableText(
                  _currentCode,
                  style: GoogleFonts.jetBrainsMono(
                    fontSize: sp.fontSize,
                    height: 1.5,
                    color: isDark
                        ? const Color(0xFFEDEDED)
                        : const Color(0xFF1B1D16),
                  ),
                ),
              ),
            ),
          ),
        if (!widget.readOnly && sp.autoSave)
          Positioned(
            top: 8,
            right: 10,
            child: ValueListenableBuilder<AutoSaveStatus>(
              valueListenable: _autoSave.status,
              builder: (context, status, _) {
                if (status == AutoSaveStatus.idle) return const SizedBox.shrink();
                final (label, color) = switch (status) {
                  AutoSaveStatus.saving => ('Saving…', palette.muted),
                  AutoSaveStatus.saved => ('Saved', palette.success),
                  AutoSaveStatus.failed => ('Failed', palette.danger),
                  AutoSaveStatus.idle => ('', palette.muted),
                };
                return IgnorePointer(
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: palette.surface.withValues(alpha: 0.9),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: palette.border),
                    ),
                    child: Text(
                      label,
                      style: GoogleFonts.inter(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: color,
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        if (!kIsWeb && !widget.readOnly && _hasSuggestion)
          Positioned(
            bottom: sp.vimMode ? 28 : 10,
            right: 10,
            child: ElevatedButton.icon(
              onPressed: acceptSuggestion,
              icon: const Icon(Icons.keyboard_tab_rounded, size: 15),
              label: const Text('Accept suggestion'),
              style: ElevatedButton.styleFrom(
                backgroundColor: palette.buttonBg,
                foregroundColor: palette.buttonFg,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                textStyle: GoogleFonts.inter(fontSize: 12, fontWeight: FontWeight.w600),
              ),
            ),
          ),
      ],
    );

    if (widget.height != null) {
      return SizedBox(height: widget.height, width: double.infinity, child: editorSurface);
    }
    return editorSurface;
  }
}