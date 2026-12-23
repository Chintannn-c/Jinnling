import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Minimal, accessible "Thinking" indicator shown while waiting for the first
/// assistant response token.
class ThinkingIndicator extends StatefulWidget {
  const ThinkingIndicator({super.key});

  @override
  State<ThinkingIndicator> createState() => _ThinkingIndicatorState();
}

class _ThinkingIndicatorState extends State<ThinkingIndicator>
    with TickerProviderStateMixin {
  static const Color _mascotGreen = Color(0xFF7ED957);
  static const Color _labelColor = Color(0xFF9A9A9A);
  static const double _dotSize = 8.0;
  static const double _dotGap = 5.0;
  static const double _dotDelayFraction = 0.2 / 1.2; // 0.2s delay in 1.2s loop

  late final AnimationController _fadeController;
  late final AnimationController _dotsController;
  late final AnimationController _floatController;
  late final Widget _mascotImage;
  bool _reduceMotion = false;
  bool _tickerEnabled = true;

  @override
  void initState() {
    super.initState();
    _fadeController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 150),
    );
    _dotsController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1200),
    );
    _floatController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2000),
    );
    _mascotImage = Image.asset(
      'assets/icon/jinnling_adaptive_foreground.png',
      width: 18,
      height: 18,
      cacheWidth: 54,
      cacheHeight: 54,
      fit: BoxFit.contain,
      errorBuilder: (_, _, _) => const Icon(
        Icons.auto_awesome_rounded,
        size: 18,
        color: _mascotGreen,
      ),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = MediaQuery.disableAnimationsOf(context);
    _tickerEnabled = TickerMode.valuesOf(context).enabled;
    _syncAnimations();
  }

  void _syncAnimations() {
    if (_reduceMotion) {
      _fadeController.value = 1.0;
      _dotsController.stop();
      _floatController.stop();
      return;
    }

    if (!_tickerEnabled) {
      _fadeController.stop();
      _dotsController.stop();
      _floatController.stop();
      return;
    }

    if (!_fadeController.isAnimating && _fadeController.value < 1.0) {
      _fadeController.forward();
    }
    if (!_dotsController.isAnimating) {
      _dotsController.repeat();
    }
    if (!_floatController.isAnimating) {
      _floatController.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _fadeController.dispose();
    _dotsController.dispose();
    _floatController.dispose();
    super.dispose();
  }

  double _dotOpacity(int index) {
    final t = (_dotsController.value - index * _dotDelayFraction) % 1.0;
    // Smooth pulse: 0.3 -> 1.0 -> 0.3 over the 1.2s loop.
    final wave = 0.5 - 0.5 * math.cos(t * 2 * math.pi);
    return 0.3 + 0.7 * wave;
  }

  @override
  Widget build(BuildContext context) {
    final disableAnimations = MediaQuery.disableAnimationsOf(context);

    final row = Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          ExcludeSemantics(
            child: disableAnimations
                ? _mascotImage
                : AnimatedBuilder(
                    animation: _floatController,
                    child: _mascotImage,
                    builder: (_, child) {
                      final eased =
                          Curves.easeInOut.transform(_floatController.value);
                      final dy = -2.0 + (4.0 * eased);
                      return Transform.translate(
                        offset: Offset(0, dy),
                        child: child,
                      );
                    },
                  ),
          ),
          const SizedBox(width: 20),
          ExcludeSemantics(
            child: disableAnimations
                ? _buildStaticDots()
                : AnimatedBuilder(
                    animation: _dotsController,
                    builder: (_, _) => Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (int i = 0; i < 3; i++) ...[
                          _dot(opacity: _dotOpacity(i)),
                          if (i < 2) const SizedBox(width: _dotGap),
                        ],
                      ],
                    ),
                  ),
          ),
          const SizedBox(width: 16),
          const Text(
            'Thinking',
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w500,
              color: _labelColor,
              height: 1.2,
            ),
          ),
        ],
      ),
    );

    final visual = RepaintBoundary(
      child: disableAnimations
          ? row
          : FadeTransition(
              opacity: _fadeController,
              child: row,
            ),
    );

    return Semantics(
      container: true,
      liveRegion: true,
      excludeSemantics: true,
      label: 'Thinking',
      child: visual,
    );
  }

  Widget _buildStaticDots() {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (int i = 0; i < 3; i++) ...[
          _dot(opacity: 0.65),
          if (i < 2) const SizedBox(width: _dotGap),
        ],
      ],
    );
  }

  Widget _dot({required double opacity}) {
    return Container(
      width: _dotSize,
      height: _dotSize,
      decoration: BoxDecoration(
        color: _labelColor.withValues(alpha: opacity),
        shape: BoxShape.circle,
      ),
    );
  }
}
