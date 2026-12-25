import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';

import 'package:jinnling/providers/auth_provider.dart';
import 'package:jinnling/screens/login_screen.dart';
import 'package:jinnling/screens/splash_screen.dart';
import 'package:jinnling/services/auth_service.dart';
import 'package:jinnling/theme/app_palette.dart';
import 'package:jinnling/widgets/jinnling_mascot.dart';

class FakeAuthProvider extends ChangeNotifier implements AuthProvider {
  AuthStatus _status = AuthStatus.unauthenticated;
  User? _user;
  String? _error;
  String? _sessionExpiredMessage;

  Future<bool> Function(String email, String password)? onLogin;
  Future<bool> Function(String email, String password, String fullName)? onRegister;
  Future<bool> Function()? onGoogleLogin;
  Future<bool?> Function(String email)? onCheckEmail;

  int loginCalls = 0;
  int registerCalls = 0;
  int checkEmailCalls = 0;
  Map<String, String>? lastRegisterArgs;

  @override
  AuthStatus get status => _status;

  @override
  User? get user => _user;

  @override
  String? get error => _error;

  @override
  String? get sessionExpiredMessage => _sessionExpiredMessage;

  @override
  bool get isSigningOut => false;

  @override
  Future<void> retryPendingRevocation() async {}

  @override
  String formatError(Object e) => e.toString();

  @override
  void setValidationError(String message) {
    _error = message;
    notifyListeners();
  }

  @override
  void triggerSessionExpiry() {
    _sessionExpiredMessage = 'Session expired, please login again';
    _status = AuthStatus.unauthenticated;
    notifyListeners();
  }

  @override
  void clearError() {
    if (_error != null) {
      _error = null;
      notifyListeners();
    }
  }

  @override
  Future<bool?> checkEmailExists(String email) async {
    checkEmailCalls++;
    _error = null;
    notifyListeners();
    if (onCheckEmail != null) {
      return onCheckEmail!(email);
    }
    return true;
  }

  @override
  void clearSessionExpiredMessage() {
    _sessionExpiredMessage = null;
    notifyListeners();
  }

  @override
  Future<bool> login(String email, String password, {String? otpCode}) async {
    loginCalls++;
    _status = AuthStatus.authenticating;
    _error = null;
    notifyListeners();
    final ok = await (onLogin?.call(email, password) ?? Future.value(true));
    _status = ok ? AuthStatus.authenticated : AuthStatus.unauthenticated;
    if (!ok && _error == null) _error = 'Invalid email or password';
    notifyListeners();
    return ok;
  }

  @override
  Future<bool> register(String email, String password, String fullName) async {
    registerCalls++;
    lastRegisterArgs = {'email': email, 'password': password, 'full_name': fullName};
    _status = AuthStatus.authenticating;
    _error = null;
    notifyListeners();
    final ok = await (onRegister?.call(email, password, fullName) ?? Future.value(true));
    _status = ok ? AuthStatus.authenticated : AuthStatus.unauthenticated;
    if (!ok && _error == null) _error = 'Registration failed';
    notifyListeners();
    return ok;
  }

  @override
  Future<bool> googleLogin() async {
    _status = AuthStatus.authenticating;
    _error = null;
    notifyListeners();
    final ok = await (onGoogleLogin?.call() ?? Future.value(true));
    _status = ok ? AuthStatus.authenticated : AuthStatus.unauthenticated;
    notifyListeners();
    return ok;
  }

  @override
  Future<bool> signOut() async {
    _user = null;
    _status = AuthStatus.unauthenticated;
    notifyListeners();
    return true;
  }

  @override
  Future<bool> deleteAccount() async {
    await signOut();
    return true;
  }

  void failWith(String msg) {
    _error = msg;
    _status = AuthStatus.unauthenticated;
    notifyListeners();
  }
}

