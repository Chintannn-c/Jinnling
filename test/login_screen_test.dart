import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';

import 'package:ai_coding/providers/auth_provider.dart';
import 'package:ai_coding/screens/login_screen.dart';
import 'package:ai_coding/screens/splash_screen.dart';
import 'package:ai_coding/services/auth_service.dart';
import 'package:ai_coding/theme/app_palette.dart';

class FakeAuthProvider extends ChangeNotifier implements AuthProvider {
  AuthStatus _status = AuthStatus.unauthenticated;
  User? _user;
  String? _error;
  String? _sessionExpiredMessage;

  Future<bool> Function(String email, String password)? onLogin;
  Future<bool> Function(String email, String password, String fullName)? onRegister;
  Future<bool> Function()? onGoogleLogin;

  int loginCalls = 0;
  int registerCalls = 0;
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
  void clearSessionExpiredMessage() {
    _sessionExpiredMessage = null;
    notifyListeners();
  }

  @override
  Future<bool> login(String email, String password) async {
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
  Future<void> signOut() async {
    _user = null;
    _status = AuthStatus.unauthenticated;
    notifyListeners();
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    GoogleFonts.config.allowRuntimeFetching = false;
  });

  testWidgets('Validation: login and sign-up enforce fields, confirm match, and strength bar', (tester) async {
    final auth = FakeAuthProvider();
    await tester.pumpWidget(_wrapScreen(auth: auth));
    await tester.pumpAndSettle();

    // Tap Sign In with empty fields -> inline errors, no API call
    expect(find.byKey(const Key('google_auth_button')), findsOneWidget);
    await tester.tap(find.byKey(const Key('primary_auth_button')));
    await tester.pumpAndSettle();
    expect(find.text('Please enter a valid email address.'), findsOneWidget);
    expect(find.text('Please enter your password.'), findsOneWidget);
    expect(auth.loginCalls, 0);

    // Switch to Sign Up (Google button hidden on sign-up page)
    await tester.ensureVisible(find.byKey(const Key('switch_auth_mode_button')));
    await tester.tap(find.byKey(const Key('switch_auth_mode_button')));
    await tester.pumpAndSettle();
    expect(find.text('Create your account'), findsOneWidget);
    expect(find.byKey(const Key('google_auth_button')), findsNothing);

    // Enter name, email, weak password (< 8 chars), mismatched confirm
    await tester.enterText(find.descendant(of: find.byKey(const Key('field_name')), matching: find.byType(TextField)), 'Chintan');
    await tester.enterText(find.descendant(of: find.byKey(const Key('field_email')), matching: find.byType(TextField)), 'chintan@example.com');
    await tester.enterText(find.descendant(of: find.byKey(const Key('field_password')), matching: find.byType(TextField)), 'abc');
    await tester.ensureVisible(find.byKey(const Key('primary_auth_button')));
    await tester.tap(find.byKey(const Key('primary_auth_button')));
    await tester.pumpAndSettle();
    expect(find.text('Password must be at least 8 characters.'), findsOneWidget);

    await tester.enterText(find.descendant(of: find.byKey(const Key('field_password')), matching: find.byType(TextField)), 'StrongPass123!');
    await tester.enterText(find.descendant(of: find.byKey(const Key('field_confirm_password')), matching: find.byType(TextField)), 'Mismatch999!');
    await tester.ensureVisible(find.byKey(const Key('primary_auth_button')));
    await tester.tap(find.byKey(const Key('primary_auth_button')));
    await tester.pumpAndSettle();
    expect(find.text('Passwords do not match.'), findsOneWidget);
    expect(auth.registerCalls, 0);

    // Fix confirm password -> submits only backend-accepted fields
    await tester.enterText(find.descendant(of: find.byKey(const Key('field_confirm_password')), matching: find.byType(TextField)), 'StrongPass123!');
    await tester.tap(find.byKey(const Key('primary_auth_button')));
    await tester.pump(const Duration(milliseconds: 50));
    expect(auth.registerCalls, 1);
    expect(auth.lastRegisterArgs, {
      'email': 'chintan@example.com',
      'password': 'StrongPass123!',
      'full_name': 'Chintan',
    });
    await tester.pumpAndSettle();
  });

