import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jinnling/providers/auth_provider.dart';
import 'package:jinnling/services/auth_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MemoryTokenStore implements TokenStore {
  final Map<String, String> data = {};

  @override
  Future<String?> read({required String key}) async => data[key];

  @override
  Future<void> write({required String key, required String value}) async =>
      data[key] = value;

  @override
  Future<void> delete({required String key}) async => data.remove(key);
}

Future<void> _seedSession(_MemoryTokenStore store, {
  String userId = 'u1',
  String email = 'a@example.com',
  String token = 'tok-a',
  String refreshToken = 'ref-a',
}) async {
  store.data[AuthService.tokenKey] = token;
  store.data[AuthService.refreshTokenKey] = refreshToken;
  SharedPreferences.setMockInitialValues({
    'user_id': userId,
    'email': email,
    'full_name': 'Alice',
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('signOut is instant, stops realtime, clears storage, and revokes captured tokens', () async {
    final store = _MemoryTokenStore();
    await _seedSession(store);
    final logoutCompleter = Completer<http.Response>();
    final seenRequests = <http.Request>[];
    var realtimeStops = 0;

    final client = MockClient((req) async {
      seenRequests.add(req);
      return logoutCompleter.future;
    });
    final service = AuthService(
      client: client,
      tokenStore: store,
      skipPlatformSignOut: true,
    );
    final auth = AuthProvider(
      authService: service,
      onStopRealtime: () => realtimeStops++,
      autoInit: false,
    );
    await auth.retryPendingRevocation();

    // Hydrate authenticated state via login
    final loginClient = MockClient((req) async {
      if (req.url.path.endsWith('/login')) {
        return http.Response(
          jsonEncode({
            'user_id': 'u1',
            'email': 'a@example.com',
            'full_name': 'Alice',
            'access_token': 'tok-a',
            'refresh_token': 'ref-a',
          }),
          200,
        );
      }
      seenRequests.add(req);
      return logoutCompleter.future;
    });
    final svc2 = AuthService(
      client: loginClient,
      tokenStore: store,
      skipPlatformSignOut: true,
    );
    final provider = AuthProvider(
      authService: svc2,
      onStopRealtime: () => realtimeStops++,
      autoInit: false,
    );
    expect(await provider.login('a@example.com', 'pw'), isTrue);
    expect(provider.status, AuthStatus.authenticated);

    // Sign out must return immediately before logoutCompleter completes
    final ok = await provider.signOut();
    expect(ok, isTrue);
    // Repeated tap is ignored
    expect(await provider.signOut(), isFalse);
    expect(provider.status, AuthStatus.unauthenticated);
    expect(provider.user, isNull);
    expect(realtimeStops, 1);

    // Local tokens & cached user data are cleared while server call is still hanging
    await Future<void>.delayed(Duration.zero);
    expect(store.data[AuthService.tokenKey], isNull);
    expect(store.data[AuthService.refreshTokenKey], isNull);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('user_id'), isNull);
    expect(prefs.getString('email'), isNull);

    // Captured tokens were sent to /logout
    expect(seenRequests.length, 1);
    expect(seenRequests.single.headers['Authorization'], 'Bearer tok-a');
    expect(jsonDecode(seenRequests.single.body), {'refresh_token': 'ref-a'});

    // Complete server response: no pending revocation left behind
    logoutCompleter.complete(http.Response('{"status":"success"}', 200));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(store.data[AuthService.pendingRevocationKey], isNull);
    provider.dispose();
    auth.dispose();
  });

  test('timeout stores only refresh token as pending revocation, never restores session, and retries cleanly', () async {
    final store = _MemoryTokenStore();
    await _seedSession(store);
    var shouldTimeout = true;
    var logoutCalls = 0;

    final client = MockClient((req) async {
      if (req.url.path.endsWith('/login')) {
        return http.Response(
          jsonEncode({
            'user_id': 'u1',
            'email': 'a@example.com',
            'access_token': 'tok-a',
            'refresh_token': 'ref-a',
          }),
          200,
        );
      }
      logoutCalls++;
      if (shouldTimeout) {
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
      return http.Response('{"status":"success","already_invalid":true}', 200);
    });

    final service = AuthService(
      client: client,
      tokenStore: store,
      logoutTimeout: const Duration(milliseconds: 30),
      skipPlatformSignOut: true,
    );
    final provider = AuthProvider(authService: service, onStopRealtime: () {}, autoInit: false);
    expect(await provider.login('a@example.com', 'pw'), isTrue);

    expect(await provider.signOut(), isTrue);
    expect(provider.status, AuthStatus.unauthenticated);
    await Future<void>.delayed(const Duration(milliseconds: 80));

    // Only refresh token kept for revocation retry; access token deleted
    expect(store.data[AuthService.tokenKey], isNull);
    expect(store.data[AuthService.refreshTokenKey], isNull);
    expect(store.data[AuthService.pendingRevocationKey], 'ref-a');
    // Must NEVER restore session from pending revocation token
    expect(await service.getSession(), isNull);

    // Retry when server is back up deletes the pending token
    shouldTimeout = false;
    await provider.retryPendingRevocation();
    expect(logoutCalls, 2);
    expect(store.data[AuthService.pendingRevocationKey], isNull);
    provider.dispose();
  });

  test('offline signOut keeps pending refresh token and clears it on 401 already invalid', () async {
    final store = _MemoryTokenStore();
    await _seedSession(store);
    var online = false;

    final client = MockClient((req) async {
      if (req.url.path.endsWith('/login')) {
        return http.Response(
          jsonEncode({
            'user_id': 'u1',
            'email': 'a@example.com',
            'access_token': 'tok-a',
            'refresh_token': 'ref-a',
          }),
          200,
        );
      }
      if (!online) throw const SocketException('No internet');
      return http.Response('{"detail":"Invalid token"}', 401);
    });

    final service = AuthService(
      client: client,
      tokenStore: store,
      skipPlatformSignOut: true,
    );
    final provider = AuthProvider(authService: service, onStopRealtime: () {}, autoInit: false);
    expect(await provider.login('a@example.com', 'pw'), isTrue);

    expect(await provider.signOut(), isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 30));

    expect(provider.status, AuthStatus.unauthenticated);
    expect(store.data[AuthService.pendingRevocationKey], 'ref-a');
    expect(await service.getSession(), isNull);

    // When network returns and server rejects token as already invalid (401), delete pending key
    online = true;
    await provider.retryPendingRevocation();
    expect(store.data[AuthService.pendingRevocationKey], isNull);
    provider.dispose();
  });

  test('immediate re-login is not affected by late signOut response or failure', () async {
    final store = _MemoryTokenStore();
    SharedPreferences.setMockInitialValues({});
    final userALogout = Completer<http.Response>();
    var loginCount = 0;

    final client = MockClient((req) async {
      if (req.url.path.endsWith('/login')) {
        loginCount++;
        final suffix = loginCount == 1 ? 'a' : 'b';
        return http.Response(
          jsonEncode({
            'user_id': 'u-$suffix',
            'email': '$suffix@example.com',
            'access_token': 'tok-$suffix',
            'refresh_token': 'ref-$suffix',
          }),
          200,
        );
      }
      return userALogout.future;
    });

    final service = AuthService(
      client: client,
      tokenStore: store,
      skipPlatformSignOut: true,
    );
    final provider = AuthProvider(authService: service, onStopRealtime: () {}, autoInit: false);

    expect(await provider.login('a@example.com', 'pw'), isTrue);
    expect(await provider.signOut(), isTrue);
    // Immediately re-login as User B while User A's logout is still in flight
    expect(await provider.login('b@example.com', 'pw'), isTrue);
    expect(provider.status, AuthStatus.authenticated);
    expect(provider.user?.userId, 'u-b');
    expect(store.data[AuthService.tokenKey], 'tok-b');

    // User A's late server logout completes as a 500 failure
    userALogout.complete(http.Response('error', 500));
    await Future<void>.delayed(const Duration(milliseconds: 30));

    // User B remains signed in with intact tokens; only User A's refresh token is queued
    expect(provider.status, AuthStatus.authenticated);
    expect(provider.user?.userId, 'u-b');
    expect(store.data[AuthService.tokenKey], 'tok-b');
    expect(store.data[AuthService.refreshTokenKey], 'ref-b');
    expect(store.data[AuthService.pendingRevocationKey], 'ref-a');
    provider.dispose();
  });

  test('pending login completing after signOut never logs the user back in', () async {
    final store = _MemoryTokenStore();
    SharedPreferences.setMockInitialValues({});
    final loginCompleter = Completer<http.Response>();

    final client = MockClient((req) => loginCompleter.future);
    final service = AuthService(
      client: client,
      tokenStore: store,
      skipPlatformSignOut: true,
    );
    final provider = AuthProvider(authService: service, onStopRealtime: () {}, autoInit: false);

    final pendingLogin = provider.login('a@example.com', 'pw');
    // Sign out before login completes
    await provider.signOut();
    loginCompleter.complete(
      http.Response(
        jsonEncode({
          'user_id': 'u-a',
          'email': 'a@example.com',
          'access_token': 'tok-a',
          'refresh_token': 'ref-a',
        }),
        200,
      ),
    );
    expect(await pendingLogin, isFalse);
    expect(provider.status, AuthStatus.unauthenticated);
    expect(provider.user, isNull);
    provider.dispose();
  });
}
