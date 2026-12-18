import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import '../theme/app_palette.dart';
import '../widgets/jinnling_mascot.dart';

/// Fast theme-aware splash screen (< 1.5s): mascot pops in, blinks, and Jinnling fades in.
class SplashScreen extends StatefulWidget {
  const SplashScreen({super.key});

  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen>
    with SingleTickerProviderStateMixin {
  late final AnimationController _entranceCtrl;
  late final Animation<double> _mascotFade;
  late final Animation<double> _mascotScale;
  late final Animation<double> _titleFade;
  late final Animation<Offset> _titleSlide;
  late final Animation<double> _subtitleFade;
  bool _started = false;

  @override
  void initState() {
    super.initState();
    // Complete visual reveal in ~1.05s (< 1.5s budget) while auth runs in parallel.
    _entranceCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1050),
    );

    _mascotFade = CurvedAnimation(
      parent: _entranceCtrl,
      curve: const Interval(0.0, 0.30, curve: Curves.easeOut),
    );
    _mascotScale = Tween<double>(begin: 0.45, end: 1.0).animate(
      CurvedAnimation(
        parent: _entranceCtrl,
        curve: const Interval(0.0, 0.44, curve: Curves.easeOutBack),
      ),
    );

    _titleFade = CurvedAnimation(
      parent: _entranceCtrl,
      curve: const Interval(0.32, 0.74, curve: Curves.easeOut),
    );
    _titleSlide = Tween<Offset>(
      begin: const Offset(0, 0.22),
      end: Offset.zero,
    ).animate(
      CurvedAnimation(
        parent: _entranceCtrl,
        curve: const Interval(0.32, 0.78, curve: Curves.easeOutCubic),
      ),
    );

    _subtitleFade = CurvedAnimation(
      parent: _entranceCtrl,
      curve: const Interval(0.54, 0.94, curve: Curves.easeOut),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_started) {
      _started = true;
      if (MediaQuery.disableAnimationsOf(context)) {
        _entranceCtrl.value = 1.0;
      } else {
        _entranceCtrl.forward();
      }
    }
  }

  @override
  void dispose() {
    _entranceCtrl.dispose();
    super.dispose();
  }

  double _blinkAt(double progress, bool disableAnimations) {
    if (disableAnimations) return 0.0;
    // Brief natural blink between 48% and 66% after mascot lands.
    if (progress < 0.48 || progress > 0.66) return 0.0;
    final local = (progress - 0.48) / 0.18;
    return math.sin(local * math.pi).clamp(0.0, 1.0);
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final disableAnimations = MediaQuery.disableAnimationsOf(context);

    final overlayStyle = SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: palette.isDark ? Brightness.light : Brightness.dark,
      statusBarBrightness: palette.isDark ? Brightness.dark : Brightness.light,
      systemNavigationBarColor: palette.background,
      systemNavigationBarIconBrightness:
          palette.isDark ? Brightness.light : Brightness.dark,
    );

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: overlayStyle,
      child: Scaffold(
        backgroundColor: palette.background,
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              FadeTransition(
                opacity: _mascotFade,
                child: ScaleTransition(
                  scale: _mascotScale,
                  child: AnimatedBuilder(
                    animation: _entranceCtrl,
                    builder: (context, _) {
                      return JinnlingMascot(
                        size: 92,
                        mood: JinnlingMascotMood.idle,
                        blinkOverride: _blinkAt(_entranceCtrl.value, disableAnimations),
                      );
                    },
                  ),
                ),
              ),
              const SizedBox(height: 12),
              FadeTransition(
                opacity: _titleFade,
                child: SlideTransition(
                  position: _titleSlide,
                  child: Text(
                    'Jinnling',
                    style: GoogleFonts.sourceSerif4(
                      fontSize: 28,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.4,
                      color: palette.text,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 6),
              FadeTransition(
                opacity: _subtitleFade,
                child: Text(
                  'Your calm AI coding workspace',
                  style: GoogleFonts.inter(
                    fontSize: 13,
                    color: palette.muted,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
