import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';
import 'package:record/record.dart';
import '../models/plan_model.dart';
import '../providers/auth_provider.dart';
import '../models/agent_status.dart';
import '../models/app_file.dart';
import '../providers/chat_provider.dart';
import '../providers/planning_provider.dart';
import '../services/audio_recorder_helper.dart';
import '../theme/app_palette.dart';
import 'design/bouncy_popup_menu.dart';
import '../utils/clipboard_image_helper.dart';
import 'file_upload_bar.dart';

class ThoughtWavePainter extends CustomPainter {
  final double animationValue;
  final Color color;

  ThoughtWavePainter({required this.animationValue, required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color.withValues(alpha: 0.4)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;

    final path = Path();
    final yCenter = size.height / 2;

    for (double x = 0; x <= size.width; x += 2) {
      final wave1 =
          math.sin((x * 0.035) + (animationValue * math.pi * 2)) * 5.0;
      final wave2 =
          math.cos((x * 0.015) - (animationValue * math.pi * 1.5)) * 2.5;
      if (x == 0) {
        path.moveTo(x, yCenter + wave1 + wave2);
      } else {
        path.lineTo(x, yCenter + wave1 + wave2);
      }
    }
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant ThoughtWavePainter oldDelegate) {
    return oldDelegate.animationValue != animationValue ||
        oldDelegate.color != color;
  }
}

/// Adaptive calm composer:
/// - Compact state (empty / short single-line text): single 56px rounded pill:
///   `[+] [text field] [Plan] [Deep] [Web] [mic] [send]`
/// - Expanded state (wraps, newline, attachment, or voice recording):
///   attachments above text, full-width 1..6 line text on top, controls below.
/// - Narrow screens show Plan, Deep, Web as icons only with tooltips.
/// - Uses a GlobalKey on TextField so focus and cursor never reset on transition,
///   plus hysteresis on TextPainter width so it never flickers at the wrap point.
class ChatInput extends StatefulWidget {
  final String mode;
  final bool isStreaming;
  final VoidCallback onStop;
  final Widget? attachmentButton;
  final Function({required String prompt, String code, String error}) onSend;
  final bool isDark;
  final VoidCallback onToggleTerminal;
  final VoidCallback onToggleWeb;
  final bool isTerminalOpen;
  final bool isWebOpen;

  const ChatInput({
    super.key,
    required this.mode,
    required this.isStreaming,
    required this.onStop,
    required this.onSend,
    required this.onToggleTerminal,
    required this.onToggleWeb,
    required this.isTerminalOpen,
    required this.isWebOpen,
    this.attachmentButton,
    this.isDark = true,
  });

  @override
  State<ChatInput> createState() => _ChatInputState();
}

class _ChatInputState extends State<ChatInput>
    with SingleTickerProviderStateMixin {
  final _promptCtrl = TextEditingController();
  final _focus = FocusNode();
  final _textFieldKey = GlobalKey();
  bool _isVoiceRecording = false;
  bool _isTranscribing = false;
  bool _isButtonPressed = false;
  bool _isExpandedByWrap = false;
  double _lastCompactFieldWidth = 220;
  String? _collectionQuery;
  bool _collectionsRequested = false;
  static final RegExp _collectionTriggerRegex = RegExp(r'(?:^|\s)#([^\s#]*)$');
  late AnimationController _voiceController;
  final AudioRecorder _audioRecorder = AudioRecorder();
  ClipboardImagePasteListener? _imagePasteListener;

  @override
  void initState() {
    super.initState();
    _promptCtrl.addListener(_onTextChanged);

    _focus.onKeyEvent = (node, event) {
      if (event is KeyDownEvent) {
        if ((event.logicalKey == LogicalKeyboardKey.enter ||
                event.logicalKey == LogicalKeyboardKey.numpadEnter) &&
            !HardwareKeyboard.instance.isShiftPressed) {
          _send();
          return KeyEventResult.handled;
        }
      }
      return KeyEventResult.ignored;
    };

    _focus.addListener(() {
      if (mounted) setState(() {});
    });

    _voiceController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1000),
    );

