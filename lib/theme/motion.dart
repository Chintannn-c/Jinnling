import 'package:flutter/cupertino.dart' show CupertinoPageTransitionsBuilder;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'app_palette.dart';

/// Single source of truth for app durations, curves, scroll physics, route
/// transitions, and reusable motion primitives.
abstract final class AppMotion {
  // Semantic durations (tuned snappy; zero sluggish transitions)
  static const Duration press = Duration(milliseconds: 70);
  static const Duration fast = Duration(milliseconds: 100);
  static const Duration quick = Duration(milliseconds: 120);
  static const Duration normal = Duration(milliseconds: 160);
  static const Duration bouncy = Duration(milliseconds: 190);
  static const Duration logout = Duration(milliseconds: 200);

  // Curves
  static const Curve standard = Curves.easeOutCubic;
  static const Curve exit = Curves.easeInCubic;
  static const Curve emphasized = Curves.easeInOutCubic;
  static const Curve gentle = Curves.easeOut;
  static const Curve ambient = Curves.easeInOut;
  static const Curve bounce = Curves.easeOutBack;

  /// Snappy, critically-damped overscroll spring for [AppScrollBehavior].
  static const SpringDescription scrollSpring = SpringDescription(
    mass: 0.5,
    stiffness: 220.0,
    damping: 22.0,
  );

  static Duration duration(BuildContext context, Duration base) =>
      MediaQuery.disableAnimationsOf(context) ? Duration.zero : base;

  /// Global page transitions theme applied to both light and dark themes.
  /// Keeps native interactive swipe-back on iOS/macOS.
  static const PageTransitionsTheme pageTransitionsTheme = PageTransitionsTheme(
    builders: <TargetPlatform, PageTransitionsBuilder>{
      TargetPlatform.android: AppFadeSlidePageTransitionsBuilder(),
      TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
      TargetPlatform.macOS: CupertinoPageTransitionsBuilder(),
      TargetPlatform.windows: AppFadeSlidePageTransitionsBuilder(),
      TargetPlatform.linux: AppFadeSlidePageTransitionsBuilder(),
      TargetPlatform.fuchsia: AppFadeSlidePageTransitionsBuilder(),
    },
  );

  static final Animatable<double> _rootFadeIn =
      Tween<double>(begin: 0.0, end: 1.0).chain(CurveTween(curve: standard));
  static final Animatable<double> _splashFadeIn =
      Tween<double>(begin: 0.0, end: 1.0).chain(CurveTween(curve: gentle));
  static final Animatable<double> _logoutFadeOut =
      Tween<double>(begin: 1.0, end: 0.0).chain(CurveTween(curve: exit));
  static final Animatable<double> _logoutScaleOut =
      Tween<double>(begin: 1.0, end: 0.93).chain(CurveTween(curve: exit));

  /// Transition builder for root auth switching in `MyApp`.
  /// Uses [DualTransitionBuilder] so exiting `chat` always fades + scales out
  /// on logout (regardless of `animation.status` during `didUpdateWidget`).
  static Widget buildRootSwitchTransition(
    BuildContext context,
    Widget child,
    Animation<double> animation,
  ) {
    if (MediaQuery.disableAnimationsOf(context)) return child;
    final key = child.key;
    final isChat = key == const ValueKey('chat');
    final isSplash = key == const ValueKey('splash') ||
        key == const ValueKey('splash_uninit');

    if (isChat) {
      return DualTransitionBuilder(
        animation: animation,
        forwardBuilder: (_, anim, c) => FadeTransition(
          opacity: _rootFadeIn.animate(anim),
          child: c,
        ),
        reverseBuilder: (_, anim, c) => FadeTransition(
          opacity: _logoutFadeOut.animate(anim),
          child: ScaleTransition(
            scale: _logoutScaleOut.animate(anim),
            child: c,
          ),
        ),
        child: child,
      );
    }

    return FadeTransition(
      opacity: (isSplash ? _splashFadeIn : _rootFadeIn).animate(animation),
      child: child,
    );
  }
}

/// App-wide scrolling: clamping on desktop/web/reduce-motion (no floaty bounce
/// fighting mouse-wheel or scroll-to-bottom), tight spring on mobile touch.
class AppScrollBehavior extends MaterialScrollBehavior {
  const AppScrollBehavior();

  @override
  ScrollPhysics getScrollPhysics(BuildContext context) {
    if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) {
      return const ClampingScrollPhysics();
    }
    final platform = getPlatform(context);
    if (platform == TargetPlatform.iOS || platform == TargetPlatform.android) {
      return const _SpringScrollPhysics(
        parent: AlwaysScrollableScrollPhysics(),
      );
    }
    return const ClampingScrollPhysics(
      parent: AlwaysScrollableScrollPhysics(),
    );
  }
}

class _SpringScrollPhysics extends BouncingScrollPhysics {
  const _SpringScrollPhysics({super.parent});

  @override
  _SpringScrollPhysics applyTo(ScrollPhysics? ancestor) =>
      _SpringScrollPhysics(parent: buildParent(ancestor));

  @override
  SpringDescription get spring => AppMotion.scrollSpring;
}

/// Single global fade + subtle horizontal slide route transition.
/// Uses static [Animatable] chains so no `CurvedAnimation` leaks occur.
class AppFadeSlidePageTransitionsBuilder extends PageTransitionsBuilder {
  const AppFadeSlidePageTransitionsBuilder();

