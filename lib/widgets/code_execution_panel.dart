import 'dart:convert';

import 'package:jinnling/providers/auth_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';
import '../providers/chat_provider.dart';
import '../config/api_config.dart';
import '../theme/app_palette.dart';
import 'code_editor.dart';

class CodeExecutionPanel extends StatefulWidget {
  final String initialCode;
  final String language;
  final String? sourceFilePath; // optional: for hot-patching back to workspace

  const CodeExecutionPanel({
    super.key,
    required this.initialCode,
    required this.language,
    this.sourceFilePath,
  });

  @override
  State<CodeExecutionPanel> createState() => _CodeExecutionPanelState();
}

class _CodeExecutionPanelState extends State<CodeExecutionPanel> {
  late TextEditingController _codeController;
  final FocusNode _focusNode = FocusNode();
  String _output = "";
  String? _error;
  bool _isRunning = false;
  double? _executionTime;

  // ── New state for enhanced features ──
  List<String> _images = [];        // base64-encoded image data URIs
  String? _notice;                  // auto-heal informational notice
  List<String> _autoInstalled = []; // auto-installed packages
  bool _isPatching = false;         // hot-patch loading state

  @override
  void initState() {
    super.initState();
    _codeController = TextEditingController(text: widget.initialCode);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focusNode.requestFocus();
    });
  }

  @override
  void dispose() {
    _codeController.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  Future<void> _runCode() async {
    setState(() {
      _isRunning = true;
      _output = "";
      _error = null;
      _executionTime = null;
      _images = [];
      _notice = null;
      _autoInstalled = [];
    });

    final ap = context.read<AuthProvider>();
    final token = ap.user?.token;

    try {
      final response = await http
          .post(
            Uri.parse('${ApiConfig.baseUrl}${ApiConfig.execute}'),
            headers: {
              'Content-Type': 'application/json',
              if (token != null) 'Authorization': 'Bearer $token',
            },
            body: jsonEncode({
              'code': _codeController.text,
              'language': widget.language,
            }),
          )
          .timeout(const Duration(seconds: 20));

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        if (!mounted) return;
        setState(() {
          _output = data['output'] ?? "";
          _error = data['error'];
          _executionTime = data['execution_time'];
          // Parse new enhanced fields
          if (data['images'] != null) {
            _images = List<String>.from(data['images']);
          }
          _notice = data['notice'];
          if (data['auto_installed'] != null) {
            _autoInstalled = List<String>.from(data['auto_installed']);
          }
        });
      } else {
        if (!mounted) return;
        setState(() {
          _error = "Server Error: ${response.statusCode}\n${response.body}";
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = "Connection Error: $e";
      });
    } finally {
      if (mounted) {
        setState(() {
          _isRunning = false;
        });
      }
    }
  }

  Future<void> _hotPatch() async {
    final palette = AppPalette.of(context);
    if (widget.sourceFilePath == null || widget.sourceFilePath!.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'No source file path available for hot-patching.',
            style: GoogleFonts.jetBrainsMono(fontSize: 12, color: palette.text),
          ),
          backgroundColor: palette.surface,
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: palette.warning),
          ),
        ),
      );
      return;
    }

    setState(() => _isPatching = true);
    final ap = context.read<AuthProvider>();
    final token = ap.user?.token;

    try {
      final response = await http.post(
        Uri.parse('${ApiConfig.baseUrl}${ApiConfig.hotpatch}'),
        headers: {
          'Content-Type': 'application/json',
          if (token != null) 'Authorization': 'Bearer $token',
        },
        body: jsonEncode({
          'file_path': widget.sourceFilePath,
          'code': _codeController.text,
        }),
      );

      if (!mounted) return;
      final activePalette = AppPalette.of(context);

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Row(
              children: [
                Icon(Icons.flash_on_rounded, color: activePalette.accent, size: 18),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    data['message'] ?? 'File patched successfully!',
                    style: GoogleFonts.jetBrainsMono(
                      fontSize: 12,
                      color: activePalette.text,
                    ),
                  ),
                ),
              ],
            ),
            backgroundColor: activePalette.surface,
            behavior: SnackBarBehavior.floating,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: BorderSide(color: activePalette.accent),
            ),
          ),
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Hot-patch failed: ${response.body}',
              style: GoogleFonts.jetBrainsMono(
                fontSize: 12,
                color: activePalette.text,
              ),
            ),
            backgroundColor: activePalette.surface,
            behavior: SnackBarBehavior.floating,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: BorderSide(color: activePalette.danger),
            ),
          ),
        );
      }
    } catch (e) {
      if (!mounted) return;
      final activePalette = AppPalette.of(context);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Hot-patch error: $e',
            style: GoogleFonts.jetBrainsMono(
              fontSize: 12,
              color: activePalette.text,
            ),
          ),
          backgroundColor: activePalette.surface,
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: activePalette.danger),
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _isPatching = false);
    }
  }

  final Map<String, Uint8List> _decodedImageCache = {};

  /// Decode a base64 data URI to bytes for Image.memory (cached per URI)
  Uint8List? _decodeBase64Image(String dataUri) {
    final cached = _decodedImageCache[dataUri];
    if (cached != null) return cached;
    try {
      final parts = dataUri.split(',');
      if (parts.length == 2) {
        final bytes = base64Decode(parts[1]);
        if (_decodedImageCache.length >= 16) {
          _decodedImageCache.remove(_decodedImageCache.keys.first);
        }
        _decodedImageCache[dataUri] = bytes;
        return bytes;
      }
    } catch (_) {}
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final chatProvider = context.watch<ChatProvider>();

    if (chatProvider.latestCode != _codeController.text && !chatProvider.isLoading) {
      if (chatProvider.isStreaming || _codeController.text.isEmpty) {
        _codeController.text = chatProvider.latestCode;
      }
    }

    return Container(
      height: MediaQuery.sizeOf(context).height * 0.85,
      decoration: BoxDecoration(
        color: palette.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        border: Border(top: BorderSide(color: palette.border)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(
            child: Container(
              margin: const EdgeInsets.symmetric(vertical: 10),
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: palette.border,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                Text(
                  'Editor · ${widget.language.toLowerCase()}',
                  style: GoogleFonts.inter(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: palette.text,
                  ),
                ),
                const Spacer(),
                IconButton(
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: _codeController.text));
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Code copied to clipboard')),
                    );
                  },
                  icon: Icon(Icons.copy_rounded, size: 18, color: palette.muted),
                  tooltip: 'Copy code',
                ),
                IconButton(
                  onPressed: () => Navigator.pop(context),
                  icon: Icon(Icons.close_rounded, color: palette.muted, size: 19),
                  tooltip: 'Close',
                ),
              ],
            ),
          ),
          Divider(height: 1, color: palette.border),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: palette.chipSurface,
              border: Border(bottom: BorderSide(color: palette.border)),
            ),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  ElevatedButton.icon(
                    onPressed: _isRunning ? null : _runCode,
                    icon: _isRunning
                        ? SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: palette.buttonFg,
                            ),
                          )
                        : const Icon(Icons.play_arrow_rounded, size: 18),
                    label: const Text('Run'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: palette.buttonBg,
                      foregroundColor: palette.buttonFg,
                      elevation: 0,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 8,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  if (_error != null) ...[
                    OutlinedButton.icon(
                      onPressed: () {
                        final cp = context.read<ChatProvider>();
                        cp.setMode('debug');
                        cp.setLanguage(widget.language);
                        cp.sendMessage(
                          prompt: "Fix this code and explain what's wrong.",
                          code: _codeController.text,
                          error: _error!,
                        );
                        Navigator.pop(context);
                      },
                      icon: Icon(
                        Icons.bug_report_outlined,
                        size: 16,
                        color: palette.danger,
                      ),
                      label: const Text('Fix'),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: palette.danger,
                        side: BorderSide(color: palette.border),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                  ],
                  OutlinedButton.icon(
                    onPressed: () {
                      final cp = context.read<ChatProvider>();
                      cp.optimizeCode(_codeController.text, widget.language);
                      Navigator.pop(context);
                    },
                    icon: Icon(Icons.tune_rounded, size: 16, color: palette.accent),
                    label: const Text('Optimize'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: palette.accent,
                      side: BorderSide(color: palette.border),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  _buildHotPatchButton(palette),
                  if (_executionTime != null) ...[
                    const SizedBox(width: 12),
                    Text(
                      '${_executionTime}s',
                      style: GoogleFonts.jetBrainsMono(
                        fontSize: 11.5,
                        color: palette.muted,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          Expanded(
            flex: 6,
            child: CodeEditor(
              code: _codeController.text,
              language: widget.language,
              draftKey: widget.sourceFilePath ?? 'exec_${widget.language}',
              sourceFilePath: widget.sourceFilePath,
              onChanged: (v) {
                if (_codeController.text != v) {
                  _codeController.text = v;
                }
              },
            ),
          ),
          Divider(height: 1, color: palette.border),
          Expanded(
            flex: 4,
            child: Container(
              color: palette.isDark ? palette.background : palette.chipSurface,
              padding: const EdgeInsets.all(16),
              child: SingleChildScrollView(
                key: ValueKey('${_output.length}_${_error?.length}_${_images.length}_$_isRunning'),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (_notice != null) _buildAutoHealBanner(palette),
                    if (_output.isEmpty && _error == null && !_isRunning && _images.isEmpty)
                      Text(
                        'Output will appear here after running.',
                        style: GoogleFonts.jetBrainsMono(
                          color: palette.muted,
                          fontSize: 12.5,
                        ),
                      ),
                    if (_isRunning)
                      Text(
                        'Running...',
                        style: GoogleFonts.jetBrainsMono(
                          color: palette.accent,
                          fontSize: 12.5,
                        ),
                      ),
                    if (_output.isNotEmpty)
                      Text(
                        _output,
                        style: GoogleFonts.jetBrainsMono(
                          color: palette.text,
                          fontSize: 12.5,
                        ),
                      ),
                    if (_error != null)
                      Text(
                        _error!,
                        style: GoogleFonts.jetBrainsMono(
                          color: palette.danger,
                          fontSize: 12.5,
                        ),
                      ),
                    if (_images.isNotEmpty) ...[
                      const SizedBox(height: 14),
                      ..._images.map((dataUri) => _buildImageCard(palette, dataUri)),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHotPatchButton(AppPalette palette) {
    return OutlinedButton.icon(
      onPressed: _isPatching ? null : _hotPatch,
      icon: _isPatching
          ? SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: palette.accent,
              ),
            )
          : Icon(Icons.flash_on_rounded, size: 16, color: palette.accent),
      label: const Text('Hot patch'),
      style: OutlinedButton.styleFrom(
        foregroundColor: palette.text,
        side: BorderSide(color: palette.border),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
    );
  }

  Widget _buildAutoHealBanner(AppPalette palette) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: palette.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: palette.border),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.healing_outlined, size: 16, color: palette.accent),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Auto-heal',
                  style: GoogleFonts.inter(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: palette.text,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  _notice!,
                  style: GoogleFonts.jetBrainsMono(
                    fontSize: 11.5,
                    color: palette.muted,
                  ),
                ),
                if (_autoInstalled.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    children: _autoInstalled
                        .map(
                          (pkg) => Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: palette.chipSurface,
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(color: palette.border),
                            ),
                            child: Text(
                              pkg,
                              style: GoogleFonts.jetBrainsMono(
                                fontSize: 11,
                                color: palette.accent,
                              ),
                            ),
                          ),
                        )
                        .toList(),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildImageCard(AppPalette palette, String dataUri) {
    final bytes = _decodeBase64Image(dataUri);
    if (bytes == null) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Text(
          'Failed to decode image output.',
          style: GoogleFonts.jetBrainsMono(color: palette.warning, fontSize: 11.5),
        ),
      );
    }

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: palette.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: palette.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: palette.chipSurface,
              border: Border(bottom: BorderSide(color: palette.border)),
            ),
            child: Row(
              children: [
                Icon(Icons.auto_graph_rounded, size: 15, color: palette.accent),
                const SizedBox(width: 6),
                Text(
                  'Generated output',
                  style: GoogleFonts.inter(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    color: palette.text,
                  ),
                ),
                const Spacer(),
                InkWell(
                  onTap: () {
                    Clipboard.setData(ClipboardData(text: dataUri));
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Image data copied to clipboard')),
                    );
                  },
                  child: Icon(Icons.copy_rounded, size: 15, color: palette.muted),
                ),
              ],
            ),
          ),
          Image.memory(
            bytes,
            cacheWidth: 1080,
            fit: BoxFit.contain,
            errorBuilder: (_, _, _) => Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                'Image render failed.',
                style: GoogleFonts.jetBrainsMono(color: palette.warning, fontSize: 11.5),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