    _imagePasteListener = ClipboardImagePasteListener(
      onImages: (files) {
        if (!mounted || !_focus.hasFocus) return;
        context.read<ChatProvider>().uploadFiles(files);
      },
    )..attach();
  }

  void _onTextChanged() {
    if (!mounted) return;
    final match = _collectionTriggerRegex.firstMatch(_promptCtrl.text);
    _collectionQuery = match?.group(1);
    if (_collectionQuery != null && !_collectionsRequested) {
      _collectionsRequested = true;
      context.read<ChatProvider>().loadCollections();
    }
    _updateWrapExpansion(_lastCompactFieldWidth);
    setState(() {});
  }

  void _selectCollection(ChatProvider cp, Map<String, dynamic> col) {
    final name = (col['name'] ?? '').toString().trim();
    final id = (col['collection_id'] ?? '').toString().trim();
    if (name.isEmpty) return;
    final text = _promptCtrl.text;
    final replaced = text.replaceFirst(
      RegExp(r'#([^\s#]*)$'),
      '#$name ',
    );
    _promptCtrl.value = TextEditingValue(
      text: replaced,
      selection: TextSelection.collapsed(offset: replaced.length),
    );
    if (id.isNotEmpty && !cp.activeCollectionIds.contains(id)) {
      cp.toggleCollectionId(id);
    }
    _collectionQuery = null;
    _focus.requestFocus();
    setState(() {});
  }

  void _updateWrapExpansion(double compactAvailableWidth) {
    final text = _promptCtrl.text;
    if (text.isEmpty) {
      _isExpandedByWrap = false;
      return;
    }
    if (text.contains('\n') || text.length > 400) {
      _isExpandedByWrap = true;
      return;
    }
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: GoogleFonts.inter(fontSize: 15, height: 1.4),
      ),
      maxLines: 1,
      textDirection: TextDirection.ltr,
    )..layout();

    // 20px hysteresis band prevents flickering when typing right at the wrap edge.
    final expandThreshold = math.max(80.0, compactAvailableWidth - 8.0);
    final collapseThreshold = math.max(60.0, compactAvailableWidth - 28.0);
    if (!_isExpandedByWrap && painter.width >= expandThreshold) {
      _isExpandedByWrap = true;
    } else if (_isExpandedByWrap && painter.width < collapseThreshold) {
      _isExpandedByWrap = false;
    }
    painter.dispose();
  }

  @override
  void dispose() {
    _imagePasteListener?.dispose();
    _promptCtrl.removeListener(_onTextChanged);
    _promptCtrl.dispose();
    _focus.dispose();
    _voiceController.dispose();
    _audioRecorder.dispose();
    super.dispose();
  }

  bool get _canSend {
    final cp = context.read<ChatProvider>();
    final attachmentsReady = cp.selectedFiles
        .every((f) => f.status == FileUploadStatus.ready);
    return _promptCtrl.text.trim().isNotEmpty &&
        attachmentsReady &&
        !cp.isSessionExpired &&
        !cp.isRateLimited;
  }

  void _send() {
    if (!_canSend || widget.isStreaming) return;
    final prompt = _promptCtrl.text.trim();
    widget.onSend(prompt: prompt);
    _promptCtrl.clear();
    _isExpandedByWrap = false;
    _focus.requestFocus();
  }

  void _showVoiceError(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  Future<void> _toggleVoice() async {
    if (_isTranscribing) return;
    HapticFeedback.selectionClick();

    if (!_isVoiceRecording) {
      try {
        final allowed = await _audioRecorder.hasPermission();
        if (!allowed) {
          _showVoiceError('Microphone permission is required for voice input.');
          return;
        }
        final encoder = kIsWeb ? AudioEncoder.opus : AudioEncoder.aacLc;
        final path = tempRecordingPath(kIsWeb ? 'webm' : 'm4a');
        await _audioRecorder.start(RecordConfig(encoder: encoder), path: path);
        if (!mounted) return;
        setState(() {
          _isVoiceRecording = true;
          if (!MediaQuery.disableAnimationsOf(context)) {
            _voiceController.repeat();
          }
        });
      } catch (e) {
        _showVoiceError('Could not start recording: $e');
      }
      return;
    }

    setState(() {
      _isVoiceRecording = false;
      _isTranscribing = true;
      _voiceController.stop();
    });

    String? recordedPath;
    try {
      recordedPath = await _audioRecorder.stop();
      if (recordedPath == null || recordedPath.isEmpty) {
        _showVoiceError('No audio was captured.');
        return;
      }
      final bytes = await readRecordedAudioBytes(recordedPath);
      if (bytes.isEmpty) {
        _showVoiceError('Recorded audio is empty.');
        return;
      }
      if (!mounted) return;
      final cp = context.read<ChatProvider>();
      final transcript = await cp.apiService.transcribeAudio(
        bytes,
        filename: recordingFilename(),
      );
      if (!mounted) return;
      if (transcript.isEmpty) {
        _showVoiceError('No speech detected. Please try again.');
        return;
      }
      final current = _promptCtrl.text.trim();
      final combined = current.isEmpty ? transcript : '$current $transcript';
      _promptCtrl.value = TextEditingValue(
        text: combined,
        selection: TextSelection.collapsed(offset: combined.length),
      );
      _focus.requestFocus();
    } catch (e) {
      _showVoiceError(e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (recordedPath != null && recordedPath.isNotEmpty) {
        await deleteRecordedAudioFile(recordedPath);
      }
      if (mounted) {
        setState(() => _isTranscribing = false);
      }
    }
  }

  String _hintFor(ChatProvider cp) {
    if (cp.isRateLimited) {
      final cd = formatAgentCountdown(
        Duration(seconds: cp.rateLimitRemainingSeconds),
      );
      return 'Limit reached · $cd';
    }
    if (cp.isMissionMode) return 'Describe what you want to build';
    if (cp.webSearchEnabled) return 'Ask a question to search the web...';
    if (cp.useParallelOrchestration) return 'Ask for multi-role analysis...';
    return 'Chat with Jinnling';
  }

  @override
  Widget build(BuildContext context) {
    final cp = context.watch<ChatProvider>();
    bool isPlanRunning = false;
    try {
      isPlanRunning =
          context.select<PlanningProvider, bool>((pp) => pp.isRunning);
    } on ProviderNotFoundException catch (_) {}
    final palette = AppPalette.of(context);
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final animDuration =
        disableAnimations ? Duration.zero : const Duration(milliseconds: 150);

    return SafeArea(
      top: false,
      child: LayoutBuilder(
        builder: (context, constraints) {
          // Reserve width for [+ modes], mic, send, gaps, and padding
          const rightControlsEstimate = 36 * 3 + 12;
          final leftControlEstimate = widget.attachmentButton != null ? 44 : 12;
          final compactFieldWidth = math.max(
            72.0,
            constraints.maxWidth - leftControlEstimate - rightControlsEstimate - 24,
          );
          _lastCompactFieldWidth = compactFieldWidth;
          _updateWrapExpansion(compactFieldWidth);

          final isExpanded = _isExpandedByWrap ||
              _promptCtrl.text.contains('\n') ||
              cp.selectedFiles.isNotEmpty ||
              _isVoiceRecording;

          final textField = TextField(
            key: _textFieldKey,
            controller: _promptCtrl,
            focusNode: _focus,
            enabled: !cp.isSessionExpired && !cp.isRateLimited,
            // Keep multiline active even when compact so Shift+Enter and pasted
            // newlines are never stripped before expanding.
            keyboardType: TextInputType.multiline,
            maxLines: 6,
            minLines: 1,
            textInputAction: TextInputAction.newline,
            textAlignVertical: TextAlignVertical.center,
            style: GoogleFonts.inter(
              fontSize: 15,
              height: 1.35,
              color: palette.text,
            ),
            decoration: InputDecoration(
              hintText: _hintFor(cp),
              hintMaxLines: 1,
              hintStyle: GoogleFonts.inter(
                fontSize: 15,
                height: 1.35,
                color: palette.muted,
              ).copyWith(overflow: TextOverflow.ellipsis),
              border: InputBorder.none,
              isDense: true,
              contentPadding: EdgeInsets.symmetric(vertical: isExpanded ? 4 : 0),
            ),
          );

          void syncPlanWithMode() {
            try {
              final pp = context.read<PlanningProvider>();
              final active = pp.currentPlan;
              if (!cp.isMissionMode ||
                  (active != null &&
                      (active.runState.isFinished ||
                          active.chatId != cp.currentChatId))) {
                pp.clearActivePlan();
              }
            } on ProviderNotFoundException catch (_) {}
          }

          final rightControls = Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _ModesMenuButton(
                palette: palette,
                enabled: !cp.isSessionExpired && !cp.isBusy,
                isPlanActive: cp.isMissionMode,
                isDeepActive: cp.useParallelOrchestration,
                deepEnabled: !cp.deepDisabled,
                isWebActive: cp.webSearchEnabled,
                onTogglePlan: () {
                  HapticFeedback.selectionClick();
                  cp.toggleMissionMode();
                  syncPlanWithMode();
                },
                onToggleDeep: () {
                  HapticFeedback.selectionClick();
                  cp.toggleParallelOrchestration();
                  syncPlanWithMode();
                },
                onToggleWeb: () {
                  HapticFeedback.selectionClick();
                  cp.toggleWebSearch();
                  syncPlanWithMode();
                },
              ),
              const SizedBox(width: 2),
              _buildMicButton(palette, cp),
              const SizedBox(width: 4),
              _buildSendStopButton(
                palette,
                disableAnimations,
                cp,
                isPlanRunning: isPlanRunning,
              ),
            ],
          );

          final Widget composerContent = isExpanded
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (cp.selectedFiles.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 10),
                        child: FileUploadBar(
                          files: cp.selectedFiles,
                          isDark: widget.isDark,
                          onRemove: cp.removeFile,
                          onAnalyze: (id) => cp.analyzeFile(id),
                          onClearAll: cp.clearFiles,
                        ),
                      ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
                      child: textField,
                    ),
                    if (_isVoiceRecording)
                      Padding(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 16, vertical: 6),
                        child: AnimatedBuilder(
                          animation: _voiceController,
                          builder: (context, _) {
                            return SizedBox(
                              height: 20,
                              width: double.infinity,
                              child: CustomPaint(
                                painter: ThoughtWavePainter(
                                  animationValue: _voiceController.value,
                                  color: palette.accent,
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(10, 2, 10, 10),
                      child: Row(
                        children: [
                          if (widget.attachmentButton != null)
                            widget.attachmentButton!,
                          const Spacer(),
                          rightControls,
                        ],
                      ),
                    ),
                  ],
                )
              : SizedBox(
                  height: 56,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    child: Row(
                      children: [
                        if (widget.attachmentButton != null) ...[
                          widget.attachmentButton!,
                          const SizedBox(width: 6),
                        ],
                        Expanded(child: textField),
                        const SizedBox(width: 6),
                        rightControls,
                      ],
                    ),
                  ),
                );

          final matchingCollections = _collectionQuery == null
              ? const <Map<String, dynamic>>[]
              : cp.collections.where((c) {
                  final name = (c['name'] ?? '').toString().toLowerCase();
                  final q = _collectionQuery!.toLowerCase();
                  return q.isEmpty || name.contains(q);
                }).toList();
          final selectedCollections = cp.collections
              .where((c) => cp.activeCollectionIds.contains(c['collection_id']))
              .toList();

          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (matchingCollections.isNotEmpty)
                Container(
                  margin: const EdgeInsets.only(bottom: 6),
                  constraints: const BoxConstraints(maxHeight: 168),
                  decoration: BoxDecoration(
                    color: palette.surface,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: palette.border),
                  ),
                  child: ListView.builder(
                    shrinkWrap: true,
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    itemCount: matchingCollections.length,
                    itemBuilder: (_, i) {
                      final col = matchingCollections[i];
                      final name = (col['name'] ?? '').toString();
                      final count = (col['file_ids'] as List?)?.length ?? 0;
                      return InkWell(
                        onTap: () => _selectCollection(cp, col),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                          child: Row(
                            children: [
                              Icon(Icons.folder_copy_outlined, size: 15, color: palette.accent),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  '#$name',
                                  overflow: TextOverflow.ellipsis,
                                  style: GoogleFonts.inter(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w500,
                                    color: palette.text,
                                  ),
                                ),
                              ),
                              Text(
                                '$count file${count == 1 ? '' : 's'}',
                                style: GoogleFonts.inter(fontSize: 11.5, color: palette.muted),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
              if (selectedCollections.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: selectedCollections
                        .map(
                          (col) => InputChip(
                            avatar: Icon(Icons.folder_copy_outlined, size: 14, color: palette.accent),
                            label: Text('#${col['name']}'),
                            visualDensity: VisualDensity.compact,
                            onDeleted: () => cp.removeCollectionId(
                              (col['collection_id'] ?? '').toString(),
                            ),
                          ),
                        )
                        .toList(),
                  ),
                ),
              Container(
                decoration: BoxDecoration(
                  color: palette.surface,
                  borderRadius: BorderRadius.circular(isExpanded ? 24 : 28),
                  border: Border.all(
                    color: _focus.hasFocus
                        ? palette.accent.withValues(alpha: 0.7)
                        : palette.border,
                    width: 1,
                  ),
                  boxShadow: widget.isDark
                      ? null
                      : [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.06),
                            blurRadius: 16,
                            offset: const Offset(0, 4),
                          ),
                        ],
                ),
                child: disableAnimations
                    ? composerContent
                    : AnimatedSize(
                        duration: animDuration,
                        curve: Curves.easeOutCubic,
                        alignment: Alignment.bottomCenter,
                        child: composerContent,
                      ),
              ),
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  'Jinnling can make mistakes. Double check responses.',
                  textAlign: TextAlign.center,
                  style: GoogleFonts.inter(
                    fontSize: 11.5,
                    color: palette.muted,
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildMicButton(AppPalette palette, ChatProvider cp) {
    return SizedBox(
      width: 36,
      height: 36,
      child: IconButton(
        onPressed: (cp.isSessionExpired || _isTranscribing) ? null : _toggleVoice,
        tooltip: _isTranscribing
            ? 'Transcribing...'
            : (_isVoiceRecording ? 'Stop voice input' : 'Voice input'),
        icon: _isTranscribing
            ? SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: palette.accent,
                ),
              )
            : Icon(
                _isVoiceRecording
                    ? Icons.stop_circle_outlined
                    : Icons.mic_none_rounded,
                size: 19,
                color: _isVoiceRecording ? palette.accent : palette.muted,
              ),
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints.tightFor(width: 36, height: 36),
      ),
    );
  }

  Widget _buildSendStopButton(
    AppPalette palette,
    bool disableAnimations,
    ChatProvider cp, {
    required bool isPlanRunning,
  }) {
    PlanningProvider? pp;
    try {
      pp = context.read<PlanningProvider>();
    } on ProviderNotFoundException catch (_) {}

    final isStop = widget.isStreaming || isPlanRunning;
    final enabled = isStop || _canSend;
    final fillColor = enabled ? palette.buttonBg : palette.disabledBg;
    final iconColor = enabled ? palette.buttonFg : palette.muted;

    return Semantics(
      button: true,
      enabled: enabled && !cp.isSessionExpired,
      label: isStop ? 'Stop generating' : 'Send message',
      child: GestureDetector(
        onTapDown:
            enabled ? (_) => setState(() => _isButtonPressed = true) : null,
        onTapUp:
            enabled ? (_) => setState(() => _isButtonPressed = false) : null,
        onTapCancel: () {
          if (_isButtonPressed) setState(() => _isButtonPressed = false);
        },
        onTap: cp.isSessionExpired || !enabled
            ? null
            : () {
                HapticFeedback.mediumImpact();
                if (isPlanRunning && pp != null) {
                  String? token;
                  try {
                    token = context.read<AuthProvider>().user?.token;
                  } on ProviderNotFoundException catch (_) {}
                  pp.stopPlan(token);
                } else if (widget.isStreaming) {
                  widget.onStop();
                } else {
                  _send();
                }
              },
        child: AnimatedScale(
          scale: _isButtonPressed ? 0.92 : 1.0,
          duration: disableAnimations
              ? Duration.zero
              : const Duration(milliseconds: 100),
          curve: Curves.easeOut,
          child: AnimatedContainer(
            duration: disableAnimations
                ? Duration.zero
                : const Duration(milliseconds: 150),
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: fillColor,
              shape: BoxShape.circle,
            ),
            child: Center(
              child: AnimatedSwitcher(
                duration: disableAnimations
                    ? Duration.zero
                    : const Duration(milliseconds: 150),
                child: Icon(
                  isStop ? Icons.stop_rounded : Icons.arrow_upward_rounded,
                  key: ValueKey(isStop),
                  size: 19,
                  color: iconColor,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ModesMenuButton extends StatefulWidget {
  final AppPalette palette;
  final bool enabled;
  final bool isPlanActive;
  final bool isDeepActive;
  final bool deepEnabled;
  final bool isWebActive;
  final VoidCallback onTogglePlan;
  final VoidCallback onToggleDeep;
  final VoidCallback onToggleWeb;

  const _ModesMenuButton({
    required this.palette,
    required this.enabled,
    required this.isPlanActive,
    required this.isDeepActive,
    this.deepEnabled = true,
    required this.isWebActive,
    required this.onTogglePlan,
    required this.onToggleDeep,
    required this.onToggleWeb,
  });

  @override
  State<_ModesMenuButton> createState() => _ModesMenuButtonState();
}

class _ModesMenuButtonState extends State<_ModesMenuButton> {
  final GlobalKey _anchorKey = GlobalKey();
  final OverlayPortalController _portalCtrl = OverlayPortalController();
  final FocusNode _menuFocus = FocusNode();
  Rect? _anchorRect;
  bool _isOpen = false;

  bool get _anyActive =>
      widget.isPlanActive || widget.isDeepActive || widget.isWebActive;

  @override
  void dispose() {
    _menuFocus.dispose();
    super.dispose();
  }

  void _toggle() {
    if (!widget.enabled) return;
    if (_isOpen) {
      _close();
    } else {
      final box = _anchorKey.currentContext?.findRenderObject() as RenderBox?;
      if (box != null && box.hasSize) {
        _anchorRect = box.localToGlobal(Offset.zero) & box.size;
      }
      _portalCtrl.show();
      setState(() => _isOpen = true);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _isOpen) _menuFocus.requestFocus();
      });
    }
  }

  void _close() {
    if (!_isOpen) return;
    _portalCtrl.hide();
    setState(() => _isOpen = false);
  }

  Widget _buildOverlay(BuildContext context) {
    final palette = widget.palette;
    final screen = MediaQuery.sizeOf(context);
    final anchor = _anchorRect;
    const menuWidth = 148.0;
    final left = anchor != null
        ? (anchor.center.dx - menuWidth / 2)
            .clamp(8.0, (screen.width - menuWidth - 8.0).clamp(8.0, screen.width))
        : 12.0;
    final bottom = anchor != null
        ? (screen.height - anchor.top + 8.0).clamp(8.0, screen.height - 64.0)
        : 80.0;
    return Stack(
      children: [
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onTap: _close,
            child: const SizedBox.expand(),
          ),
        ),
        Positioned(
          left: left,
          bottom: bottom,
          child: Focus(
            focusNode: _menuFocus,
            onKeyEvent: (_, event) {
              if (event is KeyDownEvent &&
                  event.logicalKey == LogicalKeyboardKey.escape) {
                _close();
                return KeyEventResult.handled;
              }
              return KeyEventResult.ignored;
            },
            child: BouncyPopoverTransition(
              alignment: Alignment.bottomCenter,
              slideOffset: const Offset(0, 0.1),
              child: Material(
                color: Colors.transparent,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                  decoration: BoxDecoration(
                    color: palette.surface,
                    borderRadius: BorderRadius.circular(22),
                    border: Border.all(color: palette.border),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black
                            .withValues(alpha: palette.isDark ? 0.42 : 0.12),
                        blurRadius: 16,
                        offset: const Offset(0, 6),
                      ),
                    ],
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _ModeToggleChip(
                        label: 'Deep',
                        tooltip: widget.deepEnabled
                            ? 'Several AI roles work together'
                            : 'Not enough limit left for Deep mode',
                        icon: Icons.psychology_outlined,
                        iconOnly: true,
                        isActive: widget.isDeepActive,
                        enabled: widget.enabled && widget.deepEnabled,
                        palette: palette,
                        onTap: widget.onToggleDeep,
                      ),
                      const SizedBox(width: 4),
                      _ModeToggleChip(
                        label: 'Plan',
                        tooltip: 'Review steps before running',
                        icon: Icons.flag_outlined,
                        iconOnly: true,
                        isActive: widget.isPlanActive,
                        enabled: widget.enabled,
                        palette: palette,
                        onTap: widget.onTogglePlan,
                      ),
                      const SizedBox(width: 4),
                      _ModeToggleChip(
                        label: 'Web',
                        tooltip: 'Search the web with sources',
                        icon: Icons.public_rounded,
                        iconOnly: true,
                        isActive: widget.isWebActive,
                        enabled: widget.enabled,
                        palette: palette,
                        onTap: widget.onToggleWeb,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = widget.palette;
    final fg = widget.enabled
        ? ((_isOpen || _anyActive) ? palette.accent : palette.muted)
        : palette.muted.withValues(alpha: 0.42);

    return OverlayPortal(
      controller: _portalCtrl,
      overlayChildBuilder: _buildOverlay,
      child: KeyedSubtree(
        key: _anchorKey,
        child: Tooltip(
          message: 'Modes (Deep, Plan, Web)',
          child: SizedBox(
            width: 36,
            height: 36,
            child: Stack(
              alignment: Alignment.center,
              children: [
                Material(
                  color: (_isOpen || _anyActive)
                      ? palette.accent.withValues(alpha: widget.enabled ? 0.14 : 0.06)
                      : Colors.transparent,
                  shape: const CircleBorder(),
                  child: InkWell(
                    key: const ValueKey('modes_menu_button'),
                    customBorder: const CircleBorder(),
                    onTap: widget.enabled ? _toggle : null,
                    child: Center(
                      child: Icon(
                        _isOpen ? Icons.close_rounded : Icons.tune_rounded,
                        size: 19,
                        color: fg,
                      ),
                    ),
                  ),
                ),
                if (_anyActive && !_isOpen)
                  Positioned(
                    top: 6,
                    right: 6,
                    child: Container(
                      width: 6,
                      height: 6,
                      decoration: BoxDecoration(
                        color: palette.accent,
                        shape: BoxShape.circle,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ModeToggleChip extends StatelessWidget {
  final String label;
  final String tooltip;
  final IconData icon;
  final bool iconOnly;
  final bool isActive;
  final bool enabled;
  final AppPalette palette;
  final VoidCallback onTap;

  const _ModeToggleChip({
    required this.label,
    required this.tooltip,
    required this.icon,
    required this.iconOnly,
    required this.isActive,
    required this.enabled,
    required this.palette,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final activeBg = palette.accent.withValues(alpha: enabled ? 0.14 : 0.06);
    final baseFg = isActive ? palette.accent : palette.muted;
    final fg = enabled ? baseFg : baseFg.withValues(alpha: 0.42);

    return Tooltip(
      message: iconOnly ? '$label — $tooltip' : tooltip,
      child: InkWell(
        onTap: enabled ? onTap : null,
        borderRadius: BorderRadius.circular(18),
        child: AnimatedContainer(
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 150),
          height: 36,
          width: iconOnly ? 36 : null,
          padding: iconOnly
              ? EdgeInsets.zero
              : const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            color: isActive ? activeBg : Colors.transparent,
            borderRadius: BorderRadius.circular(18),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 16, color: fg),
              if (!iconOnly) ...[
                const SizedBox(width: 4),
                Text(
                  label,
                  style: GoogleFonts.inter(
                    fontSize: 12.5,
                    fontWeight: isActive ? FontWeight.w600 : FontWeight.w500,
                    color: fg,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