Widget _wrapScreen({
  required FakeAuthProvider auth,
  ThemeMode themeMode = ThemeMode.dark,
  ValueChanged<bool>? onHoldNavigation,
  bool disableAnimations = false,
  double textScale = 1.0,
}) {
  return ChangeNotifierProvider<AuthProvider>.value(
    value: auth,
    child: MaterialApp(
      themeMode: themeMode,
      theme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.light,
        scaffoldBackgroundColor: AppPalette.light.background,
        extensions: const <ThemeExtension<dynamic>>[AppPalette.light],
      ),
      darkTheme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        scaffoldBackgroundColor: AppPalette.dark.background,
        extensions: const <ThemeExtension<dynamic>>[AppPalette.dark],
      ),
      builder: (context, child) {
        final mq = MediaQuery.of(context);
        return MediaQuery(
          data: mq.copyWith(
            disableAnimations: disableAnimations,
            textScaler: TextScaler.linear(textScale),
          ),
          child: child!,
        );
      },
      home: LoginScreen(onHoldNavigation: onHoldNavigation),
    ),
  );
}

Future<void> _pumpFrames(WidgetTester tester, [int totalMs = 500]) async {
  const step = 50;
  for (var elapsed = 0; elapsed < totalMs; elapsed += step) {
    await tester.pump(const Duration(milliseconds: step));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    GoogleFonts.config.allowRuntimeFetching = false;
  });

  testWidgets('Step-by-step login and signup check email, animate reveal, focus password, and reset on edit', (tester) async {
    final checkCompleter = Completer<bool?>();
    final auth = FakeAuthProvider();
    auth.onCheckEmail = (email) {
      if (email == 'loading@example.com') return checkCompleter.future;
      if (email == 'existing@example.com') return Future.value(true);
      if (email == 'missing@example.com') return Future.value(false);
      if (email == 'offline@example.com') {
        auth.failWith('Unable to reach server. Check your connection.');
        return Future.value(null);
      }
      return Future.value(false);
    };

    await tester.pumpWidget(_wrapScreen(auth: auth));
    await _pumpFrames(tester, 650);

    // Initially only email field and Continue button are shown
    expect(find.byKey(const Key('field_email')), findsOneWidget);
    expect(find.byKey(const Key('field_password')), findsNothing);
    expect(find.text('Continue'), findsOneWidget);
    expect(find.byKey(const Key('google_auth_button')), findsOneWidget);

    // Invalid email format -> inline validation error, no DB check
    await tester.tap(find.byKey(const Key('primary_auth_button')));
    await _pumpFrames(tester, 300);
    expect(find.text('Please enter a valid email address.'), findsOneWidget);
    expect(auth.checkEmailCalls, 0);

    // Network error shows clear message
    await tester.enterText(find.descendant(of: find.byKey(const Key('field_email')), matching: find.byType(TextField)), 'offline@example.com');
    await tester.tap(find.byKey(const Key('primary_auth_button')));
    await _pumpFrames(tester, 300);
    expect(find.text('Unable to reach server. Check your connection.'), findsOneWidget);
    expect(find.byKey(const Key('field_password')), findsNothing);

    // Login: missing email -> "No account found with this email"
    await tester.enterText(find.descendant(of: find.byKey(const Key('field_email')), matching: find.byType(TextField)), 'missing@example.com');
    await tester.tap(find.byKey(const Key('primary_auth_button')));
    await _pumpFrames(tester, 300);
    expect(find.text('No account found with this email'), findsOneWidget);
    expect(find.byKey(const Key('field_password')), findsNothing);

    // Loading indicator shown while checking email
    await tester.enterText(find.descendant(of: find.byKey(const Key('field_email')), matching: find.byType(TextField)), 'loading@example.com');
    await tester.tap(find.byKey(const Key('primary_auth_button')));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    checkCompleter.complete(true);
    await _pumpFrames(tester, 400);

    // Password revealed, focused, button changed to "Login"
    expect(find.byKey(const Key('field_password')), findsOneWidget);
    expect(find.text('Login'), findsOneWidget);
    final passField = tester.widget<TextField>(find.descendant(of: find.byKey(const Key('field_password')), matching: find.byType(TextField)));
    expect(passField.focusNode?.hasFocus, isTrue);

    // Editing email hides and clears password and reverts button to Continue
    await tester.enterText(find.descendant(of: find.byKey(const Key('field_password')), matching: find.byType(TextField)), 'Secret123!');
    await tester.enterText(find.descendant(of: find.byKey(const Key('field_email')), matching: find.byType(TextField)), 'changed@example.com');
    await _pumpFrames(tester, 400);
    expect(find.byKey(const Key('field_password')), findsNothing);
    expect(find.text('Continue'), findsOneWidget);

    // Switch to Sign Up (Google button hidden, shows Email + Password initially)
    await tester.ensureVisible(find.byKey(const Key('switch_auth_mode_button')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('switch_auth_mode_button')));
    await _pumpFrames(tester, 450);
    expect(find.text('Create account'), findsOneWidget);
    expect(find.byKey(const Key('google_auth_button')), findsNothing);
    expect(find.byKey(const Key('field_email')), findsOneWidget);
    expect(find.byKey(const Key('field_password')), findsOneWidget);
    expect(find.byKey(const Key('field_confirm_password')), findsNothing);
    expect(find.byKey(const Key('field_name')), findsNothing);
    expect(find.text('Sign Up'), findsOneWidget);

    // Confirm password appears only after BOTH valid email and password are filled
    await tester.enterText(find.descendant(of: find.byKey(const Key('field_email')), matching: find.byType(TextField)), 'chintan@example.com');
    await _pumpFrames(tester, 300);
    expect(find.byKey(const Key('field_confirm_password')), findsNothing);

    await tester.enterText(find.descendant(of: find.byKey(const Key('field_password')), matching: find.byType(TextField)), 'abc');
    await _pumpFrames(tester, 350);
    expect(find.byKey(const Key('field_confirm_password')), findsOneWidget);

    // Clearing password hides Confirm password again
    await tester.enterText(find.descendant(of: find.byKey(const Key('field_password')), matching: find.byType(TextField)), '');
    await _pumpFrames(tester, 350);
    expect(find.byKey(const Key('field_confirm_password')), findsNothing);

    // Weak password (< 8 chars) validation
    await tester.enterText(find.descendant(of: find.byKey(const Key('field_password')), matching: find.byType(TextField)), 'abc');
    await _pumpFrames(tester, 350);
    await tester.ensureVisible(find.byKey(const Key('primary_auth_button')));
    await tester.tap(find.byKey(const Key('primary_auth_button')));
    await _pumpFrames(tester, 400);
    expect(find.text('Password must be at least 8 characters.'), findsOneWidget);

    // Mismatched confirm validation
    await tester.enterText(find.descendant(of: find.byKey(const Key('field_password')), matching: find.byType(TextField)), 'StrongPass123!');
    await tester.enterText(find.descendant(of: find.byKey(const Key('field_confirm_password')), matching: find.byType(TextField)), 'Mismatch999!');
    await tester.ensureVisible(find.byKey(const Key('primary_auth_button')));
    await tester.tap(find.byKey(const Key('primary_auth_button')));
    await _pumpFrames(tester, 400);
    expect(find.text('Passwords do not match.'), findsOneWidget);
    expect(auth.registerCalls, 0);

    // Signup: existing email -> "This email is already registered"
    await tester.enterText(find.descendant(of: find.byKey(const Key('field_email')), matching: find.byType(TextField)), 'existing@example.com');
    await tester.enterText(find.descendant(of: find.byKey(const Key('field_confirm_password')), matching: find.byType(TextField)), 'StrongPass123!');
    await tester.tap(find.byKey(const Key('primary_auth_button')));
    await _pumpFrames(tester, 300);
    expect(find.text('This email is already registered'), findsOneWidget);
    expect(auth.registerCalls, 0);

    // New email + matching passwords -> submits cleanly
    await tester.enterText(find.descendant(of: find.byKey(const Key('field_email')), matching: find.byType(TextField)), 'chintan@example.com');
    await tester.tap(find.byKey(const Key('primary_auth_button')));
    await tester.pump(const Duration(milliseconds: 50));
    expect(auth.registerCalls, 1);
    expect(auth.lastRegisterArgs, {
      'email': 'chintan@example.com',
      'password': 'StrongPass123!',
      'full_name': '',
    });
    await _pumpFrames(tester, 800);
  });

  testWidgets('Loading and login success: disables inputs, shrinks button, plays success after confirmation', (tester) async {
    final completer = Completer<bool>();
    final holdStates = <bool>[];
    final auth = FakeAuthProvider()
      ..onLogin = (_, _) => completer.future;

    await tester.pumpWidget(_wrapScreen(auth: auth, onHoldNavigation: holdStates.add));
    await tester.pump(const Duration(milliseconds: 650));

    await tester.enterText(find.descendant(of: find.byKey(const Key('field_email')), matching: find.byType(TextField)), 'a@b.com');
    await tester.tap(find.byKey(const Key('primary_auth_button')));
    await _pumpFrames(tester, 350);
    await tester.enterText(find.descendant(of: find.byKey(const Key('field_password')), matching: find.byType(TextField)), 'Secret123!');
    await tester.tap(find.byKey(const Key('primary_auth_button')));
    await tester.pump(const Duration(milliseconds: 250));

    // Loading state: spinner + mascot loading bounce, inputs disabled, double-tap blocked
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    final loadingMascot = tester.widget<JinnlingMascot>(find.byKey(const Key('jinnling_mascot')));
    expect(loadingMascot.mood, JinnlingMascotMood.loading);
    final emailField = tester.widget<TextField>(find.descendant(of: find.byKey(const Key('field_email')), matching: find.byType(TextField)));
    expect(emailField.enabled, isFalse);
    expect(holdStates, [true]);

    // Tapping again while loading does nothing
    await tester.tap(find.byKey(const Key('primary_auth_button')));
    await tester.pump();
    expect(auth.loginCalls, 1);

    // Server confirms success -> ~900ms squash/jump/scale celebration, then releases hold
    completer.complete(true);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    expect(find.byKey(const Key('jinnling_mascot_celebrate')), findsOneWidget);
    expect(holdStates, [true]); // still animating before 900ms
    await tester.pump(const Duration(milliseconds: 600));
    expect(holdStates, [true, false]);
  });

  testWidgets('Sign-up success shows Account created message before releasing navigation', (tester) async {
    final completer = Completer<bool>();
    final holdStates = <bool>[];
    final auth = FakeAuthProvider();
    auth.onCheckEmail = (_) async => false;
    auth.onRegister = (_, _, _) => completer.future;

    await tester.pumpWidget(_wrapScreen(auth: auth, onHoldNavigation: holdStates.add));
    await tester.pump(const Duration(milliseconds: 650));

    await tester.ensureVisible(find.byKey(const Key('switch_auth_mode_button')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('switch_auth_mode_button')));
    await tester.pump();
    await _pumpFrames(tester, 400);

    await tester.enterText(find.descendant(of: find.byKey(const Key('field_email')), matching: find.byType(TextField)), 'a@b.com');
    await tester.enterText(find.descendant(of: find.byKey(const Key('field_password')), matching: find.byType(TextField)), 'Secret123!');
    await _pumpFrames(tester, 350);
    await tester.enterText(find.descendant(of: find.byKey(const Key('field_confirm_password')), matching: find.byType(TextField)), 'Secret123!');
    await tester.ensureVisible(find.byKey(const Key('primary_auth_button')));
    await tester.tap(find.byKey(const Key('primary_auth_button')));
    await tester.pump();

    completer.complete(true);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('Account created'), findsOneWidget);

    await tester.pump(const Duration(milliseconds: 500));
    expect(holdStates, [true, false]);
  });

  testWidgets('Failure expands button back, shows error message, and preserves entered text', (tester) async {
    final auth = FakeAuthProvider()
      ..onLogin = (_, _) async => false;

    await tester.pumpWidget(_wrapScreen(auth: auth));
    await tester.pump(const Duration(milliseconds: 650));

    await tester.enterText(find.descendant(of: find.byKey(const Key('field_email')), matching: find.byType(TextField)), 'user@test.com');
    await tester.tap(find.byKey(const Key('primary_auth_button')));
    await _pumpFrames(tester, 350);
    await tester.enterText(find.descendant(of: find.byKey(const Key('field_password')), matching: find.byType(TextField)), 'WrongPass!');
    await tester.tap(find.byKey(const Key('primary_auth_button')));
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('Invalid email or password'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('user@test.com'), findsOneWidget);

    // Show/hide password toggle works and preserves typed password
    await tester.tap(find.byKey(const Key('toggle_password_visibility')));
    await tester.pump();
    final passField = tester.widget<TextField>(find.descendant(of: find.byKey(const Key('field_password')), matching: find.byType(TextField)));
    expect(passField.obscureText, isFalse);
  });

  testWidgets('Supports both Light and Dark themes, small phone, large text, and reduce motion', (tester) async {
    final auth = FakeAuthProvider();

    // Light theme + small phone + large text + reduce motion
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      _wrapScreen(
        auth: auth,
        themeMode: ThemeMode.light,
        disableAnimations: true,
        textScale: 1.8,
      ),
    );
    await tester.pumpAndSettle();

    final lightScaffold = tester.widget<Scaffold>(find.byType(Scaffold));
    expect(lightScaffold.backgroundColor, AppPalette.light.background);
    final lightBtn = tester.widget<Material>(
      find.ancestor(of: find.byKey(const Key('primary_auth_button')), matching: find.byType(Material)).first,
    );
    expect(lightBtn.color, AppPalette.light.buttonBg);

    // Dark theme
    await tester.pumpWidget(_wrapScreen(auth: auth, themeMode: ThemeMode.dark));
    await tester.pump(const Duration(milliseconds: 650));

    final darkScaffold = tester.widget<Scaffold>(find.byType(Scaffold));
    expect(darkScaffold.backgroundColor, AppPalette.dark.background);
    final darkBtn = tester.widget<Material>(
      find.ancestor(of: find.byKey(const Key('primary_auth_button')), matching: find.byType(Material)).first,
    );
    expect(darkBtn.color, AppPalette.dark.buttonBg);
  });

  testWidgets('JinnlingMascot responds to focus, typing, password privacy/peek, error and 320x568 keyboard', (tester) async {
    final auth = FakeAuthProvider();

    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(
          size: Size(320, 568),
          viewInsets: EdgeInsets.only(bottom: 220),
        ),
        child: ChangeNotifierProvider<AuthProvider>.value(
          value: auth,
          child: MaterialApp(
            theme: ThemeData.dark().copyWith(extensions: const [AppPalette.dark]),
            home: const LoginScreen(),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 600));

    // Zero layout overflow even at 320x568 with keyboard open, and starts idle.
    expect(tester.takeException(), isNull);
    var mascot = tester.widget<JinnlingMascot>(find.byKey(const Key('jinnling_mascot')));
    expect(mascot.mood, JinnlingMascotMood.idle);

    // Focus email & type -> tracking mood and lookX advances right as text grows.
    await tester.tap(find.descendant(of: find.byKey(const Key('field_email')), matching: find.byType(TextField)));
    await tester.pump();
    mascot = tester.widget<JinnlingMascot>(find.byKey(const Key('jinnling_mascot')));
    expect(mascot.mood, JinnlingMascotMood.tracking);
    final initialLookX = mascot.lookX;

    await tester.enterText(find.descendant(of: find.byKey(const Key('field_email')), matching: find.byType(TextField)), 'developer@jinnling.ai');
    await tester.pump();
    mascot = tester.widget<JinnlingMascot>(find.byKey(const Key('jinnling_mascot')));
    expect(mascot.lookX, greaterThan(initialLookX));

    // Continue reveals & focuses password (obscured) -> privacy mood.
    await tester.ensureVisible(find.byKey(const Key('primary_auth_button')));
    await tester.tap(find.byKey(const Key('primary_auth_button')));
    await _pumpFrames(tester, 350);
    await tester.ensureVisible(find.byKey(const Key('field_password')));
    await tester.tap(find.descendant(of: find.byKey(const Key('field_password')), matching: find.byType(TextField)));
    await tester.pump();
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 300));
    await tester.pump();
    mascot = tester.widget<JinnlingMascot>(find.byKey(const Key('jinnling_mascot')));
    expect(mascot.mood, JinnlingMascotMood.privacy);

    // Show password ON -> peeking mood.
    await tester.ensureVisible(find.byKey(const Key('toggle_password_visibility')));
    await tester.tap(find.byKey(const Key('toggle_password_visibility')));
    await tester.pump();
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 300));
    await tester.pump();
    mascot = tester.widget<JinnlingMascot>(find.byKey(const Key('jinnling_mascot')));
    expect(mascot.mood, JinnlingMascotMood.peeking);

    // Validation error -> errorSignal increments cleanly (scroll back up to inspect header mascot).
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -240));
    await tester.pump();
    await tester.ensureVisible(find.byKey(const Key('primary_auth_button')));
    await tester.tap(find.byKey(const Key('primary_auth_button')));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 300));
    await tester.pump(const Duration(milliseconds: 50));
    mascot = tester.widget<JinnlingMascot>(find.byKey(const Key('jinnling_mascot')));
    expect(mascot.errorSignal, greaterThan(0));
  });

  testWidgets('SplashScreen animates cleanly in Light/Dark and respects disableAnimations', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.light().copyWith(extensions: const [AppPalette.light]),
        home: const SplashScreen(),
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 450));
    expect(find.bySemanticsLabel('Jinnling'), findsOneWidget);
    expect(find.byType(JinnlingMascot), findsOneWidget);
    expect(find.text('Your calm AI coding workspace'), findsOneWidget);

    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: MaterialApp(
          theme: ThemeData.dark().copyWith(extensions: const [AppPalette.dark]),
          home: const SplashScreen(),
        ),
      ),
    );
    await tester.pump();
    expect(find.bySemanticsLabel('Jinnling'), findsOneWidget);
  });

  testWidgets('Mobile alignment holds at 320, 360, 390, 430 dp with keyboard open and 1.3x text scale', (tester) async {
    const widths = <double>[320, 360, 390, 430];

    for (final width in widths) {
      final height = width <= 360 ? 640.0 : 844.0;
      for (final keyboardOpen in <bool>[false, true]) {
        tester.view.physicalSize = Size(width, height);
        tester.view.devicePixelRatio = 1.0;

        final auth = FakeAuthProvider();
        await tester.pumpWidget(
          MediaQuery(
            data: MediaQueryData(
              size: Size(width, height),
              viewInsets: EdgeInsets.only(bottom: keyboardOpen ? 260 : 0),
              textScaler: const TextScaler.linear(1.3),
              disableAnimations: true,
            ),
            child: ChangeNotifierProvider<AuthProvider>.value(
              value: auth,
              child: MaterialApp(
                theme: ThemeData.dark().copyWith(extensions: const [AppPalette.dark]),
                home: LoginScreen(key: ValueKey('login_${width}_$keyboardOpen')),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final ctx = 'w=$width kb=$keyboardOpen';
        final err = tester.takeException();
        if (err is FlutterError) {
          debugPrint('FULL_ERR($ctx):\n${err.toStringDeep()}');
        }
        expect(err, isNull, reason: 'overflow on $ctx: $err');

        // 1. Header title is centered horizontally on every phone width.
        final titleRect = tester.getRect(find.text('Hello, Sign in!'));
        final emailLabelRect = tester.getRect(find.text('Email'));
        final emailFieldRect = tester.getRect(find.byKey(const Key('field_email')));
        final btnRect = tester.getRect(find.byKey(const Key('primary_auth_button')));
        expect(titleRect.center.dx, closeTo(width / 2, 1.5), reason: 'title center ($ctx)');
        expect(emailLabelRect.left, closeTo(emailFieldRect.left, 0.5), reason: 'label/field left ($ctx)');
        expect(emailFieldRect.center.dx, closeTo(width / 2, 1.5), reason: 'field center ($ctx)');
        expect(btnRect.center.dx, closeTo(width / 2, 1.5), reason: 'button center ($ctx)');
        expect(btnRect.width, lessThanOrEqualTo(260.5), reason: 'button max width ($ctx)');
        expect(emailFieldRect.width, lessThanOrEqualTo(280.5), reason: 'field max width ($ctx)');

        // 2. Switch to Sign Up cleanly with zero overflow at every width & keyboard state.
        if (keyboardOpen) {
          await tester.drag(find.byType(CustomScrollView), const Offset(0, -320));
          await tester.pumpAndSettle();
        }
        await tester.ensureVisible(find.byKey(const Key('switch_auth_mode_button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('switch_auth_mode_button')));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: 'signup overflow on $ctx');
        expect(find.text('Create account'), findsOneWidget);

        // 3. Eye icon glyph ends at underline right edge with 48 dp tap target.
        final eyeBtnFinder = find.byKey(const Key('toggle_password_visibility'));
        final eyeBtnRect = tester.getRect(eyeBtnFinder);
        final eyeIconRect = tester.getRect(
          find.descendant(of: eyeBtnFinder, matching: find.byType(Icon)),
        );
        final passFieldRect = tester.getRect(find.byKey(const Key('field_password')));
        expect(eyeBtnRect.width, greaterThanOrEqualTo(48.0), reason: 'eye tap width ($ctx)');
        expect(eyeBtnRect.height, greaterThanOrEqualTo(48.0), reason: 'eye tap height ($ctx)');
        expect(eyeIconRect.right, closeTo(passFieldRect.right, 1.0), reason: 'eye glyph right ($ctx)');
      }
    }

    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}
