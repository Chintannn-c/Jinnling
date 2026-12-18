import 'dart:math' as math;
import 'package:flutter/material.dart';

/// Expressive animation states for [JinnlingMascot].
enum JinnlingMascotMood {
  idle,
  tracking,
  privacy,
  peeking,
  error,
  loading,
  celebrating,
}

/// Lightweight 2.5D layered genie-wisp mascot painted via [CustomPainter] + [RepaintBoundary].
///
/// Uses gradients and multi-plane parallax transform (no runtime blur or saveLayer loops)
/// to stay smooth at 60 fps on low-end devices while respecting reduced-motion settings.
class JinnlingMascot extends StatefulWidget {
  const JinnlingMascot({
    super.key,
    this.size = 64,
    this.mood = JinnlingMascotMood.idle,
    this.lookX = 0.0,
    this.lookY = 0.25,
    this.errorSignal = 0,
    this.celebrationProgress = 0.0,
    this.blinkOverride,
    this.showCodeGlyph = true,
  });

  final double size;
  final JinnlingMascotMood mood;

  /// Horizontal gaze / head-follow target in `[-1.0, 1.0]`.
  final double lookX;

  /// Vertical gaze / head-follow target in `[-1.0, 1.0]`.
  final double lookY;

  /// Incrementing counter that triggers a single crisp head-shake on errors.
  final int errorSignal;

  /// Normalized `[0.0, 1.0]` login-success leap/scale transition driven by parent.
  final double celebrationProgress;

  /// Optional `[0.0, 1.0]` blink amount (`0 = open`, `1 = closed`), e.g. from SplashScreen.
  final double? blinkOverride;

  final bool showCodeGlyph;

  @override
  State<JinnlingMascot> createState() => _JinnlingMascotState();
}

