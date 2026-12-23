import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

/// App-level pointer position (logical global coordinates), updated once in
/// `MaterialApp.builder`. `null` when cursor leaves window or finger lifts.
final ValueNotifier<Offset?> globalPointer = ValueNotifier<Offset?>(null);

int _activeMascotCount = 0;

void _updateGlobalPointer(Offset? pos) {
  if (_activeMascotCount > 0 || pos == null) {
    globalPointer.value = pos;
  }
}

/// Wraps the app root once so every [FloatingMascot] tracks the cursor (web) or
/// touch point (Android) without blocking taps, scrolling, text input, or dialogs.
class GlobalPointerTracker extends StatelessWidget {
  const GlobalPointerTracker({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      opaque: false,
      onHover: kIsWeb ? (e) => _updateGlobalPointer(e.position) : null,
      onExit: kIsWeb ? (_) => _updateGlobalPointer(null) : null,
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: (e) => _updateGlobalPointer(e.position),
        onPointerMove: (e) => _updateGlobalPointer(e.position),
        onPointerUp: (_) {
          if (!kIsWeb) _updateGlobalPointer(null);
        },
        onPointerCancel: (_) {
          if (!kIsWeb) _updateGlobalPointer(null);
        },
        child: child,
      ),
    );
  }
}

/// Mutable repaint payload for the mascot's face and subtle body tilt.
/// Avoids calling `setState` on every pointer move.
class _MascotFaceState extends ChangeNotifier {
  double lookX = 0.0;
  double lookY = 0.0;
  double sadWeight = 0.0;
  bool hovering = false;

  void notify() => notifyListeners();
}

/// Freely hovering transparent mascot that watches the global pointer,
/// turns sad for 2 seconds on click/tap, and stays ultra-lightweight by
/// separating static body painting from face-only repaints.
class FloatingMascot extends StatefulWidget {
  const FloatingMascot({
    super.key,
    this.size,
    this.child,
    this.assetPath = 'assets/icon/jinnling_adaptive_foreground.png',
  });

  /// Explicit mascot size; defaults to 180px on wide screens and 120px on phones.
  final double? size;

  /// Optional custom widget (e.g. animated JinnlingMascot); defaults to layered CustomPainter.
  final Widget? child;

  /// Kept for backwards compatibility with existing callers.
  final String assetPath;

  @override
  State<FloatingMascot> createState() => _FloatingMascotState();
}