  static final Animatable<double> _fadeIn = Tween<double>(begin: 0.0, end: 1.0)
      .chain(CurveTween(curve: const Interval(0.0, 0.85, curve: AppMotion.gentle)));
  static final Animatable<Offset> _slideIn = Tween<Offset>(
    begin: const Offset(0.05, 0.0),
    end: Offset.zero,
  ).chain(CurveTween(curve: AppMotion.standard));
  static final Animatable<Offset> _slideOut = Tween<Offset>(
    begin: Offset.zero,
    end: const Offset(-0.03, 0.0),
  ).chain(CurveTween(curve: AppMotion.standard));

  @override
  Duration get transitionDuration => AppMotion.normal;

  @override
  Widget buildTransitions<T>(
    PageRoute<T>? route,
    BuildContext? context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (context != null && MediaQuery.disableAnimationsOf(context)) {
      return child;
    }

    return FadeTransition(
      opacity: _fadeIn.animate(animation),
      child: SlideTransition(
        position: _slideIn.animate(animation),
        child: SlideTransition(
          position: _slideOut.animate(secondaryAnimation),
          child: child,
        ),
      ),
    );
  }
}

/// Reusable bouncy boolean toggle styled with [AppPalette] for light & dark themes.
class AppBouncyToggle extends StatefulWidget {
  const AppBouncyToggle({
    super.key,
    required this.value,
    required this.onChanged,
    this.activeColor,
    this.semanticLabel,
  });

  final bool value;
  final ValueChanged<bool>? onChanged;
  final Color? activeColor;
  final String? semanticLabel;

  @override
  State<AppBouncyToggle> createState() => _AppBouncyToggleState();
}

class _AppBouncyToggleState extends State<AppBouncyToggle> {
  bool _pressed = false;

  void _toggle() {
    final cb = widget.onChanged;
    if (cb == null) return;
    HapticFeedback.selectionClick();
    cb(!widget.value);
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final trackDur = AppMotion.duration(context, AppMotion.quick);
    final thumbDur = AppMotion.duration(context, AppMotion.bouncy);
    final pressDur = AppMotion.duration(context, AppMotion.press);
    final enabled = widget.onChanged != null;
    final activeColor = widget.activeColor ?? palette.accent;
    final trackColor = widget.value ? activeColor : palette.chipSurface;
    final thumbColor = widget.value
        ? (palette.isDark ? palette.background : Colors.white)
        : palette.muted;
    final borderColor = widget.value
        ? activeColor.withValues(alpha: 0.9)
        : palette.border;

    final switchBody = AnimatedOpacity(
      duration: trackDur,
      opacity: enabled ? 1.0 : 0.45,
      child: AnimatedScale(
        scale: _pressed ? 0.93 : 1.0,
        duration: pressDur,
        curve: AppMotion.gentle,
        child: AnimatedContainer(
          duration: trackDur,
          curve: AppMotion.standard,
          width: 46,
          height: 26,
          padding: const EdgeInsets.all(3),
          decoration: BoxDecoration(
            color: trackColor,
            borderRadius: BorderRadius.circular(13),
            border: Border.all(color: borderColor, width: 1),
          ),
          child: AnimatedAlign(
            duration: thumbDur,
            curve: AppMotion.bounce,
            alignment:
                widget.value ? Alignment.centerRight : Alignment.centerLeft,
            child: AnimatedContainer(
              duration: pressDur,
              curve: AppMotion.standard,
              width: _pressed ? 22 : 18,
              height: 18,
              decoration: BoxDecoration(
                color: thumbColor,
                borderRadius: BorderRadius.circular(9),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black
                        .withValues(alpha: palette.isDark ? 0.30 : 0.14),
                    blurRadius: 4,
                    offset: const Offset(0, 1),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );

    return Semantics(
      toggled: widget.value,
      enabled: enabled,
      button: true,
      label: widget.semanticLabel,
      child: FocusableActionDetector(
        enabled: enabled,
        mouseCursor:
            enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        shortcuts: const <ShortcutActivator, Intent>{
          SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
          SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
        },
        actions: <Type, Action<Intent>>{
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              _toggle();
              return null;
            },
          ),
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: enabled ? (_) => setState(() => _pressed = true) : null,
          onTapUp: enabled ? (_) => setState(() => _pressed = false) : null,
          onTapCancel: () {
            if (_pressed) setState(() => _pressed = false);
          },
          onTap: enabled ? _toggle : null,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 48, minHeight: 32),
            child: Center(widthFactor: 1, heightFactor: 1, child: switchBody),
          ),
        ),
      ),
    );
  }
}

/// Subtle slide + fade entrance for [Drawer] contents while preserving native
/// drawer drag gestures and scrim behavior.
class AppAnimatedDrawerContent extends StatefulWidget {
  const AppAnimatedDrawerContent({super.key, required this.child});

  final Widget child;

  @override
  State<AppAnimatedDrawerContent> createState() =>
      _AppAnimatedDrawerContentState();
}

class _AppAnimatedDrawerContentState extends State<AppAnimatedDrawerContent>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;
  late final Animation<double> _fade;
  late final Animation<Offset> _slide;
  bool _started = false;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(vsync: this, duration: AppMotion.normal);
    final curved = CurvedAnimation(parent: _ctrl, curve: AppMotion.standard);
    _fade = curved;
    _slide = Tween<Offset>(
      begin: const Offset(-0.06, 0.0),
      end: Offset.zero,
    ).animate(curved);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    if (MediaQuery.disableAnimationsOf(context)) {
      _ctrl.value = 1.0;
    } else {
      _ctrl.forward();
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: _fade,
      child: SlideTransition(position: _slide, child: widget.child),
    );
  }
}
