import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/src/firebase_project.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A google-services.json as the Firebase console gives it, with another
/// app before nerdr's.
String googleServices({String package = 'app.nerdr.mobile'}) => jsonEncode({
  'project_info': {
    'project_number': '123456789',
    'project_id': 'my-nerdr',
    'storage_bucket': 'my-nerdr.appspot.com',
  },
  'client': [
    {
      'client_info': {
        'mobilesdk_app_id': '1:123456789:android:other',
        'android_client_info': {'package_name': 'com.example.other'},
      },
      'api_key': [
        {'current_key': 'other-key'},
      ],
    },
    {
      'client_info': {
        'mobilesdk_app_id': '1:123456789:android:abc',
        'android_client_info': {'package_name': package},
      },
      'oauth_client': [],
      'api_key': [
        {'current_key': 'AIza-key'},
      ],
    },
  ],
  'configuration_version': '1',
});

void main() {
  test('takes the project and nerdr\'s Android client', () {
    final p = FirebaseProject.fromGoogleServices(googleServices());
    expect(p.projectId, 'my-nerdr');
    expect(p.messagingSenderId, '123456789');
    expect(p.appId, '1:123456789:android:abc');
    expect(p.apiKey, 'AIza-key');
    expect(p.options.projectId, 'my-nerdr');
  });

  test('refuses a file without nerdr\'s package, or not JSON', () {
    expect(
      () => FirebaseProject.fromGoogleServices(
        googleServices(package: 'com.example.app'),
      ),
      throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'message',
          contains('app.nerdr.mobile'),
        ),
      ),
    );
    expect(
      () => FirebaseProject.fromGoogleServices('{nope'),
      throwsFormatException,
    );
    expect(
      () => FirebaseProject.fromGoogleServices('{"client": []}'),
      throwsFormatException,
    );
  });

  test('is kept in the preferences, and forgotten', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    expect(FirebaseProject.read(prefs), isNull);
    final p = FirebaseProject.fromGoogleServices(googleServices());
    await FirebaseProject.write(prefs, p);
    expect(FirebaseProject.read(prefs), p);
    await FirebaseProject.write(prefs, null);
    expect(FirebaseProject.read(prefs), isNull);
  });
}