class _FloatingMascotState extends State<FloatingMascot>
    with TickerProviderStateMixin {
  late final AnimationController _floatCtrl;
  late final Animation<double> _floatAnim;
  late final AnimationController _bounceCtrl;
  late final Ticker _easeTicker;
  final _MascotFaceState _faceState = _MascotFaceState();
  final GlobalKey _anchorKey = GlobalKey();
  AppLifecycleListener? _lifecycle;
  Timer? _sadTimer;

  double _targetLookX = 0.0;
  double _targetLookY = 0.0;
  double _targetSad = 0.0;
  bool _disableAnimations = false;
  bool _tickerEnabled = true;
  bool _appVisible = true;
  bool _started = false;

  bool get _canAnimate => !_disableAnimations && _tickerEnabled && _appVisible;

  @override
  void initState() {
    super.initState();
    _floatCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2500),
    );
    _floatAnim = CurvedAnimation(parent: _floatCtrl, curve: Curves.easeInOut);
    _bounceCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 360),
    );
    _easeTicker = createTicker(_onEaseTick);
    _activeMascotCount++;
    globalPointer.addListener(_onGlobalPointerChanged);

    _lifecycle = AppLifecycleListener(
      onStateChange: (state) {
        _appVisible = state == AppLifecycleState.resumed;
        _syncLoops();
      },
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _disableAnimations = MediaQuery.disableAnimationsOf(context);
    _tickerEnabled = TickerMode.valuesOf(context).enabled;
    _syncLoops();
  }

  void _syncLoops() {
    if (!_canAnimate) {
      _floatCtrl.stop();
      _bounceCtrl.stop();
      if (_easeTicker.isActive) _easeTicker.stop();
      if (_disableAnimations) {
        _floatCtrl.value = 0.5;
        _faceState.lookX = _targetLookX;
        _faceState.lookY = _targetLookY;
        _faceState.sadWeight = _targetSad;
        _faceState.notify();
      }
      return;
    }
    if (!_started || !_floatCtrl.isAnimating) {
      _started = true;
      _floatCtrl.repeat(reverse: true);
    }
    _ensureEaseTicker();
  }

  void _ensureEaseTicker() {
    if (!_canAnimate) return;
    if (!_easeTicker.isActive && !_isAtTarget()) {
      _easeTicker.start();
    }
  }

  bool _isAtTarget() {
    const eps = 0.004;
    return (_targetLookX - _faceState.lookX).abs() < eps &&
        (_targetLookY - _faceState.lookY).abs() < eps &&
        (_targetSad - _faceState.sadWeight).abs() < eps;
  }

  void _onEaseTick(Duration _) {
    const alpha = 0.18;
    _faceState.lookX += (_targetLookX - _faceState.lookX) * alpha;
    _faceState.lookY += (_targetLookY - _faceState.lookY) * alpha;
    _faceState.sadWeight += (_targetSad - _faceState.sadWeight) * alpha;

    if (_isAtTarget()) {
      _faceState.lookX = _targetLookX;
      _faceState.lookY = _targetLookY;
      _faceState.sadWeight = _targetSad;
      _faceState.notify();
      _easeTicker.stop();
      return;
    }
    _faceState.notify();
  }

  void _onGlobalPointerChanged() {
    if (!mounted) return;
    final pointer = globalPointer.value;
    if (pointer == null) {
      _targetLookX = 0.0;
      _targetLookY = 0.0;
      _ensureEaseTicker();
      return;
    }
    final box = _anchorKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize || !box.attached) return;

    final center = box.localToGlobal(box.size.center(Offset.zero));
    final dx = pointer.dx - center.dx;
    final dy = pointer.dy - center.dy;
    final dist = math.sqrt(dx * dx + dy * dy);
    if (dist < 1.0) {
      _targetLookX = 0.0;
      _targetLookY = 0.0;
    } else {
      // Smooth saturation so nearby pointers give crisp gaze without jumping.
      final norm = (dist / 220.0).clamp(0.0, 1.0);
      _targetLookX = (dx / dist) * norm;
      _targetLookY = (dy / dist) * norm;
    }
    if (_disableAnimations) {
      _faceState.lookX = _targetLookX;
      _faceState.lookY = _targetLookY;
      _faceState.notify();
    } else {
      _ensureEaseTicker();
    }
  }

  void _onTap() {
    _targetSad = 1.0;
    _sadTimer?.cancel();
    _sadTimer = Timer(const Duration(seconds: 2), () {
      if (!mounted) return;
      _targetSad = 0.0;
      if (_disableAnimations) {
        _faceState.sadWeight = 0.0;
        _faceState.notify();
      } else {
        _ensureEaseTicker();
      }
    });
    if (_disableAnimations) {
      _faceState.sadWeight = 1.0;
      _faceState.notify();
    } else {
      _bounceCtrl.forward(from: 0);
      _ensureEaseTicker();
    }
  }

  @override
  void dispose() {
    globalPointer.removeListener(_onGlobalPointerChanged);
    if (_activeMascotCount > 0) _activeMascotCount--;
    _sadTimer?.cancel();
    _lifecycle?.dispose();
    _easeTicker.dispose();
    _floatCtrl.dispose();
    _bounceCtrl.dispose();
    _faceState.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final screenW = MediaQuery.sizeOf(context).width;
    final effectiveSize = widget.size ?? (screenW >= 800 ? 180.0 : 120.0);

    // Static body is painted once; face repaints independently via _faceState.
    final layeredMascot = widget.child ??
        SizedBox.square(
          dimension: effectiveSize,
          child: Stack(
            fit: StackFit.expand,
            children: [
              const RepaintBoundary(
                child: CustomPaint(painter: _MascotBodyPainter()),
              ),
              RepaintBoundary(
                child: CustomPaint(
                  painter: _MascotFacePainter(state: _faceState),
                ),
              ),
            ],
          ),
        );

    final transformListenables = Listenable.merge([_floatAnim, _bounceCtrl, _faceState]);

    return RepaintBoundary(
      child: MouseRegion(
        opaque: false,
        onEnter: kIsWeb
            ? (_) {
                _faceState.hovering = true;
                _faceState.notify();
              }
            : null,
        onExit: kIsWeb
            ? (_) {
                _faceState.hovering = false;
                _faceState.notify();
              }
            : null,
        child: GestureDetector(
          behavior: HitTestBehavior.translucent,
          onTap: _onTap,
          child: SizedBox(
            key: _anchorKey,
            width: effectiveSize,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                AnimatedBuilder(
                  animation: transformListenables,
                  child: layeredMascot,
                  builder: (context, child) {
                    final t = _disableAnimations ? 0.5 : _floatAnim.value;
                    final dy = _disableAnimations ? 0.0 : (-5.0 + 10.0 * t);
                    final b = _bounceCtrl.value;
                    final bounceScale = b == 0.0 || b == 1.0
                        ? 1.0
                        : 1.0 + 0.12 * (b < 0.4 ? (b / 0.4) : (1.0 - (b - 0.4) / 0.6));
                    final hoverScale = (kIsWeb && _faceState.hovering && !_disableAnimations)
                        ? 1.05
                        : 1.0;
                    final scale = hoverScale * bounceScale;

                    final rx = _disableAnimations ? 0.0 : -_faceState.lookY * 0.10;
                    final ry = _disableAnimations ? 0.0 : _faceState.lookX * 0.10;

                    final transform = Matrix4.identity()
                      ..setEntry(3, 2, 0.001)
                      ..translateByDouble(0.0, dy, 0.0, 1.0)
                      ..rotateX(rx)
                      ..rotateY(ry)
                      ..scaleByDouble(scale, scale, 1.0, 1.0);

                    return Transform(
                      alignment: Alignment.center,
                      transform: transform,
                      child: child,
                    );
                  },
                ),
                AnimatedBuilder(
                  animation: _floatAnim,
                  builder: (context, _) {
                    final t = _disableAnimations ? 0.5 : _floatAnim.value;
                    final shadowScale = 0.72 + 0.28 * t;
                    final shadowAlpha = 0.12 + 0.18 * t;
                    return Transform.scale(
                      scaleX: shadowScale,
                      scaleY: shadowScale,
                      child: Container(
                        width: effectiveSize * 0.46,
                        height: (effectiveSize * 0.08).clamp(6.0, 16.0),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.all(
                            Radius.elliptical(effectiveSize * 0.23, effectiveSize * 0.04),
                          ),
                          color: Colors.black.withValues(alpha: shadowAlpha),
                        ),
                      ),
                    );
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Static body layer — never repainted when pointer moves.
class _MascotBodyPainter extends CustomPainter {
  const _MascotBodyPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;

    final bodyPath = Path()
      ..moveTo(w * 0.48, h * 0.13)
      ..cubicTo(w * 0.55, h * 0.12, w * 0.62, h * 0.21, w * 0.66, h * 0.30)
      ..cubicTo(w * 0.84, h * 0.39, w * 0.86, h * 0.66, w * 0.63, h * 0.70)
      ..cubicTo(w * 0.57, h * 0.78, w * 0.56, h * 0.85, w * 0.45, h * 0.87)
      ..cubicTo(w * 0.34, h * 0.89, w * 0.28, h * 0.82, w * 0.33, h * 0.75)
      ..cubicTo(w * 0.36, h * 0.71, w * 0.41, h * 0.74, w * 0.39, h * 0.79)
      ..cubicTo(w * 0.38, h * 0.81, w * 0.42, h * 0.81, w * 0.44, h * 0.77)
      ..cubicTo(w * 0.46, h * 0.74, w * 0.42, h * 0.70, w * 0.38, h * 0.69)
      ..cubicTo(w * 0.16, h * 0.64, w * 0.17, h * 0.37, w * 0.37, h * 0.29)
      ..cubicTo(w * 0.43, h * 0.25, w * 0.46, h * 0.18, w * 0.48, h * 0.13)
      ..close();

    final bounds = Rect.fromLTWH(w * 0.16, h * 0.12, w * 0.70, h * 0.77);
    canvas.drawPath(
      bodyPath,
      Paint()
        ..shader = const RadialGradient(
          center: Alignment(-0.28, -0.36),
          radius: 1.05,
          colors: [
            Color(0xFFE7FF96),
            Color(0xFFB7EC3D),
            Color(0xFF83B81B),
            Color(0xFF557D0D),
          ],
          stops: [0.0, 0.34, 0.74, 1.0],
        ).createShader(bounds),
    );

    // Subtle rim contour
    canvas.drawPath(
      bodyPath,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = math.max(0.8, w * 0.012)
        ..color = const Color(0x38385200),
    );

    // Glossy 2.5D top-left highlight
    canvas.save();
    canvas.clipPath(bodyPath);
    final sheenCenter = Offset(w * 0.40, h * 0.35);
    canvas.translate(sheenCenter.dx, sheenCenter.dy);
    canvas.rotate(-0.48);
    final sheenRect = Rect.fromCenter(center: Offset.zero, width: w * 0.26, height: h * 0.15);
    canvas.drawOval(
      sheenRect,
      Paint()
        ..shader = const RadialGradient(
          colors: [Color(0x70FFFFFF), Color(0x00FFFFFF)],
        ).createShader(sheenRect),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _MascotBodyPainter oldDelegate) => false;
}

/// Dynamic face layer — only repaints when [_MascotFaceState] changes.
class _MascotFacePainter extends CustomPainter {
  _MascotFacePainter({required this.state}) : super(repaint: state);

  final _MascotFaceState state;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final lx = state.lookX;
    final ly = state.lookY;
    final sad = state.sadWeight;

    // Subtle parallax shift + lowered eyes when sad
    final faceShift = Offset(lx * w * 0.032, ly * h * 0.022 + sad * h * 0.022);
    final leftCenter = Offset(w * 0.39, h * 0.51) + faceShift;
    final rightCenter = Offset(w * 0.63, h * 0.51) + faceShift;

    _drawEye(canvas, leftCenter, w * 0.068, h * 0.082, lx, ly, sad);
    _drawEye(canvas, rightCenter, w * 0.068, h * 0.082, lx, ly, sad);

    // Happy smile morphs smoothly into sad downturned mouth when sad > 0
    final mouthCenter = Offset(w * 0.51, h * 0.59 + sad * h * 0.024) + faceShift * 0.85;
    final mouthPaint = Paint()
      ..color = const Color(0xFF1F2710)
      ..style = PaintingStyle.stroke
      ..strokeWidth = math.max(1.6, w * 0.026)
      ..strokeCap = StrokeCap.round;

    final endY = mouthCenter.dy + sad * h * 0.016;
    final ctrlY = mouthCenter.dy + (1.0 - sad * 2.0) * h * 0.038;
    final mouthPath = Path()
      ..moveTo(mouthCenter.dx - w * 0.048, endY)
      ..quadraticBezierTo(mouthCenter.dx, ctrlY, mouthCenter.dx + w * 0.048, endY);
    canvas.drawPath(mouthPath, mouthPaint);
  }

  void _drawEye(
    Canvas canvas,
    Offset center,
    double rx,
    double ry,
    double lx,
    double ly,
    double sad,
  ) {
    final socketRect = Rect.fromCenter(center: center, width: rx * 2, height: ry * 2);
    final socketPath = Path()..addOval(socketRect);

    // Dark socket base (slight warm depth matching artwork)
    canvas.drawPath(socketPath, Paint()..color = const Color(0xFF191B10));

    // Clip pupil + highlights strictly inside eye socket
    canvas.save();
    canvas.clipPath(socketPath);
    final pupilOffset = Offset(lx * rx * 0.34, ly * ry * 0.30 + sad * ry * 0.16);
    final pupilCenter = center + pupilOffset;
    canvas.drawOval(
      Rect.fromCenter(center: pupilCenter, width: rx * 1.48, height: ry * 1.48),
      Paint()..color = const Color(0xFF0A0C06),
    );
    // Crisp specular highlights
    canvas.drawCircle(
      pupilCenter + Offset(-rx * 0.28, -ry * 0.30),
      rx * 0.24,
      Paint()..color = const Color(0xEEFFFFFF),
    );
    canvas.drawCircle(
      pupilCenter + Offset(rx * 0.22, ry * 0.24),
      rx * 0.11,
      Paint()..color = const Color(0x88FFFFFF),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _MascotFacePainter oldDelegate) => true;
}
