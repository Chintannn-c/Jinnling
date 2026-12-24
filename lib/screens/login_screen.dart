import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';
import '../providers/auth_provider.dart';
import '../theme/app_palette.dart';
import '../widgets/floating_mascot.dart';
import '../widgets/jinnling_mascot.dart';

enum _SubmitVisual { idle, loading, loginSuccess, signupSuccess }

@immutable
class _MascotPose {
  const _MascotPose({
    required this.mood,
    required this.lookX,
    required this.lookY,
    required this.errorSignal,
  });

  final JinnlingMascotMood mood;
  final double lookX;
  final double lookY;
  final int errorSignal;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _MascotPose &&
          mood == other.mood &&
          lookX == other.lookX &&
          lookY == other.lookY &&
          errorSignal == other.errorSignal;

  @override
  int get hashCode => Object.hash(mood, lookX, lookY, errorSignal);
}

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key, this.onHoldNavigation});

  /// Optional UI-only hook used by [MyApp] to let success animations finish
  /// before swapping to [ChatScreen].
  final ValueChanged<bool>? onHoldNavigation;

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen>
    with TickerProviderStateMixin {
  static const Duration _webSwapDuration = Duration(milliseconds: 700);
  static const double _webSplitBreakpoint = 800.0;
  static const double _webFormMaxWidth = 420.0;
  static const double _mobileHorizontalInset = 24.0;

  final _nameCtrl = TextEditingController();
  final _emailCtrl = TextEditingController();
  final _passCtrl = TextEditingController();
  final _confirmPassCtrl = TextEditingController();

  final _nameFocus = FocusNode();
  final _emailFocus = FocusNode();
  final _passFocus = FocusNode();
  final _confirmPassFocus = FocusNode();

  final _loginButtonKey = GlobalKey();
  final _signupButtonKey = GlobalKey();
  final _mascotBadgeKey = GlobalKey();

  late final AnimationController _entranceCtrl;
  late final AnimationController _shakeCtrl;
  late final AnimationController _successCtrl;
  late final AnimationController _swapCtrl;
  late final AnimationController _revealCtrl;
  late final Animation<double> _revealSize;
  late final Animation<double> _revealFade;
  late final Animation<Offset> _revealSlide;
  late final Animation<double> _loginFade;
  late final Animation<double> _loginSlideX;
  late final Animation<double> _panelSlide;
  late final Animation<double> _iconScale;
  late final ValueNotifier<_MascotPose> _mascotPose;

  static final RegExp _emailFormatRegex = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$');

  bool _isLogin = true;
  bool _emailChecked = false;
  String _checkedEmail = '';
  bool _isCheckingEmail = false;
  bool _showConfirmPassword = false;
  bool _obscurePass = true;
  bool _obscureConfirm = true;
  bool _entranceStarted = false;
  bool _isPrimaryPressed = false;
  _SubmitVisual _visual = _SubmitVisual.idle;

  String? _emailError;
  String? _passError;
  String? _confirmError;
  Offset _rippleOrigin = Offset.zero;
  Offset _mascotOrigin = Offset.zero;
  int _mascotErrorSignal = 0;

  bool get _isBusy => _visual != _SubmitVisual.idle || _isCheckingEmail;
  static bool _checkEmailValid(String v) =>
      _emailFormatRegex.hasMatch(v.trim());

  @override
  void initState() {
    super.initState();
    _entranceCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 560),
    );
    _shakeCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 300),
    );
    _successCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
    );
    _swapCtrl = AnimationController(vsync: this, duration: _webSwapDuration);
    _revealCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 280),
    );
    _revealSize = CurvedAnimation(
      parent: _revealCtrl,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );
    _revealFade = CurvedAnimation(
      parent: _revealCtrl,
      curve: const Interval(0.15, 1.0, curve: Curves.easeOut),
      reverseCurve: Curves.easeIn,
    );
    _revealSlide =
        Tween<Offset>(begin: const Offset(0, -0.08), end: Offset.zero).animate(
          CurvedAnimation(
            parent: _revealCtrl,
            curve: Curves.easeOutCubic,
            reverseCurve: Curves.easeInCubic,
          ),
        );
    _loginFade = Tween<double>(begin: 1.0, end: 0.0).animate(
      CurvedAnimation(
        parent: _swapCtrl,
        curve: const Interval(0.0, 0.30, curve: Curves.easeOut),
      ),
    );
    _loginSlideX = Tween<double>(begin: 0.0, end: 24.0).animate(
      CurvedAnimation(
        parent: _swapCtrl,
        curve: const Interval(0.0, 0.30, curve: Curves.easeIn),
      ),
    );
    _panelSlide = CurvedAnimation(
      parent: _swapCtrl,
      curve: const Interval(0.15, 0.85, curve: Curves.easeInOutCubic),
    );
    _iconScale =
        TweenSequence<double>([
          TweenSequenceItem(
            tween: Tween<double>(
              begin: 1.0,
              end: 0.9,
            ).chain(CurveTween(curve: Curves.easeInOut)),
            weight: 1,
          ),
          TweenSequenceItem(
            tween: Tween<double>(
              begin: 0.9,
              end: 1.0,
            ).chain(CurveTween(curve: Curves.easeInOut)),
            weight: 1,
          ),
        ]).animate(
          CurvedAnimation(parent: _swapCtrl, curve: const Interval(0.30, 0.70)),
        );
    _mascotPose = ValueNotifier(
      const _MascotPose(
        mood: JinnlingMascotMood.idle,
        lookX: 0.0,
        lookY: 0.15,
        errorSignal: 0,
      ),
    );

    _nameFocus.addListener(_syncMascotPose);
    _emailFocus.addListener(_syncMascotPose);
    _passFocus.addListener(_syncMascotPose);
    _confirmPassFocus.addListener(_syncMascotPose);
    _nameCtrl.addListener(_syncMascotPose);
    _emailCtrl.addListener(_syncMascotPose);
  }

  double _caretRatio(TextEditingController ctrl) {
    final len = ctrl.text.length;
    if (len == 0) return -0.7;
    final sel = ctrl.selection.baseOffset;
    final pos = (sel >= 0 && sel <= len) ? sel : len;
    final norm = (pos / 24.0).clamp(0.0, 1.0);
    return -0.85 + norm * 1.70;
  }

  void _syncMascotPose() {
    JinnlingMascotMood mood = JinnlingMascotMood.idle;
    double lookX = 0.0;
    double lookY = 0.15;

    if (_visual == _SubmitVisual.loginSuccess ||
        _visual == _SubmitVisual.signupSuccess) {
      mood = JinnlingMascotMood.celebrating;
    } else if (_visual == _SubmitVisual.loading || _isCheckingEmail) {
      mood = JinnlingMascotMood.loading;
    } else if ((!_obscurePass &&
            (_passFocus.hasFocus ||
                (!_nameFocus.hasFocus &&
                    !_emailFocus.hasFocus &&
                    !_confirmPassFocus.hasFocus))) ||
        (!_isLogin &&
            !_obscureConfirm &&
            (_confirmPassFocus.hasFocus ||
                (!_nameFocus.hasFocus &&
                    !_emailFocus.hasFocus &&
                    !_passFocus.hasFocus)))) {
      mood = JinnlingMascotMood.peeking;
      lookX = -0.35;
      lookY = 0.30;
    } else if (_passFocus.hasFocus ||
        (!_isLogin && _confirmPassFocus.hasFocus)) {
      mood = JinnlingMascotMood.privacy;
      lookX = -0.65;
      lookY = -0.55;
    } else if (!_isLogin && _nameFocus.hasFocus) {
      mood = JinnlingMascotMood.tracking;
      lookX = _caretRatio(_nameCtrl);
      lookY = 0.28;
    } else if (_emailFocus.hasFocus) {
      mood = JinnlingMascotMood.tracking;
      lookX = _caretRatio(_emailCtrl);
      lookY = 0.42;
    }

    _mascotPose.value = _MascotPose(
      mood: mood,
      lookX: lookX,
      lookY: lookY,
      errorSignal: _mascotErrorSignal,
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_entranceStarted) {
      _entranceStarted = true;
      final reduceMotion = MediaQuery.disableAnimationsOf(context);
      if (reduceMotion) {
        _entranceCtrl.duration = const Duration(milliseconds: 180);
      }
      _entranceCtrl.forward();
    }
  }

  @override
  void dispose() {
    widget.onHoldNavigation?.call(false);
    _nameFocus.removeListener(_syncMascotPose);
    _emailFocus.removeListener(_syncMascotPose);
    _passFocus.removeListener(_syncMascotPose);
    _confirmPassFocus.removeListener(_syncMascotPose);
    _nameCtrl.removeListener(_syncMascotPose);
    _emailCtrl.removeListener(_syncMascotPose);
    _mascotPose.dispose();
    _entranceCtrl.dispose();
    _shakeCtrl.dispose();
    _successCtrl.dispose();
    _swapCtrl.dispose();
    _revealCtrl.dispose();
    _nameCtrl.dispose();
    _emailCtrl.dispose();
    _passCtrl.dispose();
    _confirmPassCtrl.dispose();
    _nameFocus.dispose();
    _emailFocus.dispose();
    _passFocus.dispose();
    _confirmPassFocus.dispose();
    super.dispose();
  }

  void _toggleMode() {
    if (_isBusy || _swapCtrl.isAnimating) return;
    final nextIsLogin = !_isLogin;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    setState(() {
      _isLogin = nextIsLogin;
      _emailChecked = false;
      _checkedEmail = '';
      _isCheckingEmail = false;
      _showConfirmPassword = false;
      _passCtrl.clear();
      _confirmPassCtrl.clear();
      _emailError = null;
      _passError = null;
      _confirmError = null;
    });
    _revealCtrl.value = 0.0;
    if (reduceMotion || !kIsWeb) {
      _swapCtrl.value = nextIsLogin ? 0.0 : 1.0;
    } else if (nextIsLogin) {
      _swapCtrl.reverse();
    } else {
      _swapCtrl.forward();
    }
    _syncMascotPose();
    final auth = context.read<AuthProvider>();
    auth.clearError();
    auth.clearSessionExpiredMessage();
  }

  void _syncSignupConfirmReveal() {
    if (_isLogin) return;
    final shouldShow =
        _checkEmailValid(_emailCtrl.text) && _passCtrl.text.isNotEmpty;
    if (shouldShow == _showConfirmPassword) return;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    setState(() {
      _showConfirmPassword = shouldShow;
      if (!shouldShow) {
        _confirmPassCtrl.clear();
        _confirmError = null;
      }
    });
    if (shouldShow) {
      if (reduceMotion) {
        _revealCtrl.value = 1.0;
      } else {
        _revealCtrl.forward(from: 0.0);
      }
    } else {
      if (reduceMotion) {
        _revealCtrl.value = 0.0;
      } else {
        _revealCtrl.reverse();
      }
    }
  }

  void _onEmailChanged(String value) {
    final normalized = value.trim().toLowerCase();
    final shouldReset =
        _isLogin && _emailChecked && normalized != _checkedEmail;
    if (_emailError != null || shouldReset) {
      setState(() {
        _emailError = null;
        if (shouldReset) {
          _emailChecked = false;
          _checkedEmail = '';
          _passCtrl.clear();
          _confirmPassCtrl.clear();
          _passError = null;
          _confirmError = null;
        }
      });
      if (shouldReset) {
        if (MediaQuery.disableAnimationsOf(context)) {
          _revealCtrl.value = 0.0;
        } else {
          _revealCtrl.reverse();
        }
        _syncMascotPose();
      }
    }
    _syncSignupConfirmReveal();
    context.read<AuthProvider>().clearError();
  }

  void _onPasswordChanged(String value) {
    if (_passError != null) {
      setState(() => _passError = null);
    }
    _syncSignupConfirmReveal();
  }

  Future<void> _handleContinue() async {
    if (_isBusy) return;
    final email = _emailCtrl.text.trim().toLowerCase();
    if (!_checkEmailValid(email)) {
      setState(() => _emailError = 'Please enter a valid email address.');
      _triggerShake();
      return;
    }

    final auth = context.read<AuthProvider>();
    final isLoginFlow = _isLogin;
    setState(() {
      _isCheckingEmail = true;
      _emailError = null;
    });
    _syncMascotPose();

    final exists = await auth.checkEmailExists(email);
    if (!mounted) return;

    if (exists == null) {
      setState(() => _isCheckingEmail = false);
      _syncMascotPose();
      _triggerShake();
      return;
    }

    if (isLoginFlow && !exists) {
      setState(() {
        _isCheckingEmail = false;
        _emailError = 'No account found with this email';
      });
      _syncMascotPose();
      _triggerShake();
      return;
    }

    if (!isLoginFlow && exists) {
      setState(() {
        _isCheckingEmail = false;
        _emailError = 'This email is already registered';
      });
      _syncMascotPose();
      _triggerShake();
      return;
    }

    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    setState(() {
      _isCheckingEmail = false;
      _emailChecked = true;
      _checkedEmail = email;
      _emailError = null;
      _passError = null;
      _confirmError = null;
    });
    if (reduceMotion) {
      _revealCtrl.value = 1.0;
    } else {
      _revealCtrl.forward(from: 0.0);
    }
    _syncMascotPose();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _emailChecked && !_isBusy) {
        _passFocus.requestFocus();
      }
    });
  }

  void _onPrimaryAction() {
    if (_isLogin && !_emailChecked) {
      _handleContinue();
    } else {
      _submit();
    }
  }

  bool _validate() {
    final email = _emailCtrl.text.trim();
    final pass = _passCtrl.text;
    final confirm = _confirmPassCtrl.text;

    String? emailErr;
    String? passErr;
    String? confirmErr;

    if (!_checkEmailValid(email)) {
      emailErr = 'Please enter a valid email address.';
    }
    if (pass.isEmpty) {
      passErr = 'Please enter your password.';
    } else if (!_isLogin && pass.length < 8) {
      passErr = 'Password must be at least 8 characters.';
    } else if (!_isLogin && utf8.encode(pass).length > 72) {
      passErr = 'Password must be at most 72 bytes.';
    }
    if (!_isLogin && confirm != pass) {
      confirmErr = 'Passwords do not match.';
    }

    setState(() {
      _emailError = emailErr;
      _passError = passErr;
      _confirmError = confirmErr;
    });

    return emailErr == null && passErr == null && confirmErr == null;
  }

  Offset _captureButtonCenter() {
    final activeKey = _isLogin ? _loginButtonKey : _signupButtonKey;
    final box = activeKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) {
      final size = MediaQuery.sizeOf(context);
      return Offset(size.width / 2, size.height * 0.65);
    }
    return box.localToGlobal(box.size.center(Offset.zero));
  }

  Offset _captureMascotCenter() {
    final box =
        _mascotBadgeKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) {
      final size = MediaQuery.sizeOf(context);
      return Offset(size.width * 0.80, size.height * 0.16);
    }
    return box.localToGlobal(box.size.center(Offset.zero));
  }

  Future<void> _submit() async {
    if (_isBusy) return;
    if (!_validate()) {
      _triggerShake();
      return;
    }

    final auth = context.read<AuthProvider>();
    final email = _emailCtrl.text.trim();
    final pass = _passCtrl.text;
    final name = _nameCtrl.text.trim();
    final isLoginFlow = _isLogin;

    if (!isLoginFlow) {
      setState(() {
        _isCheckingEmail = true;
        _emailError = null;
      });
      _syncMascotPose();
      final exists = await auth.checkEmailExists(email.toLowerCase());
      if (!mounted) return;
      if (exists == null) {
        setState(() => _isCheckingEmail = false);
        _syncMascotPose();
        _triggerShake();
        return;
      }
      if (exists) {
        setState(() {
          _isCheckingEmail = false;
          _emailError = 'This email is already registered';
        });
        _syncMascotPose();
        _triggerShake();
        return;
      }
      setState(() => _isCheckingEmail = false);
    }

    setState(() => _visual = _SubmitVisual.loading);
    _syncMascotPose();
    widget.onHoldNavigation?.call(true);

    final ok = isLoginFlow
        ? await auth.login(email, pass)
        : await auth.register(email, pass, name);

    if (!mounted) return;
    await _handleAuthResult(ok: ok, isLoginFlow: isLoginFlow);
  }

  Future<void> _submitGoogle() async {
    if (_isBusy) return;
    final auth = context.read<AuthProvider>();

    setState(() => _visual = _SubmitVisual.loading);
    _syncMascotPose();
    widget.onHoldNavigation?.call(true);

    final ok = await auth.googleLogin();
    if (!mounted) return;
    await _handleAuthResult(ok: ok, isLoginFlow: true);
  }

  Future<void> _handleAuthResult({
    required bool ok,
    required bool isLoginFlow,
  }) async {
    if (!ok) {
      widget.onHoldNavigation?.call(false);
      setState(() => _visual = _SubmitVisual.idle);
      _triggerShake();
      return;
    }

    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    _rippleOrigin = _captureButtonCenter();
    _mascotOrigin = _captureMascotCenter();

    if (reduceMotion) {
      setState(
        () => _visual = isLoginFlow
            ? _SubmitVisual.loginSuccess
            : _SubmitVisual.signupSuccess,
      );
      _syncMascotPose();
      _successCtrl.duration = const Duration(milliseconds: 220);
      await _successCtrl.forward(from: 0);
      if (mounted) widget.onHoldNavigation?.call(false);
      return;
    }

    _successCtrl.duration = Duration(milliseconds: isLoginFlow ? 900 : 700);
    setState(
      () => _visual = isLoginFlow
          ? _SubmitVisual.loginSuccess
          : _SubmitVisual.signupSuccess,
    );
    _syncMascotPose();
    await _successCtrl.forward(from: 0);
    if (mounted) widget.onHoldNavigation?.call(false);
  }

  void _triggerShake() {
    _mascotErrorSignal++;
    _syncMascotPose();
    if (MediaQuery.disableAnimationsOf(context)) return;
    _shakeCtrl.forward(from: 0);
  }

  Widget _stagger(int index, bool reduceMotion, Widget child) {
    final start = (index * 0.10).clamp(0.0, 0.65);
    final end = (start + 0.55).clamp(0.0, 1.0);
    final anim = CurvedAnimation(
      parent: _entranceCtrl,
      curve: Interval(start, end, curve: Curves.easeOutCubic),
    );
    return FadeTransition(
      opacity: anim,
      child: AnimatedBuilder(
        animation: anim,
        builder: (context, child) {
          final dy = reduceMotion ? 0.0 : 14.0 * (1.0 - anim.value);
          return Transform.translate(offset: Offset(0, dy), child: child);
        },
        child: child,
      ),
    );
  }

  Widget _buildHeaderBand({
  required AppPalette palette,
  required bool reduceMotion,
  required bool isCompactWidth,
  required bool isKeyboardCompact,
  required double topInset,
  double? targetHeight,
}) {
  final isDark = palette.isDark;
  final headerBg = isDark ? palette.chipSurface : palette.accent;
  final headerFg = isDark ? palette.text : AppPalette.light.surface;
  final subtitleFg = isDark
      ? palette.muted
      : AppPalette.light.surface.withValues(alpha: 0.85);

  // Scale with the screen. 390 x 844 is the reference phone.
  final screen = MediaQuery.sizeOf(context);
  final widthScale = (math.min(screen.width, 440.0) / 390).clamp(0.82, 1.12);
  final heightScale = (screen.height / 844).clamp(0.82, 1.05);
  final scale = math.min(widthScale, heightScale);

  final mascotSize = isKeyboardCompact
    ? 55.0
    : math.min(screen.width * 0.26, screen.height * 0.13).clamp(72.0, 130.0);
  final minH = targetHeight ??
      (isKeyboardCompact
          ? topInset + 124.0
          : topInset + (screen.height * 0.26).clamp(162.0, 232.0));

  Widget rise(double start, double end, Widget child) {
    final anim = CurvedAnimation(
      parent: _entranceCtrl,
      curve: Interval(start, end, curve: Curves.easeOutCubic),
    );
    return FadeTransition(
      opacity: anim,
      child: reduceMotion
          ? child
          : SlideTransition(
              position: Tween<Offset>(
                begin: const Offset(0, 0.3),
                end: Offset.zero,
              ).animate(anim),
              child: child,
            ),
    );
  }

  final mascot = SizedBox(
    key: _mascotBadgeKey,
    width: mascotSize,
    child: ValueListenableBuilder<_MascotPose>(
      valueListenable: _mascotPose,
      builder: (context, pose, _) => FloatingMascot(
        size: mascotSize,
        child: JinnlingMascot(
          key: const Key('jinnling_mascot'),
          size: mascotSize,
          mood: pose.mood,
          lookX: pose.lookX,
          lookY: pose.lookY,
          errorSignal: pose.errorSignal,
        ),
      ),
    ),
  );

  return Container(
    constraints: BoxConstraints(minHeight: minH),
    alignment: Alignment.center,
    color: headerBg,
    padding: EdgeInsets.fromLTRB(
      _mobileHorizontalInset,
      topInset + (isKeyboardCompact ? 12 : 16),
      _mobileHorizontalInset,
      isKeyboardCompact ? 12 : 16,
    ),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        // Mascot: pops in on load, bounces and wiggles on Sign In / Sign Up.
        ScaleTransition(
          scale: reduceMotion
              ? const AlwaysStoppedAnimation(1.0)
              : CurvedAnimation(
                  parent: _entranceCtrl,
                  curve: const Interval(0.0, 0.6, curve: Curves.easeOutBack),
                ),
          child: TweenAnimationBuilder<double>(
            tween: Tween<double>(end: _isLogin ? 0.0 : 1.0),
            duration: Duration(milliseconds: reduceMotion ? 0 : 520),
            curve: Curves.easeInOutCubic,
            builder: (context, t, child) => Transform.rotate(
              angle: math.sin(t * math.pi * 2) * 0.14,
              child: Transform.scale(
                scale: 1 + math.sin(t * math.pi) * 0.14,
                child: child,
              ),
            ),
            child: AnimatedOpacity(
              opacity: _visual == _SubmitVisual.loginSuccess && !reduceMotion
                  ? 0.0
                  : 1.0,
              duration: const Duration(milliseconds: 90),
              child: mascot,
            ),
          ),
        ),
        const SizedBox(height: 12),
        rise(
          0.2,
          0.8,
          AnimatedSwitcher(
            duration: Duration(milliseconds: reduceMotion ? 140 : 380),
            switchInCurve: Curves.easeOutCubic,
            switchOutCurve: Curves.easeInCubic,
            layoutBuilder: (currentChild, previousChildren) => Stack(
              alignment: Alignment.center,
              children: [...previousChildren, ?currentChild],
            ),
            transitionBuilder: (child, anim) {
              if (reduceMotion) {
                return FadeTransition(opacity: anim, child: child);
              }
              return FadeTransition(
                opacity: anim,
                child: SlideTransition(
                  position: Tween<Offset>(
                    begin: const Offset(0, 0.25),
                    end: Offset.zero,
                  ).animate(anim),
                  child: ScaleTransition(
                    scale: Tween<double>(begin: 0.92, end: 1).animate(anim),
                    child: child,
                  ),
                ),
              );
            },
            child: Column(
              key: ValueKey('header_$_isLogin'),
              mainAxisSize: MainAxisSize.min,
              children: [
                // One line on every width, so the header height stays stable.
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    _isLogin ? 'Hello, Sign in!' : 'Create account',
                    maxLines: 1,
                    textAlign: TextAlign.center,
                    style: GoogleFonts.sourceSerif4(
                      fontSize: isKeyboardCompact ? 28 : 35 * scale,
                      fontWeight: FontWeight.w700,
                      height: 1.15,
                      letterSpacing: -0.3,
                      color: headerFg,
                    ),
                  ),
                ),
                if (!isKeyboardCompact) ...[
                  const SizedBox(height: 8),
                  Text(
                    _isLogin
                        ? 'Sign in to continue building with Jinnling.'
                        : 'Start coding with your AI workspace.',
                    textAlign: TextAlign.center,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: GoogleFonts.inter(
                      fontSize: 14.5 * widthScale,
                      height: 1.4,
                      color: subtitleFg,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    ),
  );
}

  Widget _buildStepTwoFields({
    required bool forLogin,
    required bool isActive,
    required bool fieldsDisabled,
    required AppPalette palette,
  }) {
    final passwordField = _AuthField(
      key: isActive ? const Key('field_password') : null,
      label: 'Password',
      hint: forLogin ? 'Enter your password' : 'At least 8 characters',
      controller: _passCtrl,
      focusNode: _passFocus,
      palette: palette,
      enabled: !fieldsDisabled && isActive && (!forLogin || _emailChecked),
      obscureText: _obscurePass,
      errorText: _passError,
      keyboardType: TextInputType.visiblePassword,
      textInputAction: forLogin || !_showConfirmPassword
          ? TextInputAction.done
          : TextInputAction.next,
      autofillHints: [
        forLogin ? AutofillHints.password : AutofillHints.newPassword,
      ],
      suffix: IconButton(
        key: isActive ? const Key('toggle_password_visibility') : null,
        tooltip: _obscurePass ? 'Show password' : 'Hide password',
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints.tightFor(width: 48, height: 48),
        alignment: Alignment.centerRight,
        style: IconButton.styleFrom(
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          padding: EdgeInsets.zero,
          minimumSize: const Size(48, 48),
        ),
        icon: Icon(
          _obscurePass
              ? Icons.visibility_outlined
              : Icons.visibility_off_outlined,
          size: 19,
          color: palette.muted,
        ),
        onPressed: fieldsDisabled || !isActive || (forLogin && !_emailChecked)
            ? null
            : () {
                setState(() => _obscurePass = !_obscurePass);
                _syncMascotPose();
              },
      ),
      onChanged: _onPasswordChanged,
      onSubmitted: (_) {
        if (forLogin) {
          _submit();
        } else if (_showConfirmPassword) {
          _confirmPassFocus.requestFocus();
        }
      },
    );

    if (forLogin) {
      return AnimatedBuilder(
        animation: _revealCtrl,
        builder: (context, child) {
          if (!isActive || (_revealCtrl.value == 0.0 && !_emailChecked)) {
            return const SizedBox.shrink();
          }
          return IgnorePointer(
            ignoring: !_emailChecked,
            child: ExcludeFocus(
              excluding: !_emailChecked,
              child: ClipRect(
                child: SizeTransition(
                  sizeFactor: _revealSize,
                  alignment: Alignment.topCenter,
                  child: FadeTransition(
                    opacity: _revealFade,
                    child: SlideTransition(
                      position: _revealSlide,
                      child: child,
                    ),
                  ),
                ),
              ),
            ),
          );
        },
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [const SizedBox(height: 18), passwordField],
        ),
      );
    }

    // Signup: show Email + Password immediately; reveal Confirm password once both are filled.
    final confirmSection = _AuthField(
      key: isActive ? const Key('field_confirm_password') : null,
      label: 'Confirm password',
      hint: 'Re-enter your password',
      controller: _confirmPassCtrl,
      focusNode: _confirmPassFocus,
      palette: palette,
      enabled: !fieldsDisabled && isActive && _showConfirmPassword,
      obscureText: _obscureConfirm,
      errorText: _confirmError,
      keyboardType: TextInputType.visiblePassword,
      textInputAction: TextInputAction.done,
      autofillHints: const [AutofillHints.newPassword],
      suffix: IconButton(
        key: isActive ? const Key('toggle_confirm_visibility') : null,
        tooltip: _obscureConfirm ? 'Show password' : 'Hide password',
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints.tightFor(width: 48, height: 48),
        alignment: Alignment.centerRight,
        style: IconButton.styleFrom(
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          padding: EdgeInsets.zero,
          minimumSize: const Size(48, 48),
        ),
        icon: Icon(
          _obscureConfirm
              ? Icons.visibility_outlined
              : Icons.visibility_off_outlined,
          size: 19,
          color: palette.muted,
        ),
        onPressed: fieldsDisabled || !isActive || !_showConfirmPassword
            ? null
            : () {
                setState(() => _obscureConfirm = !_obscureConfirm);
                _syncMascotPose();
              },
      ),
      onChanged: (_) {
        if (_confirmError != null) setState(() => _confirmError = null);
      },
      onSubmitted: (_) => _submit(),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 18),
        passwordField,
        AnimatedBuilder(
          animation: _revealCtrl,
          builder: (context, child) {
            if (!isActive ||
                (_revealCtrl.value == 0.0 && !_showConfirmPassword)) {
              return const SizedBox.shrink();
            }
            return IgnorePointer(
              ignoring: !_showConfirmPassword,
              child: ExcludeFocus(
                excluding: !_showConfirmPassword,
                child: ClipRect(
                  child: SizeTransition(
                    sizeFactor: _revealSize,
                    alignment: Alignment.topCenter,
                    child: FadeTransition(
                      opacity: _revealFade,
                      child: SlideTransition(
                        position: _revealSlide,
                        child: child,
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [const SizedBox(height: 18), confirmSection],
          ),
        ),
      ],
    );
  }

  Widget _signupReveal(int index, Widget child) {
    final start = (0.60 + index * 0.05).clamp(0.60, 0.85);
    final end = (start + 0.15).clamp(0.0, 1.0);
    final anim = CurvedAnimation(
      parent: _swapCtrl,
      curve: Interval(start, end, curve: Curves.easeOutCubic),
    );
    return FadeTransition(
      opacity: anim,
      child: AnimatedBuilder(
        animation: anim,
        builder: (context, child) => Transform.translate(
          offset: Offset(0, 12.0 * (1.0 - anim.value)),
          child: child,
        ),
        child: child,
      ),
    );
  }

  Widget _buildWebFormPane({
    required bool forLogin,
    required AuthProvider auth,
    required AppPalette palette,
    required Color errorScheme,
    required bool isAuthenticating,
    required bool fieldsDisabled,
    required double maxButtonWidth,
    required bool reduceMotion,
  }) {
    final isActive = forLogin == _isLogin;
    final errorBanner = AnimatedSwitcher(
      duration: const Duration(milliseconds: 200),
      child: auth.error != null
          ? Container(
              key: ValueKey('err_${forLogin}_${auth.error}'),
              margin: const EdgeInsets.only(bottom: 18),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              decoration: BoxDecoration(
                color: errorScheme.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: errorScheme.withValues(alpha: 0.35)),
              ),
              child: Row(
                children: [
                  Icon(
                    Icons.error_outline_rounded,
                    color: errorScheme,
                    size: 18,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      auth.error!,
                      style: GoogleFonts.inter(
                        fontSize: 13,
                        color: errorScheme,
                      ),
                    ),
                  ),
                ],
              ),
            )
          : const SizedBox.shrink(),
    );

    Widget wrapItem(int i, Widget child) =>
        forLogin ? child : _signupReveal(i, child);

    final heading = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          forLogin ? 'Sign in to Jinnling' : 'Create account',
          style: GoogleFonts.sourceSerif4(
            fontSize: 30,
            fontWeight: FontWeight.w700,
            height: 1.15,
            letterSpacing: -0.3,
            color: palette.text,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          forLogin
              ? 'Sign in to continue building with Jinnling.'
              : 'Start coding with your AI workspace.',
          style: GoogleFonts.inter(
            fontSize: 14,
            height: 1.4,
            color: palette.muted,
          ),
        ),
        const SizedBox(height: 28),
      ],
    );

    final primaryButton = Center(
      child: AnimatedScale(
        scale: _isPrimaryPressed && !fieldsDisabled && isActive ? 0.97 : 1.0,
        duration: Duration(milliseconds: reduceMotion ? 0 : 100),
        curve: Curves.easeOutCubic,
        child: AnimatedContainer(
          key: isActive
              ? (forLogin ? _loginButtonKey : _signupButtonKey)
              : null,
          duration: Duration(milliseconds: reduceMotion ? 100 : 220),
          curve: Curves.easeOutCubic,
          width: isAuthenticating || _isBusy ? 52.0 : maxButtonWidth,
          height: 52,
          child: Material(
            color: palette.buttonBg,
            borderRadius: BorderRadius.circular(26),
            child: InkWell(
              key: isActive ? const Key('primary_auth_button') : null,
              borderRadius: BorderRadius.circular(26),
              onHighlightChanged: (v) {
                if (isActive && _isPrimaryPressed != v) {
                  setState(() => _isPrimaryPressed = v);
                }
              },
              onTap: fieldsDisabled || !isActive ? null : _onPrimaryAction,
              child: Center(
                child: _buildButtonContent(
                  palette: palette,
                  isAuthenticating: isAuthenticating,
                ),
              ),
            ),
          ),
        ),
      ),
    );

    final switchButton = Center(
      child: TextButton(
        key: isActive ? const Key('switch_auth_mode_button') : null,
        onPressed: fieldsDisabled || !isActive ? null : _toggleMode,
        child: Text.rich(
          TextSpan(
            text: forLogin
                ? "Don't have an account? "
                : 'Already have an account? ',
            style: GoogleFonts.inter(fontSize: 14, color: palette.muted),
            children: [
              TextSpan(
                text: forLogin ? 'Sign Up' : 'Sign In',
                style: GoogleFonts.inter(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: palette.accent,
                ),
              ),
            ],
          ),
        ),
      ),
    );

    return Column(
      key: ValueKey('web_form_${forLogin ? 'login' : 'signup'}'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        wrapItem(0, heading),
        errorBanner,
        AutofillGroup(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              wrapItem(
                forLogin ? 0 : 1,
                _AuthField(
                  key: isActive ? const Key('field_email') : null,
                  label: 'Email',
                  hint: 'Enter your email id',
                  controller: _emailCtrl,
                  focusNode: _emailFocus,
                  palette: palette,
                  enabled: !fieldsDisabled && isActive,
                  isValidCheck: _checkEmailValid,
                  errorText: _emailError,
                  keyboardType: TextInputType.emailAddress,
                  textInputAction: !forLogin || _emailChecked
                      ? TextInputAction.next
                      : TextInputAction.done,
                  autofillHints: const [AutofillHints.email],
                  onChanged: _onEmailChanged,
                  onSubmitted: (_) {
                    if (forLogin && !_emailChecked) {
                      _handleContinue();
                    } else {
                      _passFocus.requestFocus();
                    }
                  },
                ),
              ),
              _buildStepTwoFields(
                forLogin: forLogin,
                isActive: isActive,
                fieldsDisabled: fieldsDisabled,
                palette: palette,
              ),
            ],
          ),
        ),
        const SizedBox(height: 28),
        wrapItem(5, primaryButton),
        if (!forLogin && _visual == _SubmitVisual.signupSuccess)
          Padding(
            padding: const EdgeInsets.only(top: 14),
            child: AnimatedBuilder(
              animation: _successCtrl,
              builder: (context, _) {
                final op = (_successCtrl.value * 2.5).clamp(0.0, 1.0);
                return Text(
                  'Account created',
                  textAlign: TextAlign.center,
                  style: GoogleFonts.inter(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: palette.accent.withValues(alpha: op),
                  ),
                );
              },
            ),
          ),
        if (forLogin) ...[
          const SizedBox(height: 14),
          SizedBox(
            height: 52,
            child: OutlinedButton.icon(
              key: isActive ? const Key('google_auth_button') : null,
              onPressed: fieldsDisabled || !isActive ? null : _submitGoogle,
              icon: const _GoogleLogoIcon(size: 19),
              label: Text(
                'Continue with Google',
                style: GoogleFonts.inter(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: palette.text,
                ),
              ),
              style: OutlinedButton.styleFrom(
                backgroundColor: palette.surface,
                side: BorderSide(color: palette.border),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(26),
                ),
              ),
            ),
          ),
        ],
        const SizedBox(height: 20),
        wrapItem(5, switchButton),
      ],
    );
  }

  Widget _buildWebSplitLayout({
    required BoxConstraints viewport,
    required AuthProvider auth,
    required AppPalette palette,
    required Color errorScheme,
    required bool isAuthenticating,
    required bool fieldsDisabled,
    required double maxButtonWidth,
    required bool reduceMotion,
    required Color headerBg,
    required Animation<double> sheetRiseAnim,
  }) {
    final isDark = palette.isDark;
    final headerFg = isDark ? palette.text : AppPalette.light.surface;
    final subtitleFg = isDark
        ? palette.muted
        : AppPalette.light.surface.withValues(alpha: 0.85);
    final halfWidth = viewport.maxWidth / 2;

    return AnimatedBuilder(
      animation: _swapCtrl,
      builder: (context, _) {
        final slideT = _panelSlide.value;
        final loginHidden = _swapCtrl.value > 0.30;
        final signupHidden = _swapCtrl.value < 0.60;

        final formPanel = Positioned(
          top: 0,
          bottom: 0,
          left: slideT * halfWidth,
          width: halfWidth,
          child: ColoredBox(
            color: palette.surface,
            child: SafeArea(
              child: Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 32,
                    vertical: 32,
                  ),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(
                      maxWidth: _webFormMaxWidth,
                    ),
                    child: AnimatedBuilder(
                      animation: _shakeCtrl,
                      builder: (context, child) {
                        final t = _shakeCtrl.value;
                        final dx = reduceMotion || t == 0.0 || t == 1.0
                            ? 0.0
                            : math.sin(t * math.pi * 4) * (1.0 - t) * 10.0;
                        return Transform.translate(
                          offset: Offset(dx, 0),
                          child: child,
                        );
                      },
                      child: FadeTransition(
                        opacity: sheetRiseAnim,
                        child: AnimatedBuilder(
                          animation: sheetRiseAnim,
                          builder: (context, child) {
                            final dy = reduceMotion
                                ? 0.0
                                : 20.0 * (1.0 - sheetRiseAnim.value);
                            return Transform.translate(
                              offset: Offset(0, dy),
                              child: child,
                            );
                          },
                          child: Stack(
                            alignment: Alignment.center,
                            children: [
                              if (_swapCtrl.value < 0.30)
                                IgnorePointer(
                                  ignoring: loginHidden,
                                  child: ExcludeFocus(
                                    excluding: loginHidden,
                                    child: FadeTransition(
                                      opacity: _loginFade,
                                      child: Transform.translate(
                                        offset: Offset(_loginSlideX.value, 0),
                                        child: _buildWebFormPane(
                                          forLogin: true,
                                          auth: auth,
                                          palette: palette,
                                          errorScheme: errorScheme,
                                          isAuthenticating: isAuthenticating,
                                          fieldsDisabled: fieldsDisabled,
                                          maxButtonWidth: maxButtonWidth,
                                          reduceMotion: reduceMotion,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              if (_swapCtrl.value > 0.60)
                                IgnorePointer(
                                  ignoring: signupHidden,
                                  child: ExcludeFocus(
                                    excluding: signupHidden,
                                    child: _buildWebFormPane(
                                      forLogin: false,
                                      auth: auth,
                                      palette: palette,
                                      errorScheme: errorScheme,
                                      isAuthenticating: isAuthenticating,
                                      fieldsDisabled: fieldsDisabled,
                                      maxButtonWidth: maxButtonWidth,
                                      reduceMotion: reduceMotion,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

        final iconPanel = Positioned(
          top: 0,
          bottom: 0,
          left: (1.0 - slideT) * halfWidth,
          width: halfWidth,
          child: Container(
            decoration: BoxDecoration(
              color: headerBg,
              border: Border(
                left: BorderSide(color: palette.border),
                right: BorderSide(color: palette.border),
              ),
            ),
            child: SafeArea(
              child: Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 32,
                    vertical: 32,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      ScaleTransition(
                        scale: _iconScale,
                        child: AnimatedOpacity(
                          opacity:
                              _visual == _SubmitVisual.loginSuccess &&
                                  !reduceMotion
                              ? 0.0
                              : 1.0,
                          duration: const Duration(milliseconds: 90),
                          child: SizedBox(
                            key: _mascotBadgeKey,
                            child: ValueListenableBuilder<_MascotPose>(
                              valueListenable: _mascotPose,
                              builder: (context, pose, _) => FloatingMascot(
                                size: 180.0,
                                child: JinnlingMascot(
                                  key: const Key('jinnling_mascot'),
                                  size: 180.0,
                                  mood: pose.mood,
                                  lookX: pose.lookX,
                                  lookY: pose.lookY,
                                  errorSignal: pose.errorSignal,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 24),
                      Text(
                        'Jinnling',
                        style: GoogleFonts.sourceSerif4(
                          fontSize: 32,
                          fontWeight: FontWeight.w700,
                          letterSpacing: -0.4,
                          color: headerFg,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'Your calm AI coding workspace',
                        textAlign: TextAlign.center,
                        style: GoogleFonts.inter(
                          fontSize: 14,
                          color: subtitleFg,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );

        return Stack(children: [formPanel, iconPanel]);
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthProvider>();
    final palette = AppPalette.of(context);
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final errorScheme = Theme.of(context).colorScheme.error;

    if (auth.sessionExpiredMessage != null) {
      final msg = auth.sessionExpiredMessage!;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              msg,
              style: GoogleFonts.inter(fontWeight: FontWeight.w600),
            ),
            behavior: SnackBarBehavior.floating,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
        );
        auth.clearSessionExpiredMessage();
      });
    }

    final isAuthenticating =
        _visual == _SubmitVisual.loading ||
        _isCheckingEmail ||
        auth.status == AuthStatus.authenticating;
    final fieldsDisabled = _isBusy || isAuthenticating;
    final sheetRiseAnim = CurvedAnimation(
      parent: _entranceCtrl,
      curve: const Interval(0.08, 0.72, curve: Curves.easeOutQuart),
    );

    final mediaPadding = MediaQuery.paddingOf(context);
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.light,
        statusBarBrightness: Brightness.dark,
        systemNavigationBarColor: palette.surface,
        systemNavigationBarIconBrightness: palette.isDark
            ? Brightness.light
            : Brightness.dark,
      ),
      child: Scaffold(
        backgroundColor: palette.background,
        body: Stack(
          children: [
            LayoutBuilder(
              builder: (context, viewport) {
                final isWebSplit =
                    kIsWeb && viewport.maxWidth >= _webSplitBreakpoint;
                final isWide = viewport.maxWidth > 520;
                final keyboardOpen =
                    MediaQuery.viewInsetsOf(context).bottom > 0;
                final isCompactPhone =
                    viewport.maxWidth <= 360 || viewport.maxHeight < 620;
                final isKeyboardCompact =
                    !isWide && (keyboardOpen || viewport.maxHeight < 480);
                final headerBg = palette.isDark
                    ? palette.chipSurface
                    : palette.accent;
                final maxButtonWidth = isWebSplit
                    ? math.min(
                        _webFormMaxWidth,
                        math.max(52.0, viewport.maxWidth / 2 - 64.0),
                      )
                    : math.max(
                        52.0,
                        (isWide ? 440.0 : viewport.maxWidth) - 48.0,
                      );
                final pillButtonWidth = math.min(260.0, maxButtonWidth);

                final headerSection = _buildHeaderBand(
                  palette: palette,
                  reduceMotion: reduceMotion,
                  isCompactWidth: isCompactPhone,
                  isKeyboardCompact: isKeyboardCompact,
                  topInset: isWide ? 0.0 : mediaPadding.top,
                  targetHeight: !isWide && !isKeyboardCompact
                      ? viewport.maxHeight * 0.40
                      : null,
                );

                final formContent = Column(
                  key: ValueKey(_isLogin),
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // Server error banner (fades in smoothly)
                    AnimatedSwitcher(
                      duration: const Duration(milliseconds: 200),
                      child: auth.error != null
                          ? Container(
                              key: ValueKey(auth.error),
                              margin: const EdgeInsets.only(bottom: 18),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 12,
                              ),
                              decoration: BoxDecoration(
                                color: errorScheme.withValues(alpha: 0.10),
                                borderRadius: BorderRadius.circular(14),
                                border: Border.all(
                                  color: errorScheme.withValues(alpha: 0.35),
                                ),
                              ),
                              child: Row(
                                children: [
                                  Icon(
                                    Icons.error_outline_rounded,
                                    color: errorScheme,
                                    size: 18,
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Text(
                                      auth.error!,
                                      style: GoogleFonts.inter(
                                        fontSize: 13,
                                        color: errorScheme,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            )
                          : const SizedBox.shrink(),
                    ),

                    _stagger(
                      1,
                      reduceMotion,
                      AutofillGroup(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            _AuthField(
                              key: const Key('field_email'),
                              label: 'Email',
                              hint: 'Enter your email id',
                              controller: _emailCtrl,
                              focusNode: _emailFocus,
                              palette: palette,
                              enabled: !fieldsDisabled,
                              isValidCheck: _checkEmailValid,
                              errorText: _emailError,
                              keyboardType: TextInputType.emailAddress,
                              textInputAction: !_isLogin || _emailChecked
                                  ? TextInputAction.next
                                  : TextInputAction.done,
                              autofillHints: const [AutofillHints.email],
                              onChanged: _onEmailChanged,
                              onSubmitted: (_) {
                                if (_isLogin && !_emailChecked) {
                                  _handleContinue();
                                } else {
                                  _passFocus.requestFocus();
                                }
                              },
                            ),
                            _buildStepTwoFields(
                              forLogin: _isLogin,
                              isActive: true,
                              fieldsDisabled: fieldsDisabled,
                              palette: palette,
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 28),

                    _stagger(
                      2,
                      reduceMotion,
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          // Primary pill button (press feedback + circle morph on submit)
                          Center(
                            child: AnimatedScale(
                              scale: _isPrimaryPressed && !fieldsDisabled
                                  ? 0.97
                                  : 1.0,
                              duration: Duration(
                                milliseconds: reduceMotion ? 0 : 100,
                              ),
                              curve: Curves.easeOutCubic,
                              child: AnimatedContainer(
                                key: _isLogin
                                    ? _loginButtonKey
                                    : _signupButtonKey,
                                duration: Duration(
                                  milliseconds: reduceMotion ? 100 : 220,
                                ),
                                curve: Curves.easeOutCubic,
                                width: isAuthenticating || _isBusy
                                    ? 52.0
                                    : pillButtonWidth,
                                height: 52,
                                child: Material(
                                  color: palette.buttonBg,
                                  borderRadius: BorderRadius.circular(26),
                                  child: InkWell(
                                    key: const Key('primary_auth_button'),
                                    borderRadius: BorderRadius.circular(26),
                                    onHighlightChanged: (v) {
                                      if (_isPrimaryPressed != v) {
                                        setState(() => _isPrimaryPressed = v);
                                      }
                                    },
                                    onTap: fieldsDisabled
                                        ? null
                                        : _onPrimaryAction,
                                    child: Center(
                                      child: _buildButtonContent(
                                        palette: palette,
                                        isAuthenticating: isAuthenticating,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),

                          if (_visual == _SubmitVisual.signupSuccess)
                            Padding(
                              padding: const EdgeInsets.only(top: 14),
                              child: AnimatedBuilder(
                                animation: _successCtrl,
                                builder: (context, _) {
                                  final op = (_successCtrl.value * 2.5).clamp(
                                    0.0,
                                    1.0,
                                  );
                                  return Text(
                                    'Account created',
                                    textAlign: TextAlign.center,
                                    style: GoogleFonts.inter(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w600,
                                      color: palette.accent.withValues(
                                        alpha: op,
                                      ),
                                    ),
                                  );
                                },
                              ),
                            ),

                          if (_isLogin) ...[
                            const SizedBox(height: 14),
                            Center(
                              child: SizedBox(
                                width: pillButtonWidth,
                                height: 52,
                                child: OutlinedButton.icon(
                                  key: const Key('google_auth_button'),
                                  onPressed: fieldsDisabled
                                      ? null
                                      : _submitGoogle,
                                  icon: const _GoogleLogoIcon(size: 19),
                                  label: Text(
                                    'Continue with Google',
                                    style: GoogleFonts.inter(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w600,
                                      color: palette.text,
                                    ),
                                  ),
                                  style: OutlinedButton.styleFrom(
                                    backgroundColor: palette.surface,
                                    side: BorderSide(color: palette.border),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(26),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ],

                          const SizedBox(height: 20),

                          Center(
                            child: TextButton(
                              key: const Key('switch_auth_mode_button'),
                              onPressed: fieldsDisabled ? null : _toggleMode,
                              child: Text.rich(
                                TextSpan(
                                  text: _isLogin
                                      ? "Don't have an account? "
                                      : 'Already have an account? ',
                                  style: GoogleFonts.inter(
                                    fontSize: 14,
                                    color: palette.muted,
                                  ),
                                  children: [
                                    TextSpan(
                                      text: _isLogin ? 'Sign Up' : 'Sign In',
                                      style: GoogleFonts.inter(
                                        fontSize: 14,
                                        fontWeight: FontWeight.w600,
                                        color: palette.accent,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                );

                if (isWebSplit) {
                  return _buildWebSplitLayout(
                    viewport: viewport,
                    auth: auth,
                    palette: palette,
                    errorScheme: errorScheme,
                    isAuthenticating: isAuthenticating,
                    fieldsDisabled: fieldsDisabled,
                    maxButtonWidth: maxButtonWidth,
                    reduceMotion: reduceMotion,
                    headerBg: headerBg,
                    sheetRiseAnim: sheetRiseAnim,
                  );
                }

                final formSheet = AnimatedBuilder(
                  animation: _shakeCtrl,
                  builder: (context, child) {
                    final t = _shakeCtrl.value;
                    final dx = reduceMotion || t == 0.0 || t == 1.0
                        ? 0.0
                        : math.sin(t * math.pi * 4) * (1.0 - t) * 10.0;
                    return Transform.translate(
                      offset: Offset(dx, 0),
                      child: child,
                    );
                  },
                  child: FadeTransition(
                    opacity: sheetRiseAnim,
                    child: AnimatedBuilder(
                      animation: sheetRiseAnim,
                      builder: (context, child) {
                        final dy = reduceMotion
                            ? 0.0
                            : 24.0 * (1.0 - sheetRiseAnim.value);
                        return Transform.translate(
                          offset: Offset(0, dy),
                          child: child,
                        );
                      },
                      child: Container(
                        decoration: BoxDecoration(
                          color: palette.surface,
                          borderRadius: const BorderRadius.vertical(
                            top: Radius.circular(32),
                          ),
                          border: Border(
                            top: BorderSide(color: palette.border),
                          ),
                        ),
                        padding: EdgeInsets.fromLTRB(
                          24,
                          isKeyboardCompact ? 20 : (isCompactPhone ? 24 : 32),
                          24,
                          (isKeyboardCompact ? 20 : 28) +
                              (isWide ? 0.0 : mediaPadding.bottom),
                        ),
                        alignment: Alignment.center,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(
                            maxWidth: 250.0,
                          ),
                          child: reduceMotion
                              ? AnimatedSwitcher(
                                  duration: Duration.zero,
                                  switchInCurve: Curves.easeOutCubic,
                                  switchOutCurve: Curves.easeInCubic,
                                  layoutBuilder: (currentChild, previousChildren) =>
                                      Stack(
                                        alignment: Alignment.center,
                                        children: [
                                          ...previousChildren,
                                          ?currentChild,
                                        ],
                                      ),
                                  transitionBuilder: (child, anim) =>
                                      FadeTransition(opacity: anim, child: child),
                                  child: formContent,
                                )
                              : AnimatedSize(
                                  duration: const Duration(milliseconds: 260),
                                  curve: Curves.easeOutCubic,
                                  alignment: Alignment.center,
                                  child: AnimatedSwitcher(
                                    duration: Duration(milliseconds: kIsWeb ? 250 : 320),
                                    switchInCurve: Curves.easeOutCubic,
                                    switchOutCurve: Curves.easeInCubic,
                                    layoutBuilder: (currentChild, previousChildren) =>
                                        Stack(
                                          alignment: Alignment.center,
                                          children: [
                                            ...previousChildren,
                                            ?currentChild,
                                          ],
                                        ),
                                    transitionBuilder: (child, anim) {
                                      if (kIsWeb) {
                                        return FadeTransition(
                                          opacity: anim,
                                          child: child,
                                        );
                                      }
                                      final isIncoming =
                                          child.key == ValueKey(_isLogin);
                                      final beginOffset = Offset(
                                        isIncoming
                                            ? (_isLogin ? -0.08 : 0.08)
                                            : (_isLogin ? 0.08 : -0.08),
                                        0,
                                      );
                                      return FadeTransition(
                                        opacity: anim,
                                        child: SlideTransition(
                                          position: Tween<Offset>(
                                            begin: beginOffset,
                                            end: Offset.zero,
                                          ).animate(anim),
                                          child: child,
                                        ),
                                      );
                                    },
                                    child: formContent,
                                  ),
                                ),
                        ),
                      ),
                    ),
                  ),
                );

                if (isWide) {
                  return SafeArea(
                    child: Center(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 24,
                          vertical: 28,
                        ),
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 440),
                          child: Container(
                            decoration: BoxDecoration(
                              color: headerBg,
                              borderRadius: BorderRadius.circular(28),
                              border: Border.all(color: palette.border),
                            ),
                            clipBehavior: Clip.antiAlias,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [headerSection, formSheet],
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                }

                final mobileHeaderMinH = isKeyboardCompact
                    ? (isWide ? 0.0 : mediaPadding.top) + 124.0
                    : viewport.maxHeight * 0.40;
                return ColoredBox(
                  color: headerBg,
                  child: CustomScrollView(
                    slivers: [
                      SliverToBoxAdapter(child: headerSection),
                      SliverToBoxAdapter(
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            minHeight: math.max(
                              0.0,
                              viewport.maxHeight - mobileHeaderMinH,
                            ),
                          ),
                          child: formSheet,
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),

            // Full-screen post-success transition overlay (Mascot squash->jump->expand on Login / lime ripple on Sign-up)
            if (_visual == _SubmitVisual.loginSuccess ||
                _visual == _SubmitVisual.signupSuccess)
              Positioned.fill(
                child: IgnorePointer(
                  child: AnimatedBuilder(
                    animation: _successCtrl,
                    builder: (context, _) {
                      if (reduceMotion) return const SizedBox.shrink();
                      final isLoginSuccess =
                          _visual == _SubmitVisual.loginSuccess;
                      return Stack(
                        children: [
                          Positioned.fill(
                            child: CustomPaint(
                              painter: _SuccessOverlayPainter(
                                progress: _successCtrl.value,
                                origin: isLoginSuccess
                                    ? _mascotOrigin
                                    : _rippleOrigin,
                                color: palette.buttonBg,
                                isRippleOnly: !isLoginSuccess,
                              ),
                            ),
                          ),
                          if (isLoginSuccess)
                            Positioned(
                              left: _mascotOrigin.dx - 32,
                              top: _mascotOrigin.dy - 32,
                              child: JinnlingMascot(
                                key: const Key('jinnling_mascot_celebrate'),
                                size: 64,
                                mood: JinnlingMascotMood.celebrating,
                                celebrationProgress: _successCtrl.value,
                                showCodeGlyph: false,
                              ),
                            ),
                        ],
                      );
                    },
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildButtonContent({
    required AppPalette palette,
    required bool isAuthenticating,
  }) {
    if (_visual == _SubmitVisual.loginSuccess ||
    _visual == _SubmitVisual.signupSuccess) {
  final reduceMotion = MediaQuery.disableAnimationsOf(context);

  return AnimatedBuilder(
    animation: _successCtrl,
    builder: (context, _) {
      final v = reduceMotion ? 1.0 : _successCtrl.value;
      double phase(double start, double end) =>
          ((v - start) / (end - start)).clamp(0.0, 1.0);

      final pop = Curves.easeOutBack.transform(phase(0.0, 0.35));
      final draw = Curves.easeInOutCubic.transform(phase(0.1, 0.55));
      final burst = Curves.easeOutCubic.transform(phase(0.45, 0.95));
      final fade = 1.0 - burst;

      return SizedBox(
        width: 24,
        height: 24,
        child: Stack(
          alignment: Alignment.center,
          clipBehavior: Clip.none,
          children: [
            // Expanding ring
            Transform.scale(
              scale: 1.0 + burst * 0.8,
              child: Container(
                width: 24,
                height: 24,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: palette.buttonFg.withValues(alpha: 0.6 * fade),
                    width: 2,
                  ),
                ),
              ),
            ),
            // Sparks
            for (var i = 0; i < 6; i++)
              Transform.translate(
                offset: Offset.fromDirection(
                  i * math.pi / 3,
                  10 + burst * 13,
                ),
                child: Container(
                  width: 3,
                  height: 3,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: palette.buttonFg.withValues(
                      alpha: burst > 0 ? fade : 0,
                    ),
                  ),
                ),
              ),
            // Tick: pops in and straightens while drawing
            Transform.rotate(
              angle: (1 - draw) * -0.5,
              child: Transform.scale(
                scale: pop,
                child: CustomPaint(
                  size: const Size(24, 24),
                  painter: _CheckmarkPainter(
                    progress: draw,
                    color: palette.buttonFg,
                  ),
                ),
              ),
            ),
          ],
        ),
      );
    },
  );
}

    if (isAuthenticating) {
      return SizedBox(
        width: 22,
        height: 22,
        child: CircularProgressIndicator(
          strokeWidth: 2.2,
          valueColor: AlwaysStoppedAnimation<Color>(palette.buttonFg),
        ),
      );
    }

    return Text(
      !_isLogin ? 'Sign Up' : (!_emailChecked ? 'Continue' : 'Login'),
      style: GoogleFonts.inter(
        fontSize: 15,
        fontWeight: FontWeight.w600,
        color: palette.buttonFg,
      ),
    );
  }
}

class _AuthField extends StatefulWidget {
  const _AuthField({
    super.key,
    required this.label,
    required this.hint,
    required this.controller,
    required this.focusNode,
    required this.palette,
    required this.enabled,
    this.isValidCheck,
    this.obscureText = false,
    this.errorText,
    this.keyboardType,
    this.textInputAction,
    this.autofillHints,
    this.suffix,
    this.onChanged,
    this.onSubmitted,
  });

  final String label;
  final String hint;
  final TextEditingController controller;
  final FocusNode focusNode;
  final AppPalette palette;
  final bool enabled;
  final bool Function(String text)? isValidCheck;
  final bool obscureText;
  final String? errorText;
  final TextInputType? keyboardType;
  final TextInputAction? textInputAction;
  final Iterable<String>? autofillHints;
  final Widget? suffix;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;

  @override
  State<_AuthField> createState() => _AuthFieldState();
}

class _AuthFieldState extends State<_AuthField> {
  bool _focused = false;
  bool _isValid = false;

  @override
  void initState() {
    super.initState();
    _focused = widget.focusNode.hasFocus;
    _isValid = widget.isValidCheck?.call(widget.controller.text) ?? false;
    widget.focusNode.addListener(_onFocusChange);
    widget.controller.addListener(_onTextChange);
  }

  @override
  void didUpdateWidget(covariant _AuthField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.focusNode != widget.focusNode) {
      oldWidget.focusNode.removeListener(_onFocusChange);
      widget.focusNode.addListener(_onFocusChange);
      _focused = widget.focusNode.hasFocus;
    }
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onTextChange);
      widget.controller.addListener(_onTextChange);
      _isValid = widget.isValidCheck?.call(widget.controller.text) ?? false;
    }
  }

  @override
  void dispose() {
    widget.focusNode.removeListener(_onFocusChange);
    widget.controller.removeListener(_onTextChange);
    super.dispose();
  }

  void _onFocusChange() {
    if (mounted && _focused != widget.focusNode.hasFocus) {
      setState(() => _focused = widget.focusNode.hasFocus);
    }
  }

  void _onTextChange() {
    final next = widget.isValidCheck?.call(widget.controller.text) ?? false;
    if (mounted && _isValid != next) {
      setState(() => _isValid = next);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.palette;
    final errorColor = Theme.of(context).colorScheme.error;
    final hasError = widget.errorText != null;
    final activeLine = hasError ? errorColor : (_focused ? p.accent : p.border);
    final labelColor = hasError ? errorColor : p.accent;
    final focusDuration = Duration(
      milliseconds: MediaQuery.disableAnimationsOf(context) ? 0 : 160,
    );

    final trailingWidget =
        widget.suffix ??
        AnimatedOpacity(
          opacity: _isValid && !hasError ? 1.0 : 0.0,
          duration: focusDuration,
          child: AnimatedScale(
            scale: _isValid && !hasError ? 1.0 : 0.75,
            duration: focusDuration,
            curve: Curves.easeOutBack,
            child: SizedBox(
              width: 36,
              height: 36,
              child: Center(
                child: Icon(Icons.check_rounded, size: 18, color: p.accent),
              ),
            ),
          ),
        );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        AnimatedDefaultTextStyle(
          duration: focusDuration,
          style: GoogleFonts.inter(
            fontSize: 12.5,
            fontWeight: FontWeight.w600,
            color: hasError
                ? errorColor
                : (_focused || _isValid ? labelColor : p.muted),
          ),
          child: Text(widget.label),
        ),
        const SizedBox(height: 2),
        TextField(
          controller: widget.controller,
          focusNode: widget.focusNode,
          enabled: widget.enabled,
          obscureText: widget.obscureText,
          keyboardType: widget.keyboardType,
          textInputAction: widget.textInputAction,
          autofillHints: widget.autofillHints,
          onChanged: widget.onChanged,
          onSubmitted: widget.onSubmitted,
          textAlignVertical: TextAlignVertical.center,
          style: GoogleFonts.inter(fontSize: 14.5, color: p.text),
          cursorColor: p.accent,
          decoration: InputDecoration(
            hintText: widget.hint,
            hintStyle: GoogleFonts.inter(
              fontSize: 14,
              color: p.muted.withValues(alpha: 0.65),
            ),
            border: InputBorder.none,
            contentPadding: const EdgeInsets.symmetric(vertical: 12),
            suffixIconConstraints: const BoxConstraints(
              minHeight: 36,
              minWidth: 36,
            ),
            suffixIcon: trailingWidget,
          ),
        ),
        AnimatedContainer(
          duration: focusDuration,
          curve: Curves.easeOutCubic,
          height: _focused || hasError ? 2.0 : 1.0,
          decoration: BoxDecoration(
            color: activeLine,
            borderRadius: BorderRadius.circular(1),
          ),
        ),
        AnimatedSwitcher(
          duration: focusDuration,
          child: hasError
              ? Padding(
                  key: ValueKey(widget.errorText),
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    widget.errorText!,
                    style: GoogleFonts.inter(fontSize: 12, color: errorColor),
                  ),
                )
              : const SizedBox.shrink(),
        ),
      ],
    );
  }
}

class _GoogleLogoIcon extends StatelessWidget {
  const _GoogleLogoIcon({this.size = 19});

  final double size;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(painter: _GoogleLogoPainter()),
    );
  }
}

class _GoogleLogoPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width / 24.0;
    final center = Offset(12 * s, 12 * s);
    final radius = 9.0 * s;
    final strokeW = 4.2 * s;
    final rect = Rect.fromCircle(center: center, radius: radius);

    final arcPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeW
      ..strokeCap = StrokeCap.butt
      ..isAntiAlias = true;

    // Red (top)
    arcPaint.color = const Color(0xFFEA4335);
    canvas.drawArc(rect, -2.356, 1.571, false, arcPaint);

    // Yellow (left)
    arcPaint.color = const Color(0xFFFBBC05);
    canvas.drawArc(rect, 2.356, 1.571, false, arcPaint);

    // Green (bottom)
    arcPaint.color = const Color(0xFF34A853);
    canvas.drawArc(rect, 0.785, 1.571, false, arcPaint);

    // Blue (right lower arc + crossbar)
    arcPaint.color = const Color(0xFF4285F4);
    canvas.drawArc(rect, -0.05, 0.86, false, arcPaint);

    final barPaint = Paint()
      ..color = const Color(0xFF4285F4)
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;
    canvas.drawRect(
      Rect.fromLTRB(12 * s, 9.9 * s, 21.1 * s, 14.1 * s),
      barPaint,
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class _CheckmarkPainter extends CustomPainter {
  _CheckmarkPainter({required this.progress, required this.color});

  final double progress;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (progress <= 0) return;
    final paint = Paint()
      ..color = color
      ..strokeWidth = 2.6
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;

    final p1 = Offset(size.width * 0.20, size.height * 0.52);
    final p2 = Offset(size.width * 0.42, size.height * 0.74);
    final p3 = Offset(size.width * 0.82, size.height * 0.28);

    final path = Path()..moveTo(p1.dx, p1.dy);
    if (progress < 0.45) {
      final t = progress / 0.45;
      path.lineTo(p1.dx + (p2.dx - p1.dx) * t, p1.dy + (p2.dy - p1.dy) * t);
    } else {
      final t = (progress - 0.45) / 0.55;
      path.lineTo(p2.dx, p2.dy);
      path.lineTo(p2.dx + (p3.dx - p2.dx) * t, p2.dy + (p3.dy - p2.dy) * t);
    }
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant _CheckmarkPainter oldDelegate) =>
      oldDelegate.progress != progress || oldDelegate.color != color;
}

class _SuccessOverlayPainter extends CustomPainter {
  _SuccessOverlayPainter({
    required this.progress,
    required this.origin,
    required this.color,
    required this.isRippleOnly,
  });

  final double progress;
  final Offset origin;
  final Color color;
  final bool isRippleOnly;

  @override
  void paint(Canvas canvas, Size size) {
    if (isRippleOnly) {
      final t = ((progress - 0.15) / 0.85).clamp(0.0, 1.0);
      if (t <= 0) return;
      final radius = 26.0 + t * 140.0;
      final paint = Paint()
        ..color = color.withValues(alpha: (1.0 - t) * 0.32)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 10.0 * (1.0 - t) + 2.0;
      canvas.drawCircle(origin, radius, paint);
      return;
    }

    if (progress <= 0.52) return;
    final t = Curves.easeInCubic.transform(
      ((progress - 0.52) / 0.44).clamp(0.0, 1.0),
    );
    final dx = math.max(origin.dx, size.width - origin.dx);
    final dy = math.max(origin.dy, size.height - origin.dy);
    final maxRadius = math.sqrt(dx * dx + dy * dy);
    final radius = 32.0 + t * maxRadius;
    canvas.drawCircle(origin, radius, Paint()..color = color);
  }

  @override
  bool shouldRepaint(covariant _SuccessOverlayPainter oldDelegate) =>
      oldDelegate.progress != progress ||
      oldDelegate.origin != origin ||
      oldDelegate.isRippleOnly != isRippleOnly;
}
