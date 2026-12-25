import 'dart:async';

/// Buffers streamed text chunks and reveals whole words at a steady cadence
/// using a single periodic [Timer].
class WordRevealBuffer {
  WordRevealBuffer({
    required this.onEmit,
    this.stepInterval = const Duration(milliseconds: 50),
    this.maxUnbrokenChars = 24,
  });

  final void Function(String fullRevealed, int wordsAdded) onEmit;
  final Duration stepInterval;
  final int maxUnbrokenChars;

  final StringBuffer _revealed = StringBuffer();
  String _pending = '';
  Timer? _timer;
  Timer? _drainTimer;
  Completer<void>? _drainCompleter;
  bool _streamEnded = false;
  bool _cancelled = false;

  String get revealedText => _revealed.toString();
  String get pendingText => _pending;
  bool get hasPending => _pending.isNotEmpty;
  bool get isActive => _timer?.isActive ?? false;

  /// Append an incoming stream chunk into the pending buffer.
  void push(String chunk) {
    if (_cancelled || chunk.isEmpty) return;
    _pending += chunk;
    _timer ??= Timer.periodic(stepInterval, (_) => _tick());
  }

  /// Mark that no more chunks will arrive from the server, allowing any
  /// final trailing word without trailing whitespace to be revealed cleanly.
  void markStreamEnded() {
    _streamEnded = true;
    if (_pending.isNotEmpty && _timer == null && !_cancelled) {
      _timer = Timer.periodic(stepInterval, (_) => _tick());
    }
  }

  /// Smoothly finish revealing every remaining buffered word, with a bounded
  /// total drain time so very long replies never stall completion.
  Future<void> drain({Duration maxWait = const Duration(milliseconds: 120)}) {
    markStreamEnded();
    if (_cancelled || _pending.isEmpty) {
      return Future.value();
    }
    _drainCompleter ??= Completer<void>();
    final completer = _drainCompleter!;
    if (maxWait > Duration.zero && _drainTimer == null) {
      _drainTimer = Timer(maxWait, () {
        _drainTimer = null;
        if (!_cancelled && _pending.isNotEmpty && !completer.isCompleted) {
          flush();
        }
      });
    }
    return completer.future;
  }

  /// Synchronously emit one reveal step (public for deterministic unit tests).
  int stepOnce() {
    if (_cancelled || _pending.isEmpty) {
      _stopTimer();
      return 0;
    }

    final wordsPerTick = _computeBatchSize(_pending);
    var emitted = 0;
    for (var i = 0; i < wordsPerTick; i++) {
      final token = _takeNextToken();
      if (token == null) break;
      _revealed.write(token);
      emitted++;
    }

    if (emitted > 0) {
      onEmit(_revealed.toString(), emitted);
    }

    if (_pending.isEmpty) {
      _stopTimer();
      _completeDrain();
    }
    return emitted;
  }

  void _completeDrain() {
    _drainTimer?.cancel();
    _drainTimer = null;
    final c = _drainCompleter;
    _drainCompleter = null;
    if (c != null && !c.isCompleted) {
      c.complete();
    }
  }

  /// Immediately reveal every remaining buffered word and stop the timer.
  void flush() {
    _stopTimer();
    if (_cancelled || _pending.isEmpty) {
      _completeDrain();
      return;
    }
    final remaining = _pending;
    _pending = '';
    _revealed.write(remaining);
    onEmit(_revealed.toString(), _estimateWordCount(remaining).clamp(1, 999));
    _completeDrain();
  }

  /// Cancel the timer and discard all unshown pending text.
  /// Already-revealed text stays available via [revealedText].
  void cancel() {
    _cancelled = true;
    _stopTimer();
    _pending = '';
    _completeDrain();
  }

  /// Reset buffer for reuse.
  void reset() {
    _stopTimer();
    _cancelled = false;
    _streamEnded = false;
    _pending = '';
    _revealed.clear();
  }

  void dispose() {
    cancel();
  }

  void _tick() {
    stepOnce();
  }

  void _stopTimer() {
    _timer?.cancel();
    _timer = null;
    _drainTimer?.cancel();
    _drainTimer = null;
  }

  /// Keep reveal cadence smooth while draining fast bursts without lagging behind.
  int _computeBatchSize(String buffer) {
    final backlog = _estimateWordCount(buffer);
    if (backlog > 80) return 16;
    if (backlog > 30) return 8;
    if (backlog > 12) return 4;
    return 1;
  }

  static final RegExp _wsBoundary = RegExp(r'\s+');

  int _estimateWordCount(String text) {
    if (text.isEmpty) return 0;
    final matches = _wsBoundary.allMatches(text).length;
    if (matches == 0) {
      return (text.length / 8).ceil();
    }
    return matches + 1;
  }

  /// Pop the next displayable token:
  /// - Preserves newlines as standalone or trailing breaks.
  /// - Waits for whitespace before releasing a partial word split across chunks
  ///   (unless stream ended or token exceeds [maxUnbrokenChars]).
  /// - Breaks spaceless text (e.g. CJK or very long tokens) safely at rune boundaries.
  String? _takeNextToken() {
    if (_pending.isEmpty) return null;

    // 1. Emit leading whitespace/newlines together (or single newline).
    final firstUnit = _pending.codeUnitAt(0);
    if (_isWhitespaceUnit(firstUnit)) {
      if (firstUnit == 0x0A /* \n */) {
        final out = _pending.substring(0, 1);
        _pending = _pending.substring(1);
        return out;
      }
      var end = 1;
      while (end < _pending.length &&
          _isWhitespaceUnit(_pending.codeUnitAt(end)) &&
          _pending.codeUnitAt(end) != 0x0A) {
        end++;
      }
      final out = _pending.substring(0, end);
      _pending = _pending.substring(end);
      return out;
    }

    // 2. Find end of the current non-whitespace word.
    final match = _wsBoundary.firstMatch(_pending);
    if (match != null) {
      var wordEnd = match.start;
      // Include trailing inline spaces (not newlines) with the word for natural flow.
      final wsEnd = match.end;
      if (_pending.codeUnitAt(match.start) != 0x0A && wsEnd > wordEnd) {
        // Keep trailing spaces up to (excluding) any newline.
        var attachEnd = wordEnd;
        while (attachEnd < wsEnd && _pending.codeUnitAt(attachEnd) != 0x0A) {
          attachEnd++;
        }
        wordEnd = attachEnd;
      }
      final out = _pending.substring(0, wordEnd);
      _pending = _pending.substring(wordEnd);
      return out;
    }

    // 3. No whitespace boundary yet.
    if (_streamEnded) {
      final out = _pending;
      _pending = '';
      return out;
    }

    // Spaceless text or very long unbroken token (e.g., CJK, URL, minified code).
    if (_pending.length >= maxUnbrokenChars) {
      final slice = _takeRuneSafePrefix(_pending, 6);
      _pending = _pending.substring(slice.length);
      return slice;
    }

    // Hold partial word until the next chunk finishes it or stream ends.
    return null;
  }

  String _takeRuneSafePrefix(String text, int maxRunes) {
    final runes = text.runes.iterator;
    final sb = StringBuffer();
    var count = 0;
    while (count < maxRunes && runes.moveNext()) {
      sb.writeCharCode(runes.current);
      count++;
    }
    return sb.toString();
  }

  bool _isWhitespaceUnit(int unit) {
    return unit == 0x20 || unit == 0x09 || unit == 0x0A || unit == 0x0D;
  }
}
