import 'dart:async';
import 'package:flutter/material.dart';
import '../config/api_config.dart';
import '../services/auth_service.dart';
import '../services/notification_service.dart';
import '../services/websocket_service.dart';

enum AuthStatus { uninitialized, authenticated, unauthenticated, authenticating }

class AuthProvider extends ChangeNotifier {
  final AuthService _authService;
  final VoidCallback? _onStopRealtime;
  AuthStatus _status = AuthStatus.uninitialized;
  User? _user;
  String? _error;
  int _authEpoch = 0;
  bool _isSigningOut = false;

  AuthStatus get status => _status;
  User? get user => _user;
  String? get error => _error;
  bool get isSigningOut => _isSigningOut;

  AuthProvider({
    AuthService? authService,
    VoidCallback? onStopRealtime,
    bool autoInit = true,
  })  : _authService = authService ?? AuthService(),
        _onStopRealtime = onStopRealtime {
    if (autoInit) {
      unawaited(_init());
    }
  }

  Future<void> _init() async {
    final epoch = ++_authEpoch;
    // Retry any pending refresh-token revocation from a prior failed/offline sign-out.
    unawaited(_authService.retryPendingRevocation());
    final restored = await _authService.getSession();
    // Never overwrite a login or sign-out that occurred while restoring the session.
    if (epoch != _authEpoch) return;
    _user = restored;
    _status = restored != null ? AuthStatus.authenticated : AuthStatus.unauthenticated;
    notifyListeners();
  }

  /// Safe hook to retry pending token revocation when the app resumes or network returns.
  Future<void> retryPendingRevocation() => _authService.retryPendingRevocation();

  String formatError(Object e) {
    final msg = e.toString();
    if (msg.startsWith('Exception: ')) return msg.substring('Exception: '.length);
    if (msg.contains('Failed to fetch') ||
        msg.contains('SocketException') ||
        msg.contains('TimeoutException') ||
        msg.contains('ClientException')) {
      return 'Unable to reach server (${ApiConfig.baseUrl}). Check your connection or backend URL.';
    }
    return msg;
  }

  void clearError() {
    if (_error != null) {
      _error = null;
      notifyListeners();
    }
  }

  /// Returns `true` if registered, `false` if not, or `null` on network/server error.
  Future<bool?> checkEmailExists(String email) async {
    _error = null;
    notifyListeners();
    try {
      return await _authService.checkEmailExists(email);
    } catch (e) {
      _error = formatError(e);
      notifyListeners();
      return null;
    }
  }

  Future<bool> _runAuthFlow(Future<User> Function() action) async {
    final epoch = ++_authEpoch;
    _isSigningOut = false;
    _status = AuthStatus.authenticating;
    _error = null;
    notifyListeners();

    try {
      final newUser = await action();
      // A newer sign-out or login superseded this request; never log the user back in.
      if (epoch != _authEpoch) return false;
      _user = newUser;
      _status = AuthStatus.authenticated;
      notifyListeners();
      unawaited(_authService.retryPendingRevocation());
      return true;
    } catch (e) {
      if (epoch != _authEpoch) return false;
      _error = formatError(e);
      _status = AuthStatus.unauthenticated;
      notifyListeners();
      return false;
    }
  }

  Future<bool> login(String email, String password, {String? otpCode}) =>
      _runAuthFlow(() => _authService.login(email, password, otpCode: otpCode));

  Future<bool> register(String email, String password, String fullName) =>
      _runAuthFlow(() => _authService.register(email, password, fullName));

  Future<bool> googleLogin() => _runAuthFlow(_authService.loginWithGoogle);

  void setValidationError(String message) {
    _error = message;
    notifyListeners();
  }

  String? _sessionExpiredMessage;
  String? get sessionExpiredMessage => _sessionExpiredMessage;

  void triggerSessionExpiry() {
    _sessionExpiredMessage = 'Session expired, please login again';
    signOut();
  }

  void clearSessionExpiredMessage() {
    _sessionExpiredMessage = null;
    notifyListeners();
  }

  /// Instant sign-out: captures current tokens, stops active sockets/streams,
  /// clears local state synchronously, kicks off local storage wipe and 5s
  /// background server revocation, and ignores repeated taps.
  Future<bool> signOut() async {
    if (_isSigningOut) return false;

    _isSigningOut = true;
    final epoch = ++_authEpoch;
    final capturedAccessToken = _user?.token;
    final capturedRefreshToken = _user?.refreshToken;

    // Stop active realtime sockets/streams synchronously before changing route.
    _stopRealtime();

    // Update UI state immediately so navigation to Login happens with zero wait.
    _user = null;
    _error = null;
    _status = AuthStatus.unauthenticated;
    notifyListeners();

    // Clear local storage only if no newer login superseded this sign-out.
    unawaited(_finishLocalClear(epoch));
    // Revoke captured tokens in the background (5s timeout, never throws or touches auth state).
    unawaited(
      _authService.signOutOnServerInBackground(
        accessToken: capturedAccessToken,
        refreshToken: capturedRefreshToken,
      ),
    );
    return true;
  }

  void _stopRealtime() {
    if (_onStopRealtime != null) {
      _onStopRealtime();
      return;
    }
    try {
      NotificationService().disconnect();
    } catch (_) {}
    try {
      WebSocketService().disconnect();
    } catch (_) {}
  }

  Future<void> _finishLocalClear(int epoch) async {
    try {
      if (epoch == _authEpoch) {
        await _authService.clearLocalSession();
      }
    } catch (_) {
    } finally {
      if (epoch == _authEpoch) {
        _isSigningOut = false;
      }
    }
  }

  Future<bool> deleteAccount() async {
    final epoch = ++_authEpoch;
    try {
      await _authService.deleteAccount();
      if (epoch != _authEpoch) return false;
      _stopRealtime();
      _user = null;
      _error = null;
      _status = AuthStatus.unauthenticated;
      notifyListeners();
      return true;
    } catch (e) {
      if (epoch != _authEpoch) return false;
      _error = formatError(e);
      notifyListeners();
      return false;
    }
  }

  @override
  void dispose() {
    _authService.dispose();
    super.dispose();
  }
}
