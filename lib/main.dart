import 'package:flutter/foundation.dart' show kReleaseMode;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:firebase_core/firebase_core.dart';
import 'screens/chat_screen.dart';
import 'screens/login_screen.dart';
import 'screens/splash_screen.dart';
import 'providers/chat_provider.dart';
import 'providers/theme_provider.dart';
import 'providers/auth_provider.dart';
import 'providers/orchestration_provider.dart';
import 'providers/settings_provider.dart';
import 'providers/session_provider.dart';

import 'services/notification_service.dart';
import 'providers/notification_provider.dart';
import 'providers/planning_provider.dart';
import 'theme/app_palette.dart';
import 'widgets/floating_mascot.dart';
import 'firebase_options.dart';

const bool kShowPerfOverlay =
    !kReleaseMode && bool.fromEnvironment('PERF_OVERLAY', defaultValue: false);

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);

  try {
    debugPrint('🚀 Starting App Initialization...');

    // Initialize Firebase
    await Firebase.initializeApp(
      options: DefaultFirebaseOptions.currentPlatform,
    );

    // Initialize Notification Service (Hive + Local Notifications)
    final notificationService = NotificationService();
    await notificationService.init();

    debugPrint('✅ All services initialized');
  } catch (e) {
    debugPrint('⚠️ Initialization issue (continuing anyway): $e');
  }

  runApp(
    MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => ThemeProvider()),
        ChangeNotifierProvider(create: (_) => SettingsProvider()),
        ChangeNotifierProvider(create: (_) => AuthProvider()),
        ChangeNotifierProxyProvider<AuthProvider, PlanningProvider>(
          create: (_) => PlanningProvider(),
          update: (_, auth, planning) {
            if (auth.status == AuthStatus.unauthenticated) {
              planning!.clearSessionData();
            }
            return planning!;
          },
        ),
        ChangeNotifierProxyProvider<AuthProvider, SessionProvider>(
          create: (_) => SessionProvider(),
          update: (_, auth, sessions) => sessions!..setToken(auth.user?.token),
        ),
        ChangeNotifierProxyProvider<AuthProvider, ChatProvider>(
          create: (_) => ChatProvider(),
          update: (_, auth, chat) => chat!
            ..setUserId(auth.user?.userId, auth.user?.token)
            ..onSessionExpired(() {
              auth.triggerSessionExpiry();
            }),
        ),
        ChangeNotifierProxyProvider<AuthProvider, OrchestrationProvider>(
          create: (_) => OrchestrationProvider(),
          update: (_, auth, orch) {
            orch!.setToken(auth.user?.token);
            if (auth.status != AuthStatus.authenticated) {
              orch.stopPolling();
            }
            return orch;
          },
        ),
        ChangeNotifierProxyProvider<AuthProvider, NotificationProvider>(
          create: (_) => NotificationProvider(),
          update: (_, auth, notifications) {
            if (auth.status == AuthStatus.authenticated && auth.user != null) {
              NotificationService().connect(
                auth.user!.userId,
                auth.user!.token,
              );
              notifications!.updateAuth(
                auth.user!.userId,
                auth.user!.token,
                auth,
              );
            } else if (auth.status == AuthStatus.unauthenticated) {
              NotificationService().disconnect();
              notifications!.clearSessionData();
            }
            return notifications!;
          },
        ),
      ],
      child: const MyApp(),
    ),
  );
}

class MyApp extends StatefulWidget {
  const MyApp({super.key});

  @override
  State<MyApp> createState() => _MyAppState();
}

class _MyAppState extends State<MyApp> {
  bool _splashCompleted = false;
  bool _holdLoginTransition = false;

  @override
  void initState() {
    super.initState();
    _startSplashTimer();
  }

