import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Single gateway for mobile-only haptic feedback during AI reply streaming.
///
/// Strictly restricted to native Android and iOS apps (`!kIsWeb`), so mobile
/// web browsers and desktop targets never trigger haptics.
class HapticService {
  HapticService({
    bool? isSupportedOverride,
    Duration minSelectionInterval = const Duration(milliseconds: 120),
    Future<void> Function()? onSelectionClick,
    Future<void> Function()? onLightImpact,
    DateTime Function()? now,
  }) : _isSupportedOverride = isSupportedOverride,
       _minSelectionInterval = minSelectionInterval,
       _onSelectionClick = onSelectionClick ?? HapticFeedback.selectionClick,
       _onLightImpact = onLightImpact ?? HapticFeedback.lightImpact,
       _now = now ?? DateTime.now;

  static final HapticService instance = HapticService();

  final bool? _isSupportedOverride;
  final Duration _minSelectionInterval;
  final Future<void> Function() _onSelectionClick;
  final Future<void> Function() _onLightImpact;
  final DateTime Function() _now;

  bool enabled = true;
  bool isAppForeground = true;
  bool isChatVisible = false;
  DateTime? _lastWordHapticAt;

  /// True only on native Android or iOS apps (excludes web & phone browsers).
  bool get isSupportedPlatform {
    final override = _isSupportedOverride;
    if (override != null) return override;
    return !kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.android ||
            defaultTargetPlatform == TargetPlatform.iOS);
  }

  bool get _canFire =>
      isSupportedPlatform && enabled && isAppForeground && isChatVisible;

  /// Throttled subtle tick while words appear (at most once per 120ms).
  void onWordRevealed() {
    if (!_canFire) return;
    final current = _now();
    final last = _lastWordHapticAt;
    if (last != null && current.difference(last) < _minSelectionInterval) {
      return;
    }
    _lastWordHapticAt = current;
    _onSelectionClick().ignore();
  }

  /// Single light impact when a reply finishes successfully
  /// (never called after Stop, error, or loading old messages).
  void onReplyCompleted() {
    if (!_canFire) return;
    _lastWordHapticAt = null;
    _onLightImpact().ignore();
  }

  void resetThrottle() {
    _lastWordHapticAt = null;
  }
}
