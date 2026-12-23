// Firebase options for project: jinnling-35639
import 'package:firebase_core/firebase_core.dart' show FirebaseOptions;
import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, kIsWeb, TargetPlatform;

/// Default [FirebaseOptions] for use with your Firebase apps.
///
/// Example:
/// ```dart
/// import 'firebase_options.dart';
/// // ...
/// await Firebase.initializeApp(
///   options: DefaultFirebaseOptions.currentPlatform,
/// );
/// ```
class DefaultFirebaseOptions {
  static FirebaseOptions get currentPlatform {
    if (kIsWeb) {
      return web;
    }
    switch (defaultTargetPlatform) {
      case TargetPlatform.android:
        return android;
      case TargetPlatform.iOS:
        throw UnsupportedError(
          'DefaultFirebaseOptions have not been configured for ios - '
          'register an iOS app in Firebase project jinnling-35639 or run FlutterFire CLI.',
        );
      case TargetPlatform.macOS:
        throw UnsupportedError(
          'DefaultFirebaseOptions have not been configured for macos - '
          'you can reconfigure this by running the FlutterFire CLI again.',
        );
      case TargetPlatform.windows:
        throw UnsupportedError(
          'DefaultFirebaseOptions have not been configured for windows - '
          'you can reconfigure this by running the FlutterFire CLI again.',
        );
      case TargetPlatform.linux:
        throw UnsupportedError(
          'DefaultFirebaseOptions have not been configured for linux - '
          'you can reconfigure this by running the FlutterFire CLI again.',
        );
      default:
        throw UnsupportedError(
          'DefaultFirebaseOptions are not supported for this platform.',
        );
    }
  }

  static const FirebaseOptions web = FirebaseOptions(
    apiKey: 'AIzaSyCJVBftWG6pGfQE7ApNp_o8yioD6n0PZaE',
    appId: '1:725571310802:web:cda559d83e38bfe689090b',
    messagingSenderId: '725571310802',
    projectId: 'jinnling-35639',
    authDomain: 'jinnling-35639.firebaseapp.com',
    storageBucket: 'jinnling-35639.firebasestorage.app',
    measurementId: 'G-2BEZZLLSM5',
  );

  static const FirebaseOptions android = FirebaseOptions(
    apiKey: 'AIzaSyDA0nL6oUEuJc5mkg9B6gLmFWEKWVEsGQM',
    appId: '1:725571310802:android:501cc3060508973089090b',
    messagingSenderId: '725571310802',
    projectId: 'jinnling-35639',
    storageBucket: 'jinnling-35639.firebasestorage.app',
  );
}