class _JinnlingMascotState extends State<JinnlingMascot>
    with TickerProviderStateMixin {
  late final AnimationController _ambientCtrl;
  late final AnimationController _errorCtrl;

  // Smoothed state values updated on each ambient tick or widget change (no setState).
  double _smoothLookX = 0.0;
  double _smoothLookY = 0.25;
  double _privacyWeight = 0.0;
  double _peekWeight = 0.0;
  bool _reduceMotion = false;
  bool _tickerEnabled = true;

  @override
  void initState() {
    super.initState();
    _smoothLookX = widget.lookX.clamp(-1.0, 1.0);
    _smoothLookY = widget.lookY.clamp(-1.0, 1.0);
    _privacyWeight = widget.mood == JinnlingMascotMood.privacy ? 1.0 : 0.0;
    _peekWeight = widget.mood == JinnlingMascotMood.peeking ? 1.0 : 0.0;

    // 3.6-second ambient loop handles gentle float, periodic blink, and loading bounce.
    _ambientCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 3600),
    )..addListener(_stepSmoothing);

    _errorCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 360),
    );
  }

  void _stepSmoothing() {
    final targetX = switch (widget.mood) {
      JinnlingMascotMood.tracking => widget.lookX.clamp(-1.0, 1.0),
      JinnlingMascotMood.peeking => -0.35,
      JinnlingMascotMood.privacy => -0.65,
      _ => 0.0,
    };
    final targetY = switch (widget.mood) {
      JinnlingMascotMood.tracking => widget.lookY.clamp(-1.0, 1.0),
      JinnlingMascotMood.privacy => -0.55,
      JinnlingMascotMood.peeking => 0.30,
      _ => 0.15,
    };
    final targetPrivacy = widget.mood == JinnlingMascotMood.privacy ? 1.0 : 0.0;
    final targetPeek = widget.mood == JinnlingMascotMood.peeking ? 1.0 : 0.0;

    const alpha = 0.22;
    _smoothLookX += (targetX - _smoothLookX) * alpha;
    _smoothLookY += (targetY - _smoothLookY) * alpha;
    _privacyWeight += (targetPrivacy - _privacyWeight) * alpha;
    _peekWeight += (targetPeek - _peekWeight) * alpha;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = MediaQuery.disableAnimationsOf(context);
    _tickerEnabled = TickerMode.valuesOf(context).enabled;
    _syncAmbientLoop();
  }

  @override
  void didUpdateWidget(covariant JinnlingMascot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.errorSignal != oldWidget.errorSignal && widget.errorSignal > 0) {
      if (!_reduceMotion) {
        _errorCtrl.forward(from: 0.0);
      }
    }
    if (_reduceMotion) {
      _smoothLookX = widget.lookX.clamp(-1.0, 1.0);
      _smoothLookY = widget.lookY.clamp(-1.0, 1.0);
      _privacyWeight = widget.mood == JinnlingMascotMood.privacy ? 1.0 : 0.0;
      _peekWeight = widget.mood == JinnlingMascotMood.peeking ? 1.0 : 0.0;
    }
    _syncAmbientLoop();
  }

  void _syncAmbientLoop() {
    final shouldRun = !_reduceMotion &&
        _tickerEnabled &&
        widget.mood != JinnlingMascotMood.celebrating &&
        widget.celebrationProgress == 0.0;
    if (shouldRun && !_ambientCtrl.isAnimating) {
      _ambientCtrl.repeat();
    } else if (!shouldRun && _ambientCtrl.isAnimating) {
      _ambientCtrl.stop();
    }
  }

  @override
  void dispose() {
    _ambientCtrl.removeListener(_stepSmoothing);
    _ambientCtrl.dispose();
    _errorCtrl.dispose();
    super.dispose();
  }

  double _computeBlink() {
    if (widget.blinkOverride != null) {
      return widget.blinkOverride!.clamp(0.0, 1.0);
    }
    if (_reduceMotion ||
        widget.mood == JinnlingMascotMood.celebrating ||
        widget.mood == JinnlingMascotMood.error) {
      return 0.0;
    }
    // Natural blink between 0.78 and 0.84 of the 3.6s loop.
    final v = _ambientCtrl.value;
    if (v >= 0.78 && v <= 0.84) {
      final p = (v - 0.78) / 0.06;
      return math.sin(p * math.pi).clamp(0.0, 1.0);
    }
    return 0.0;
  }

  @override
  Widget build(BuildContext context) {
    final anim = Listenable.merge(<Listenable>[_ambientCtrl, _errorCtrl]);

    return RepaintBoundary(
      child: SizedBox(
        width: widget.size,
        height: widget.size,
        child: AnimatedBuilder(
          animation: anim,
          builder: (context, _) {
            final t = _ambientCtrl.value;
            final phase = t * math.pi * 2.0;

            // Head shake on error
            final errT = _errorCtrl.value;
            final errShake = (_reduceMotion || errT == 0.0 || errT == 1.0)
                ? 0.0
                : math.sin(errT * math.pi * 5.0) * (1.0 - errT);

            // Vertical float & loading bounce
            double dy = 0.0;
            double sx = 1.0;
            double sy = 1.0;

            if (!_reduceMotion && widget.celebrationProgress == 0.0) {
              if (widget.mood == JinnlingMascotMood.loading) {
                final bounce = math.sin(phase * 3.0).abs();
                dy = -bounce * widget.size * 0.085;
                sy = 0.94 + bounce * 0.10;
                sx = 1.0 + (1.0 - sy) * 0.55;
              } else {
                dy = math.sin(phase) * widget.size * 0.032;
              }
            }

            // Celebration squash -> jump -> scale transition
            final c = widget.celebrationProgress.clamp(0.0, 1.0);
            if (c > 0.0) {
              if (_reduceMotion) {
                sx = 1.0 + c * 2.0;
                sy = sx;
              } else if (c < 0.24) {
                final p = Curves.easeOut.transform(c / 0.24);
                sx = 1.0 + 0.18 * p;
                sy = 1.0 - 0.20 * p;
                dy = widget.size * 0.08 * p;
              } else if (c < 0.55) {
                final p = Curves.easeOutCubic.transform((c - 0.24) / 0.31);
                sx = 1.18 - 0.26 * p;
                sy = 0.80 + 0.34 * p;
                dy = widget.size * (0.08 - 0.48 * p);
              } else {
                final p = Curves.easeInCubic.transform((c - 0.55) / 0.45);
                final scale = 1.02 + p * 18.0;
                sx = scale;
                sy = scale;
                dy = widget.size * -0.40 * (1.0 - p);
              }
            }

            final yaw = (_reduceMotion ? 0.0 : _smoothLookX * 0.24) +
                errShake * 0.22;
            final pitch = _reduceMotion ? 0.0 : -_smoothLookY * 0.16;

            final transform = Matrix4.identity()
              ..setEntry(3, 2, 0.0018)
              ..rotateY(yaw)
              ..rotateX(pitch);

            return Transform.translate(
              offset: Offset(errShake * widget.size * 0.09, dy),
              child: Transform(
                alignment: Alignment.center,
                transform: transform,
                child: Transform.scale(
                  scaleX: sx,
                  scaleY: sy,
                  child: CustomPaint(
                    size: Size.square(widget.size),
                    painter: _JinnlingMascotPainter(
                      lookX: _smoothLookX,
                      lookY: _smoothLookY,
                      blink: _computeBlink(),
                      privacyWeight: _privacyWeight,
                      peekWeight: _peekWeight,
                      isError: widget.mood == JinnlingMascotMood.error ||
                          (errT > 0.0 && errT < 1.0),
                      isCelebrating: c > 0.12,
                      floatPhase: phase,
                      showCodeGlyph: widget.showCodeGlyph,
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _JinnlingMascotPainter extends CustomPainter {
  const _JinnlingMascotPainter({
    required this.lookX,
    required this.lookY,
    required this.blink,
    required this.privacyWeight,
    required this.peekWeight,
    required this.isError,
    required this.isCelebrating,
    required this.floatPhase,
    required this.showCodeGlyph,
  });

  final double lookX;
  final double lookY;
  final double blink;
  final double privacyWeight;
  final double peekWeight;
  final bool isError;
  final bool isCelebrating;
  final double floatPhase;
  final bool showCodeGlyph;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;

    // 1. Soft floor shadow (shrinks subtly when mascot floats/jumps)
    final shadowWidth = w * 0.44;
    final shadowRect = Rect.fromCenter(
      center: Offset(w * 0.50, h * 0.93),
      width: shadowWidth,
      height: h * 0.075,
    );
    canvas.drawOval(
      shadowRect,
      Paint()
        ..shader = const RadialGradient(
          colors: [Color(0x401A2404), Color(0x001A2404)],
        ).createShader(shadowRect),
    );

    // 2. Main 2.5D Genie Wisp silhouette matching Icon artwork
    final bodyPath = Path()
      // Top-left curved tuft tip
      ..moveTo(w * 0.48, h * 0.13)
      ..cubicTo(
        w * 0.55,
        h * 0.12,
        w * 0.62,
        h * 0.21,
        w * 0.66,
        h * 0.30,
      )
      // Right rounded cheek
      ..cubicTo(
        w * 0.84,
        h * 0.39,
        w * 0.86,
        h * 0.66,
        w * 0.63,
        h * 0.70,
      )
      // Smooth inward taper toward curled genie tail
      ..cubicTo(
        w * 0.56,
        h * 0.71,
        w * 0.56,
        h * 0.80,
        w * 0.65,
        h * 0.80,
      )
      // Curled tail spiral outer-to-tip
      ..cubicTo(
        w * 0.73,
        h * 0.80,
        w * 0.73,
        h * 0.68,
        w * 0.65,
        h * 0.71,
      )
      ..cubicTo(
        w * 0.63,
        h * 0.72,
        w * 0.65,
        h * 0.75,
        w * 0.67,
        h * 0.74,
      )
      // Tail spiral inner edge returning to bottom swoop
      ..cubicTo(
        w * 0.71,
        h * 0.74,
        w * 0.69,
        h * 0.87,
        w * 0.54,
        h * 0.87,
      )
      // Bottom genie body swoop up to left cheek
      ..cubicTo(
        w * 0.40,
        h * 0.87,
        w * 0.36,
        h * 0.72,
        w * 0.31,
        h * 0.68,
      )
      ..cubicTo(
        w * 0.16,
        h * 0.60,
        w * 0.21,
        h * 0.37,
        w * 0.40,
        h * 0.28,
      )
      // Taper back to top tuft tip (pointing gently left)
      ..cubicTo(
        w * 0.49,
        h * 0.22,
        w * 0.51,
        h * 0.16,
        w * 0.48,
        h * 0.13,
      )
      ..close();

    final bodyRect = Rect.fromLTWH(w * 0.18, h * 0.12, w * 0.66, h * 0.76);
    final bodyPaint = Paint()
      ..shader = const RadialGradient(
        center: Alignment(-0.32, -0.38),
        radius: 1.05,
        colors: [
          Color(0xFFE6FF7A),
          Color(0xFFC6F432),
          Color(0xFF9DD122),
          Color(0xFF6B9912),
        ],
        stops: [0.0, 0.38, 0.76, 1.0],
      ).createShader(bodyRect);
    canvas.drawPath(bodyPath, bodyPaint);

    // Subtle crisp rim contour for contrast against light surfaces
    canvas.drawPath(
      bodyPath,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = math.max(0.8, w * 0.012)
        ..color = const Color(0x38385200),
    );

    // Glossy 2.5D top-left highlight (kept clipped cleanly inside body silhouette)
    canvas.save();
    canvas.clipPath(bodyPath);
    final sheenRect = Rect.fromCenter(
      center: Offset(w * 0.40, h * 0.35),
      width: w * 0.26,
      height: h * 0.15,
    );
    canvas.save();
    canvas.translate(sheenRect.center.dx, sheenRect.center.dy);
    canvas.rotate(-0.48);
    canvas.drawOval(
      Rect.fromCenter(
        center: Offset.zero,
        width: sheenRect.width,
        height: sheenRect.height,
      ),
      Paint()
        ..shader = const RadialGradient(
          colors: [Color(0x70FFFFFF), Color(0x00FFFFFF)],
        ).createShader(
          Rect.fromCenter(
            center: Offset.zero,
            width: sheenRect.width,
            height: sheenRect.height,
          ),
        ),
    );
    canvas.restore();
    canvas.restore();

    // 3. Facial plane with 2.5D parallax shift relative to body
    final faceShift = Offset(lookX * w * 0.036, lookY * h * 0.024);
    final leftEyeCenter = Offset(w * 0.39, h * 0.54) + faceShift;
    final rightEyeCenter = Offset(w * 0.63, h * 0.54) + faceShift;

    // Close / wink weights per eye
    final leftClosed = math.max(blink, privacyWeight).clamp(0.0, 1.0);
    // When peeking, right eye opens slightly to peek while left stays squinted.
    final rightClosed = peekWeight > 0.05
        ? (1.0 - peekWeight) * 0.85
        : math.max(blink, privacyWeight).clamp(0.0, 1.0);

    _drawEye(
      canvas,
      center: leftEyeCenter,
      radiusX: w * 0.062,
      radiusY: h * 0.076,
      closedAmount: leftClosed,
      gazeX: lookX,
      gazeY: lookY,
      isCelebrating: isCelebrating,
    );
    _drawEye(
      canvas,
      center: rightEyeCenter,
      radiusX: w * 0.062,
      radiusY: h * 0.076,
      closedAmount: rightClosed,
      gazeX: peekWeight > 0.05 ? -0.45 : lookX,
      gazeY: peekWeight > 0.05 ? 0.35 : lookY,
      isCelebrating: isCelebrating,
    );

    // Cute smile (flattens/worries briefly during error, opens wider celebrating)
    final smileCenter = Offset(w * 0.51, h * 0.60) + faceShift * 0.85;
    final smilePaint = Paint()
      ..color = const Color(0xFF1F2710)
      ..style = PaintingStyle.stroke
      ..strokeWidth = math.max(1.4, w * 0.028)
      ..strokeCap = StrokeCap.round;

    final smilePath = Path();
    if (isError) {
      smilePath
        ..moveTo(smileCenter.dx - w * 0.042, smileCenter.dy + h * 0.014)
        ..quadraticBezierTo(
          smileCenter.dx,
          smileCenter.dy - h * 0.010,
          smileCenter.dx + w * 0.042,
          smileCenter.dy + h * 0.014,
        );
    } else if (isCelebrating) {
      smilePath
        ..moveTo(smileCenter.dx - w * 0.055, smileCenter.dy - h * 0.008)
        ..quadraticBezierTo(
          smileCenter.dx,
          smileCenter.dy + h * 0.052,
          smileCenter.dx + w * 0.055,
          smileCenter.dy - h * 0.008,
        );
    } else {
      smilePath
        ..moveTo(smileCenter.dx - w * 0.045, smileCenter.dy)
        ..quadraticBezierTo(
          smileCenter.dx,
          smileCenter.dy + h * 0.036,
          smileCenter.dx + w * 0.045,
          smileCenter.dy,
        );
    }
    canvas.drawPath(smilePath, smilePaint);

    // 4. Floating </> glyph & sparkles (matches Image Icon.png upper-left motif)
    if (showCodeGlyph) {
      _drawCodeMotif(canvas, size, floatPhase);
    }
  }

  void _drawEye(
    Canvas canvas, {
    required Offset center,
    required double radiusX,
    required double radiusY,
    required double closedAmount,
    required double gazeX,
    required double gazeY,
    required bool isCelebrating,
  }) {
    if (isCelebrating) {
      // Happy upward ^ ^ arcs when jumping in celebration
      final arcPaint = Paint()
        ..color = const Color(0xFF171812)
        ..style = PaintingStyle.stroke
        ..strokeWidth = math.max(1.6, radiusX * 0.45)
        ..strokeCap = StrokeCap.round;
      final path = Path()
        ..moveTo(center.dx - radiusX, center.dy + radiusY * 0.15)
        ..quadraticBezierTo(
          center.dx,
          center.dy - radiusY * 0.70,
          center.dx + radiusX,
          center.dy + radiusY * 0.15,
        );
      canvas.drawPath(path, arcPaint);
      return;
    }

    if (closedAmount >= 0.78) {
      // Closed resting arc (privacy / full blink)
      final arcPaint = Paint()
        ..color = const Color(0xFF1D240F)
        ..style = PaintingStyle.stroke
        ..strokeWidth = math.max(1.5, radiusX * 0.42)
        ..strokeCap = StrokeCap.round;
      final path = Path()
        ..moveTo(center.dx - radiusX * 0.95, center.dy)
        ..quadraticBezierTo(
          center.dx,
          center.dy + radiusY * 0.45,
          center.dx + radiusX * 0.95,
          center.dy,
        );
      canvas.drawPath(path, arcPaint);
      return;
    }

    final openScaleY = (1.0 - closedAmount).clamp(0.18, 1.0);
    final eyeRect = Rect.fromCenter(
      center: center,
      width: radiusX * 2.0,
      height: radiusY * 2.0 * openScaleY,
    );

    canvas.drawOval(
      eyeRect,
      Paint()
        ..shader = const RadialGradient(
          center: Alignment(-0.25, -0.35),
          radius: 1.0,
          colors: [Color(0xFF2E291C), Color(0xFF14130F), Color(0xFF0A0A08)],
        ).createShader(eyeRect),
    );

    // Specular eye highlights shifting softly with gaze
    final pupilOffset = Offset(gazeX * radiusX * 0.28, gazeY * radiusY * 0.22);
    final hiCenter = center +
        Offset(-radiusX * 0.30, -radiusY * 0.34 * openScaleY) +
        pupilOffset;
    canvas.drawCircle(
      hiCenter,
      radiusX * 0.34,
      Paint()..color = const Color(0xF5FFFFFF),
    );
    canvas.drawCircle(
      center + Offset(radiusX * 0.28, radiusY * 0.32 * openScaleY) + pupilOffset * 0.5,
      radiusX * 0.14,
      Paint()..color = const Color(0x99E4FF7A),
    );
  }

  void _drawCodeMotif(Canvas canvas, Size size, double phase) {
    final w = size.width;
    final h = size.height;
    final bob = math.sin(phase + 0.9) * h * 0.018;
    final center = Offset(w * 0.19, h * 0.27 + bob);

    final stroke = Paint()
      ..color = const Color(0xFF3E5900)
      ..style = PaintingStyle.stroke
      ..strokeWidth = math.max(1.2, w * 0.024)
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    final innerFill = Paint()
      ..color = const Color(0xFFDDFE74)
      ..style = PaintingStyle.stroke
      ..strokeWidth = math.max(1.0, w * 0.017)
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    final s = w * 0.048;
    final path = Path()
      // <
      ..moveTo(center.dx - s * 0.75, center.dy - s * 0.65)
      ..lineTo(center.dx - s * 1.45, center.dy)
      ..lineTo(center.dx - s * 0.75, center.dy + s * 0.65)
      // /
      ..moveTo(center.dx + s * 0.25, center.dy - s * 0.80)
      ..lineTo(center.dx - s * 0.25, center.dy + s * 0.80)
      // >
      ..moveTo(center.dx + s * 0.75, center.dy - s * 0.65)
      ..lineTo(center.dx + s * 1.45, center.dy)
      ..lineTo(center.dx + s * 0.75, center.dy + s * 0.65);

    canvas.drawPath(path, stroke);
    canvas.drawPath(path, innerFill);

    // Tiny 4-point sparkles around </>
    _drawSparkle(canvas, Offset(w * 0.30, h * 0.17 + bob * 0.8), w * 0.028);
    _drawSparkle(canvas, Offset(w * 0.13, h * 0.36 + bob * 1.2), w * 0.020);
  }

  void _drawSparkle(Canvas canvas, Offset c, double r) {
    final p = Path()
      ..moveTo(c.dx, c.dy - r)
      ..quadraticBezierTo(c.dx, c.dy, c.dx + r, c.dy)
      ..quadraticBezierTo(c.dx, c.dy, c.dx, c.dy + r)
      ..quadraticBezierTo(c.dx, c.dy, c.dx - r, c.dy)
      ..quadraticBezierTo(c.dx, c.dy, c.dx, c.dy - r)
      ..close();
    canvas.drawPath(p, Paint()..color = const Color(0xFF4D6B00));
    canvas.drawPath(
      p,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.6
        ..color = const Color(0xFFDDFE74),
    );
  }

  @override
  bool shouldRepaint(covariant _JinnlingMascotPainter oldDelegate) =>
      oldDelegate.lookX != lookX ||
      oldDelegate.lookY != lookY ||
      oldDelegate.blink != blink ||
      oldDelegate.privacyWeight != privacyWeight ||
      oldDelegate.peekWeight != peekWeight ||
      oldDelegate.isError != isError ||
      oldDelegate.isCelebrating != isCelebrating ||
      oldDelegate.floatPhase != floatPhase ||
      oldDelegate.showCodeGlyph != showCodeGlyph;
}