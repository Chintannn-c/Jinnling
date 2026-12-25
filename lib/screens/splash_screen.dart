import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import '../theme/app_palette.dart';
import '../theme/motion.dart';
import '../widgets/jinnling_mascot.dart';

/// Theme-aware splash: the mascot drops in with ripples, blinks, the name
/// rises letter by letter, then the mascot floats while loading continues.
class SplashScreen extends StatefulWidget {
  const SplashScreen({super.key});

  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen>
    with TickerProviderStateMixin {
  static const _title = 'Jinnling';

  late final AnimationController _entrance = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1300),
  );
  late final AnimationController _float = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1400),
  );
  bool _started = false;

  @override
  void initState() {
    super.initState();
    _entrance.addStatusListener((status) {
      if (status == AnimationStatus.completed &&
          mounted &&
          !MediaQuery.disableAnimationsOf(context)) {
        _float.repeat(reverse: true);
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _started = true;
      _float
        ..stop()
        ..value = 0;
      _entrance.value = 1;
    } else if (!_started) {
      _started = true;
      _entrance.forward();
    }
  }

  @override
  void dispose() {
    _entrance.dispose();
    _float.dispose();
    super.dispose();
  }

  /// Progress from 0 to 1 within a slice of the entrance timeline.
  double _phase(double begin, double end, [Curve curve = Curves.linear]) {
    final t = ((_entrance.value - begin) / (end - begin)).clamp(0.0, 1.0);
    return curve.transform(t);
  }

  Widget _ripple(double begin, Widget ring) {
    return AnimatedBuilder(
      animation: _entrance,
      child: ring,
      builder: (_, child) {
        final t = _phase(begin, begin + 0.4, Curves.easeOut);
        return Opacity(
          opacity: (1 - t) * 0.25,
          child: Transform.scale(scale: 0.8 + t * 1.2, child: child),
        );
      },
    );
  }

  Widget _mascot(Color color) {
    final ring = DecoratedBox(
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(color: color, width: 1.5),
      ),
      child: const SizedBox(width: 92, height: 92),
    );
    const staticMascot = JinnlingMascot(
      size: 92,
      mood: JinnlingMascotMood.idle,
      blinkOverride: 0.0,
    );

    return SizedBox(
      width: 140,
      height: 120,
      child: Stack(
        alignment: Alignment.center,
        clipBehavior: Clip.none,
        children: [
          _ripple(0.28, ring),
          _ripple(0.44, ring),
          // Float layer listens only to `_float` so letters, ripples, and subtitle stay idle while loading.
          AnimatedBuilder(
            animation: _float,
            child: AnimatedBuilder(
              animation: _entrance,
              builder: (_, _) {
                final drop = _phase(0.0, 0.40, Curves.easeOutBack);
                final rawBlink = math.sin(_phase(0.45, 0.60) * math.pi).clamp(0.0, 1.0);
                // Guard against sin(pi) ≈ 1.2e-16 so staticMascot is reused after landing.
                final blink = rawBlink > 0.001 ? rawBlink : 0.0;
                return Opacity(
                  opacity: _phase(0.0, 0.22),
                  child: Transform.translate(
                    offset: Offset(0, -36 * (1 - drop)),
                    child: Transform.rotate(
                      angle: -0.18 * (1 - drop),
                      child: Transform.scale(
                        scale: 0.5 + 0.5 * drop,
                        child: blink > 0
                            ? JinnlingMascot(
                                size: 92,
                                mood: JinnlingMascotMood.idle,
                                blinkOverride: blink,
                              )
                            : staticMascot,
                      ),
                    ),
                  ),
                );
              },
            ),
            builder: (_, child) => Transform.translate(
              offset: Offset(0, -Curves.easeInOut.transform(_float.value) * 6),
              child: child,
            ),
          ),
        ],
      ),
    );
  }

  Widget _name(TextStyle style) {
    return Semantics(
      label: _title,
      excludeSemantics: true,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < _title.length; i++)
            AnimatedBuilder(
              animation: _entrance,
              child: Text(_title[i], style: style),
              builder: (_, child) {
                final start = 0.30 + i * 0.045;
                final t = _phase(start, start + 0.28, AppMotion.standard);
                return Opacity(
                  opacity: t.clamp(0.0, 1.0),
                  child: Transform.translate(
                    offset: Offset(0, 14 * (1 - t)),
                    child: child,
                  ),
                );
              },
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);

    final overlayStyle = SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness:
          palette.isDark ? Brightness.light : Brightness.dark,
      statusBarBrightness: palette.isDark ? Brightness.dark : Brightness.light,
      systemNavigationBarColor: palette.background,
      systemNavigationBarIconBrightness:
          palette.isDark ? Brightness.light : Brightness.dark,
    );

    final titleStyle = GoogleFonts.sourceSerif4(
      fontSize: 28,
      fontWeight: FontWeight.w700,
      letterSpacing: -0.4,
      color: palette.text,
    );

    final subtitleText = Text(
      'Your calm AI coding workspace',
      style: GoogleFonts.inter(
        fontSize: 13,
        color: palette.muted,
      ),
    );

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: overlayStyle,
      child: Scaffold(
        backgroundColor: palette.background,
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _mascot(palette.text),
              _name(titleStyle),
              const SizedBox(height: 6),
              AnimatedBuilder(
                animation: _entrance,
                child: subtitleText,
                builder: (_, child) {
                  final sub = _phase(0.68, 1.0, Curves.easeOut);
                  return Opacity(
                    opacity: sub,
                    child: Transform.translate(
                      offset: Offset(0, 8 * (1 - sub)),
                      child: child,
                    ),
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}