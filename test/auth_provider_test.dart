import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ai_coding/providers/auth_provider.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const secureStorageChannel = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
  const googleSignInChannel = MethodChannel('plugins.flutter.io/google_sign_in');
  final Map<String, String> secureStore = {};

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    secureStore.clear();

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureStorageChannel, (MethodCall call) async {
      final args = call.arguments as Map<dynamic, dynamic>?;
      final key = args?['key'] as String?;
      switch (call.method) {
        case 'read':
          return key != null ? secureStore[key] : null;
        case 'write':
          if (key != null && args?['value'] != null) {
            secureStore[key] = args!['value'] as String;
          }
          return null;
        case 'delete':
          if (key != null) secureStore.remove(key);
          return null;
        default:
          return null;
      }
    });

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(googleSignInChannel, (MethodCall call) async {
      return null;
    });
  });

  test('AuthProvider formats ClientException cleanly without mangling ClientException', () async {
    final auth = AuthProvider();
    await Future<void>.delayed(Duration.zero);

    expect(auth.formatError(Exception('Invalid email or password')), 'Invalid email or password');

    final clientEx = http.ClientException('Failed to fetch', Uri.parse('https://example.com'));
    final formatted = auth.formatError(clientEx);
    expect(formatted.startsWith('Unable to reach server'), isTrue);
    expect(formatted.contains('ClientFailed'), isFalse);
  });

  test('AuthProvider setValidationError and signOut update state and keep non-auth prefs', () async {
    SharedPreferences.setMockInitialValues({
      'theme_mode': 'dark',
      'user_id': 'u1',
      'email': 'a@b.com',
    });
    final auth = AuthProvider();
    await Future<void>.delayed(Duration.zero);

    auth.setValidationError('Please enter a valid email address.');
    expect(auth.error, 'Please enter a valid email address.');

    await auth.signOut();
    expect(auth.status, AuthStatus.unauthenticated);
    expect(auth.error, isNull);

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('theme_mode'), 'dark');
    expect(prefs.getString('user_id'), isNull);
  });
}