  void _startSplashTimer() {
    Future.delayed(const Duration(milliseconds: 1150), () {
      if (mounted) {
        setState(() {
          _splashCompleted = true;
        });
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final themeProvider = context.watch<ThemeProvider>();
    final authProvider = context.watch<AuthProvider>();

    final reduceMotion = MediaQuery.disableAnimationsOf(context);

    return MaterialApp(
      title: 'Jinnling',
      debugShowCheckedModeBanner: false,
      showPerformanceOverlay: kShowPerfOverlay,
      themeMode: themeProvider.themeMode,
      themeAnimationDuration: const Duration(milliseconds: 250),
      themeAnimationCurve: Curves.easeOut,
      builder: (context, child) =>
          GlobalPointerTracker(child: child ?? const SizedBox.shrink()),
      theme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.light,
        fontFamily: 'Inter',
        colorScheme: ColorScheme.light(
          primary: AppPalette.light.accent,
          onPrimary: Colors.white,
          secondary: AppPalette.light.accent,
          surface: AppPalette.light.surface,
          onSurface: AppPalette.light.text,
          outline: AppPalette.light.border,
          error: AppPalette.light.danger,
        ),
        scaffoldBackgroundColor: AppPalette.light.background,
        cardColor: AppPalette.light.surface,
        dividerColor: AppPalette.light.border,
        cardTheme: CardThemeData(
          elevation: 0,
          color: AppPalette.light.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
        ),
        dialogTheme: DialogThemeData(
          elevation: 0,
          backgroundColor: AppPalette.light.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(24),
          ),
        ),
        bottomSheetTheme: BottomSheetThemeData(
          elevation: 0,
          backgroundColor: AppPalette.light.surface,
          shape: const RoundedRectangleBorder(
            borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
          ),
        ),
        snackBarTheme: SnackBarThemeData(
          behavior: SnackBarBehavior.floating,
          backgroundColor: AppPalette.light.text,
          contentTextStyle: const TextStyle(color: Colors.white),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
        extensions: const <ThemeExtension<dynamic>>[AppPalette.light],
      ),
      darkTheme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        fontFamily: 'Inter',
        colorScheme: ColorScheme.dark(
          primary: AppPalette.dark.accent,
          onPrimary: AppPalette.dark.buttonFg,
          secondary: AppPalette.dark.accent,
          surface: AppPalette.dark.surface,
          onSurface: AppPalette.dark.text,
          outline: AppPalette.dark.border,
          error: AppPalette.dark.danger,
        ),
        scaffoldBackgroundColor: AppPalette.dark.background,
        cardColor: AppPalette.dark.surface,
        canvasColor: AppPalette.dark.background,
        dividerColor: AppPalette.dark.border,
        cardTheme: CardThemeData(
          elevation: 0,
          color: AppPalette.dark.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
        ),
        dialogTheme: DialogThemeData(
          elevation: 0,
          backgroundColor: AppPalette.dark.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(24),
          ),
        ),
        bottomSheetTheme: BottomSheetThemeData(
          elevation: 0,
          backgroundColor: AppPalette.dark.surface,
          shape: const RoundedRectangleBorder(
            borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
          ),
        ),
        snackBarTheme: SnackBarThemeData(
          behavior: SnackBarBehavior.floating,
          backgroundColor: AppPalette.dark.userBubble,
          contentTextStyle: TextStyle(color: AppPalette.dark.text),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
        extensions: const <ThemeExtension<dynamic>>[AppPalette.dark],
      ),
      home: AnimatedSwitcher(
        duration: Duration(milliseconds: reduceMotion ? 0 : 280),
        switchInCurve: Curves.easeOutCubic,
        switchOutCurve: Curves.easeInCubic,
        child:
            _splashCompleted && authProvider.status != AuthStatus.uninitialized
            ? _getHome(authProvider)
            : const SplashScreen(key: ValueKey('splash')),
      ),
    );
  }

  Widget _getHome(AuthProvider auth) {
    if (_holdLoginTransition && auth.status != AuthStatus.uninitialized) {
      return LoginScreen(
        key: const ValueKey('login'),
        onHoldNavigation: (hold) {
          if (mounted && _holdLoginTransition != hold) {
            setState(() => _holdLoginTransition = hold);
          }
        },
      );
    }
    switch (auth.status) {
      case AuthStatus.authenticated:
        return const ChatScreen(key: ValueKey('chat'));
      case AuthStatus.authenticating:
      case AuthStatus.unauthenticated:
        return LoginScreen(
          key: const ValueKey('login'),
          onHoldNavigation: (hold) {
            if (mounted && _holdLoginTransition != hold) {
              setState(() => _holdLoginTransition = hold);
            }
          },
        );
      case AuthStatus.uninitialized:
        return const SplashScreen(key: ValueKey('splash_uninit'));
    }
  }
}
