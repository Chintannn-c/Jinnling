import 'package:flutter/foundation.dart';
import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:firebase_auth/firebase_auth.dart' as fb_auth;
import 'package:google_sign_in/google_sign_in.dart';
import '../config/api_config.dart';

class User {
  final String userId;
  final String email;
  final String? fullName;
  final String? pictureUrl; // ASSET FIX: Profile image URL
  final String token;

  User({
    required this.userId,
    required this.email,
    this.fullName,
    this.pictureUrl,
    required this.token,
  });

  factory User.fromJson(Map<String, dynamic> json) {
    return User(
      userId: json['user_id'],
      email: json['email'],
      fullName: json['full_name'],
      pictureUrl: json['picture_url'], // ASSET FIX: Map from API response
      token: json['access_token'],
    );
  }
}

class AuthService {
  final http.Client _client = http.Client();
  final FlutterSecureStorage _secureStorage = const FlutterSecureStorage();
  
  static final GoogleSignIn _googleSignIn = kIsWeb
      ? GoogleSignIn(
          clientId: '725571310802-jtfme5sq1spjpr3ae28voaffdtihsc67.apps.googleusercontent.com',
          scopes: <String>[
            'email',
            'https://www.googleapis.com/auth/userinfo.profile',
            'openid',
          ],
        )
      : GoogleSignIn(
          // serverClientId MUST be the Web Client ID for backend verification to work on Android
          serverClientId: '725571310802-jtfme5sq1spjpr3ae28voaffdtihsc67.apps.googleusercontent.com',
        );

  AuthService();

  bool _isSigningIn = false;

  void dispose() => _client.close();

  String _extractErrorMessage(http.Response response, String fallback) {
    try {
      final body = jsonDecode(response.body);
      if (body is Map<String, dynamic>) {
        final detail = body['detail'];
        if (detail is String && detail.isNotEmpty) return detail;
        if (detail is List && detail.isNotEmpty && detail.first is Map) {
          final msg = (detail.first as Map)['msg'];
          if (msg is String && msg.isNotEmpty) return msg;
        }
      }
    } catch (_) {}
    return '$fallback (${response.statusCode})';
  }

  Map<String, String> get _authHeaders => {
        'Content-Type': 'application/json',
        'Bypass-Tunnel-Reminder': 'true',
        'ngrok-skip-browser-warning': 'true',
        'X-Platform': kIsWeb
            ? 'Web'
            : (defaultTargetPlatform == TargetPlatform.iOS
                ? 'iOS'
                : (defaultTargetPlatform == TargetPlatform.android ? 'Android' : 'Desktop')),
        'X-Device-Name': kIsWeb
            ? 'Browser'
            : (defaultTargetPlatform == TargetPlatform.macOS
                ? 'macOS Desktop'
                : (defaultTargetPlatform == TargetPlatform.windows
                    ? 'Windows Desktop'
                    : (defaultTargetPlatform == TargetPlatform.linux ? 'Linux Desktop' : 'Native Client'))),
      };