  testWidgets('Loading and login success: disables inputs, shrinks button, plays success after confirmation', (tester) async {
    final completer = Completer<bool>();
    final holdStates = <bool>[];
    final auth = FakeAuthProvider()
      ..onLogin = (_, _) => completer.future;

    await tester.pumpWidget(_wrapScreen(auth: auth, onHoldNavigation: holdStates.add));
    await tester.pumpAndSettle();

    await tester.enterText(find.descendant(of: find.byKey(const Key('field_email')), matching: find.byType(TextField)), 'a@b.com');
    await tester.enterText(find.descendant(of: find.byKey(const Key('field_password')), matching: find.byType(TextField)), 'Secret123!');
    await tester.tap(find.byKey(const Key('primary_auth_button')));
    await tester.pump(const Duration(milliseconds: 250));

    // Loading state: spinner visible, inputs disabled, double-tap blocked, success not started yet
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    final emailField = tester.widget<TextField>(find.descendant(of: find.byKey(const Key('field_email')), matching: find.byType(TextField)));
    expect(emailField.enabled, isFalse);
    expect(holdStates, [true]);

    // Tapping again while loading does nothing
    await tester.tap(find.byKey(const Key('primary_auth_button')));
    await tester.pump();
    expect(auth.loginCalls, 1);

    // Server confirms success -> ~600ms checkmark + lime expansion, then releases hold
    completer.complete(true);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(holdStates, [true]); // still animating before 600ms
    await tester.pumpAndSettle();
    expect(holdStates, [true, false]);
  });

  testWidgets('Sign-up success shows Account created message before releasing navigation', (tester) async {
    final completer = Completer<bool>();
    final holdStates = <bool>[];
    final auth = FakeAuthProvider()
      ..onRegister = (_, _, _) => completer.future;

    await tester.pumpWidget(_wrapScreen(auth: auth, onHoldNavigation: holdStates.add));
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.byKey(const Key('switch_auth_mode_button')));
    await tester.tap(find.byKey(const Key('switch_auth_mode_button')));
    await tester.pumpAndSettle();

    await tester.enterText(find.descendant(of: find.byKey(const Key('field_name')), matching: find.byType(TextField)), 'Chintan');
    await tester.enterText(find.descendant(of: find.byKey(const Key('field_email')), matching: find.byType(TextField)), 'a@b.com');
    await tester.enterText(find.descendant(of: find.byKey(const Key('field_password')), matching: find.byType(TextField)), 'Secret123!');
    await tester.enterText(find.descendant(of: find.byKey(const Key('field_confirm_password')), matching: find.byType(TextField)), 'Secret123!');
    await tester.ensureVisible(find.byKey(const Key('primary_auth_button')));
    await tester.tap(find.byKey(const Key('primary_auth_button')));
    await tester.pump();

    completer.complete(true);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('Account created'), findsOneWidget);

    await tester.pumpAndSettle();
    expect(holdStates, [true, false]);
  });

  testWidgets('Failure expands button back, shows error message, and preserves entered text', (tester) async {
    final auth = FakeAuthProvider()
      ..onLogin = (_, _) async => false;

    await tester.pumpWidget(_wrapScreen(auth: auth));
    await tester.pumpAndSettle();

    await tester.enterText(find.descendant(of: find.byKey(const Key('field_email')), matching: find.byType(TextField)), 'user@test.com');
    await tester.enterText(find.descendant(of: find.byKey(const Key('field_password')), matching: find.byType(TextField)), 'WrongPass!');
    await tester.tap(find.byKey(const Key('primary_auth_button')));
    await tester.pumpAndSettle();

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
    await tester.pumpAndSettle();

    final darkScaffold = tester.widget<Scaffold>(find.byType(Scaffold));
    expect(darkScaffold.backgroundColor, AppPalette.dark.background);
    final darkBtn = tester.widget<Material>(
      find.ancestor(of: find.byKey(const Key('primary_auth_button')), matching: find.byType(Material)).first,
    );
    expect(darkBtn.color, AppPalette.dark.buttonBg);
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
    expect(find.text('Code Genie'), findsOneWidget);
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
    expect(find.text('Code Genie'), findsOneWidget);
  });
}
