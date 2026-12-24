import 'package:flutter/material.dart';
import '../config/api_config.dart';
import '../services/auth_service.dart';

enum AuthStatus { uninitialized, authenticated, unauthenticated, authenticating }

class AuthProvider extends ChangeNotifier {
  final AuthService _authService = AuthService();
  AuthStatus _status = AuthStatus.uninitialized;
  User? _user;
  String? _error;

  AuthStatus get status => _status;
  User? get user => _user;
  String? get error => _error;

  AuthProvider() {
    _init();
  }

  Future<void> _init() async {
    _user = await _authService.getSession();
    if (_user != null) {
      _status = AuthStatus.authenticated;
    } else {
      _status = AuthStatus.unauthenticated;
    }
    notifyListeners();
  }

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

  Future<bool> login(String email, String password, {String? otpCode}) async {
    _status = AuthStatus.authenticating;
    _error = null;
    notifyListeners();

    try {
      _user = await _authService.login(email, password, otpCode: otpCode);
      _status = AuthStatus.authenticated;
      notifyListeners();
      return true;
    } catch (e) {
      _error = formatError(e);
      _status = AuthStatus.unauthenticated;
      notifyListeners();
      return false;
    }
  }

  Future<bool> register(String email, String password, String fullName) async {
    _status = AuthStatus.authenticating;
    _error = null;
    notifyListeners();

    try {
      _user = await _authService.register(email, password, fullName);
      _status = AuthStatus.authenticated;
      notifyListeners();
      return true;
    } catch (e) {
      _error = formatError(e);
      _status = AuthStatus.unauthenticated;
      notifyListeners();
      return false;
    }
  }

  Future<bool> googleLogin() async {
    _status = AuthStatus.authenticating;
    _error = null;
    notifyListeners();

    try {
      _user = await _authService.loginWithGoogle();
      _status = AuthStatus.authenticated;
      notifyListeners();
      return true;
    } catch (e) {
      _error = formatError(e);
      _status = AuthStatus.unauthenticated;
      notifyListeners();
      return false;
    }
  }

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

  Future<void> signOut() async {
    await _authService.signOut();
    _user = null;
    _error = null;
    _status = AuthStatus.unauthenticated;
    notifyListeners();
  }

  Future<bool> deleteAccount() async {
    try {
      await _authService.deleteAccount();
      _user = null;
      _error = null;
      _status = AuthStatus.unauthenticated;
      notifyListeners();
      return true;
    } catch (e) {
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