  /// Login with Google via Firebase Auth (works reliably on both Web and Android)
  Future<User> loginWithGoogle() async {
    if (_isSigningIn) {
      throw Exception('Sign-in already in progress');
    }

    _isSigningIn = true;
    final stopwatch = Stopwatch()..start();
    try {
      debugPrint('🚀 [AuthService] Initiating Google Sign-In via Firebase...');
      fb_auth.UserCredential userCredential;

      if (kIsWeb) {
        final provider = fb_auth.GoogleAuthProvider()
          ..addScope('email')
          ..addScope('profile')
          ..setCustomParameters({'prompt': 'select_account'});
        userCredential = await fb_auth.FirebaseAuth.instance.signInWithPopup(provider);
      } else {
        GoogleSignInAccount? googleUser;
        try {
          googleUser = await _googleSignIn.signInSilently().timeout(
            const Duration(seconds: 5),
            onTimeout: () => null,
          );
        } catch (e) {
          debugPrint('📡 [AuthService] Silent sign-in error: $e');
        }
        googleUser ??= await _googleSignIn.signIn();
        if (googleUser == null) {
          throw Exception('Google sign-in cancelled');
        }
        final googleAuth = await googleUser.authentication;
        final credential = fb_auth.GoogleAuthProvider.credential(
          accessToken: googleAuth.accessToken,
          idToken: googleAuth.idToken,
        );
        userCredential = await fb_auth.FirebaseAuth.instance.signInWithCredential(credential);
      }

      final String? idToken = await userCredential.user?.getIdToken(true);
      if (idToken == null || idToken.isEmpty) {
        throw Exception('Failed to get Firebase ID token.');
      }

      debugPrint('📤 [AuthService] Verifying Firebase token with backend...');
      final response = await _client.post(
        Uri.parse('${ApiConfig.baseUrl}${ApiConfig.firebaseLogin}'),
        headers: _authHeaders,
        body: jsonEncode({'id_token': idToken}),
      ).timeout(const Duration(seconds: 15));

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        final user = User.fromJson(data);
        await _saveSession(user);
        debugPrint('✨ [AuthService] Login complete! Total time: ${stopwatch.elapsedMilliseconds}ms');
        return user;
      } else {
        final errorDetail = _extractErrorMessage(response, 'Backend error');
        debugPrint('❌ [AuthService] Backend Auth Error: $errorDetail');
        throw Exception(errorDetail);
      }
    } on fb_auth.FirebaseAuthException catch (e) {
      debugPrint('❌ [AuthService] Firebase Auth Failed (${e.code}): ${e.message}');
      if (e.code == 'popup-closed-by-user' || e.code == 'cancelled-popup-request') {
        throw Exception('Sign-in was cancelled.');
      }
      throw Exception(e.message ?? 'Google sign-in failed (${e.code}).');
    } catch (e) {
      debugPrint('❌ [AuthService] Google Login Failed: $e');
      if (e.toString().contains('cancelled')) {
        throw Exception('Sign-in was cancelled.');
      }
      rethrow;
    } finally {
      _isSigningIn = false;
      stopwatch.stop();
    }
  }

  /// Check whether an email address is already registered.
  Future<bool> checkEmailExists(String email) async {
    final normalizedEmail = email.trim().toLowerCase();
    final response = await _client
        .post(
          Uri.parse('${ApiConfig.baseUrl}${ApiConfig.checkEmail}'),
          headers: _authHeaders,
          body: jsonEncode({'email': normalizedEmail}),
        )
        .timeout(const Duration(seconds: 15));

    if (response.statusCode == 200) {
      final data = jsonDecode(response.body);
      return data is Map<String, dynamic> && data['exists'] == true;
    }
    throw Exception(_extractErrorMessage(response, 'Unable to verify email'));
  }

  /// Login with email and password (and optional 2FA OTP code)
  Future<User> login(String email, String password, {String? otpCode}) async {
    final normalizedEmail = email.trim().toLowerCase();
    final response = await _client
        .post(
          Uri.parse('${ApiConfig.baseUrl}${ApiConfig.login}'),
          headers: _authHeaders,
          body: jsonEncode({
            'email': normalizedEmail,
            'password': password,
            if (otpCode != null && otpCode.trim().isNotEmpty) 'otp_code': otpCode.trim(),
          }),
        )
        .timeout(const Duration(seconds: 15));

    if (response.statusCode == 200) {
      final data = jsonDecode(response.body);
      final user = User.fromJson(data);
      await _saveSession(user);
      return user;
    } else {
      throw Exception(_extractErrorMessage(response, 'Login failed'));
    }
  }

  /// Register new user
  Future<User> register(String email, String password, String fullName) async {
    final normalizedEmail = email.trim().toLowerCase();
    final response = await _client
        .post(
          Uri.parse('${ApiConfig.baseUrl}${ApiConfig.register}'),
          headers: _authHeaders,
          body: jsonEncode({
            'email': normalizedEmail,
            'password': password,
            'full_name': fullName.trim(),
          }),
        )
        .timeout(const Duration(seconds: 15));

    if (response.statusCode == 200) {
      final data = jsonDecode(response.body);
      final user = User.fromJson(data);
      await _saveSession(user);
      return user;
    } else {
      throw Exception(_extractErrorMessage(response, 'Registration failed'));
    }
  }

  /// Save session to secure storage
  Future<void> _saveSession(User user) async {
    // 1. Save sensitive token to encrypted storage
    await _secureStorage.write(key: 'token', value: user.token);
    
    // 2. Save other data to SharedPreferences for fast access
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('user_id', user.userId);
    await prefs.setString('email', user.email);
    if (user.fullName != null) {
      await prefs.setString('full_name', user.fullName!);
    }
    if (user.pictureUrl != null) {
      await prefs.setString('picture_url', user.pictureUrl!);
    }
  }

  /// Get current session
  Future<User?> getSession() async {
    final token = await _secureStorage.read(key: 'token');
    if (token == null) return null;

    final prefs = await SharedPreferences.getInstance();
    return User(
      userId: prefs.getString('user_id') ?? '',
      email: prefs.getString('email') ?? '',
      fullName: prefs.getString('full_name'),
      pictureUrl: prefs.getString('picture_url'),
      token: token,
    );
  }

  /// Revoke session server-side (best-effort) and clear local auth storage
  Future<void> signOut() async {
    final token = await _secureStorage.read(key: 'token');
    if (token != null && token.isNotEmpty) {
      try {
        await _client
            .post(
              Uri.parse('${ApiConfig.baseUrl}${ApiConfig.logout}'),
              headers: {
                ..._authHeaders,
                'Authorization': 'Bearer $token',
              },
            )
            .timeout(const Duration(seconds: 5));
      } catch (e) {
        debugPrint('⚠️ [AuthService] Server logout failed (clearing local session anyway): $e');
      }
    }

    await _clearLocalSession();
  }

  /// Permanently delete the authenticated user's account on the server, then clear local storage.
  Future<void> deleteAccount() async {
    final token = await _secureStorage.read(key: 'token');
    if (token == null || token.isEmpty) {
      throw Exception('Not authenticated');
    }
    final response = await _client
        .delete(
          Uri.parse('${ApiConfig.baseUrl}${ApiConfig.deleteAccount}'),
          headers: {
            ..._authHeaders,
            'Authorization': 'Bearer $token',
          },
        )
        .timeout(const Duration(seconds: 20));
    if (response.statusCode != 200) {
      throw Exception(_extractErrorMessage(response, 'Failed to delete account'));
    }
    await _clearLocalSession();
  }

  Future<void> _clearLocalSession() async {
    await _secureStorage.delete(key: 'token');
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('user_id');
    await prefs.remove('email');
    await prefs.remove('full_name');
    await prefs.remove('picture_url');
    // Also sign out from Google & Firebase to allow switching accounts
    try {
      await _googleSignIn.signOut();
    } catch (_) {}
    try {
      await fb_auth.FirebaseAuth.instance.signOut();
    } catch (_) {}
  }
}
