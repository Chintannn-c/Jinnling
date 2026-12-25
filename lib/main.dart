import 'package:flutter/foundation.dart' show PlatformDispatcher, kReleaseMode;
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
import 'providers/agent_status_provider.dart';
import 'providers/orchestration_provider.dart';
import 'providers/settings_provider.dart';
import 'providers/session_provider.dart';

import 'services/notification_service.dart';
import 'providers/notification_provider.dart';
import 'providers/planning_provider.dart';
import 'theme/app_palette.dart';
import 'theme/motion.dart';
import 'widgets/floating_mascot.dart';
import 'firebase_options.dart';

const bool kShowPerfOverlay =
    !kReleaseMode && bool.fromEnvironment('PERF_OVERLAY', defaultValue: false);

String _scrubPii(String input) => input
    .replaceAll(RegExp(r'Bearer\s+[A-Za-z0-9\-._~+/]+=*'), 'Bearer [REDACTED]')
    .replaceAll(RegExp(r'[\w.+-]+@[\w-]+\.[\w.-]+'), '[EMAIL]')
    .replaceAll(RegExp(r'(token|password|secret)=[^&\s]+', caseSensitive: false), r'$1=[REDACTED]');

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // ponytail: local PII-scrubbed crash hook; forward inside these handlers when Sentry/Crashlytics is picked.
  FlutterError.onError = (details) {
    debugPrint('Unhandled Flutter error: ${_scrubPii(details.exceptionAsString())}');
    if (!kReleaseMode) FlutterError.dumpErrorToConsole(details);
  };
  PlatformDispatcher.instance.onError = (error, _) {
    debugPrint('Unhandled async error: ${_scrubPii(error.toString())}');
    return true;
  };
  await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);

  try {
    debugPrint('Starting App Initialization...');

    // Initialize Firebase
    await Firebase.initializeApp(
      options: DefaultFirebaseOptions.currentPlatform,
    );

    // Initialize Notification Service (Hive + Local Notifications)
    final notificationService = NotificationService();
    await notificationService.init();

    debugPrint('All services initialized');
  } catch (e) {
    debugPrint('Initialization issue (continuing anyway): $e');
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
        ChangeNotifierProxyProvider<AuthProvider, AgentStatusProvider>(
          create: (_) => AgentStatusProvider(),
          update: (_, auth, agentStatus) =>
              agentStatus!..setToken(auth.user?.token),
        ),
        ChangeNotifierProxyProvider2<AuthProvider, AgentStatusProvider, ChatProvider>(
          create: (_) => ChatProvider(),
          update: (_, auth, agentStatus, chat) {
            chat!
              ..setUserId(auth.user?.userId, auth.user?.token)
              ..onAgentStatusUpdate(agentStatus.applySnapshot)
              ..onStreamCompleted(() => agentStatus.fetchStatus(silent: true))
              ..onSessionExpired(() {
                auth.triggerSessionExpiry();
              });
            final limitReached = agentStatus.status?.isLimitReached ?? false;
            final deepAvailable = agentStatus.status?.deepAvailable ?? true;
            final resetAt = agentStatus.status?.windowLimit?.resetAt ??
                agentStatus.status?.nextRefreshAt;
            final offset = agentStatus.serverClockOffset;
            final opt = agentStatus.selectedModelOption;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (opt != null) {
                chat.syncSelectedModel(
                  provider: opt.provider,
                  model: opt.model,
                );
              }
              chat.syncDeepAvailability(deepAvailable && !limitReached);
              chat.syncLimitState(
                limitReached: limitReached,
                resetAt: resetAt,
                clockOffset: offset,
              );
            });
            return chat;
          },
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

class _MyAppState extends State<MyApp> with WidgetsBindingObserver {
  bool _splashCompleted = false;
  bool _holdLoginTransition = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _startSplashTimer();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // Retry any pending refresh-token revocation when the app returns to foreground.
      context.read<AuthProvider>().retryPendingRevocation();
    }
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

    return MaterialApp(
      title: 'Jinnling',
      debugShowCheckedModeBanner: false,
      showPerformanceOverlay: kShowPerfOverlay,
      scrollBehavior: const AppScrollBehavior(),
      themeMode: themeProvider.themeMode,
      themeAnimationDuration: AppMotion.normal,
      themeAnimationCurve: AppMotion.gentle,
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
        pageTransitionsTheme: AppMotion.pageTransitionsTheme,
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
        pageTransitionsTheme: AppMotion.pageTransitionsTheme,
        extensions: const <ThemeExtension<dynamic>>[AppPalette.dark],
      ),
      home: AnimatedSwitcher(
        duration: AppMotion.duration(context, AppMotion.logout),
        switchInCurve: AppMotion.standard,
        switchOutCurve: AppMotion.exit,
        transitionBuilder: (child, animation) =>
            AppMotion.buildRootSwitchTransition(context, child, animation),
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