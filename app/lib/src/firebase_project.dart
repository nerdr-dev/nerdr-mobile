import 'dart:convert';

import 'package:firebase_core/firebase_core.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The Android app's package, which a google-services.json must have a
/// client for.
const androidPackage = 'app.nerdr.mobile';

/// A Firebase project of the user's own, in place of the one the app was
/// built with, so that a relay of their own, with that project's key, can
/// notify the phone: a token is of the project the app started Firebase
/// with, and only that project's key sends to it.
class FirebaseProject {
  const FirebaseProject({
    required this.projectId,
    required this.apiKey,
    required this.appId,
    required this.messagingSenderId,
  });

  final String projectId;
  final String apiKey;
  final String appId;
  final String messagingSenderId;

  /// Where the choice is kept, in the preferences, for the handler of
  /// messages in the background to read too.
  static const prefsKey = 'firebase_project';

  /// Takes what the app needs from a google-services.json: the project
  /// and the Android client with [androidPackage].
  static FirebaseProject fromGoogleServices(String text) {
    final Object? j;
    try {
      j = jsonDecode(text);
    } on FormatException {
      throw const FormatException('This is not JSON.');
    }
    if (j is! Map<String, dynamic>) {
      throw const FormatException('This is not a google-services.json.');
    }
    final info = j['project_info'];
    final clients = j['client'];
    if (info is! Map || clients is! List) {
      throw const FormatException('This is not a google-services.json.');
    }
    final client = clients.whereType<Map>().where((c) {
      final ci = c['client_info'];
      return ci is Map &&
          ci['android_client_info'] is Map &&
          ci['android_client_info']['package_name'] == androidPackage;
    }).firstOrNull;
    if (client == null) {
      throw const FormatException(
        'It has no Android app with the package $androidPackage: add one '
        'to the project, and download google-services.json again.',
      );
    }
    final keys = client['api_key'];
    final p = FirebaseProject(
      projectId: '${info['project_id'] ?? ''}',
      messagingSenderId: '${info['project_number'] ?? ''}',
      appId: '${client['client_info']['mobilesdk_app_id'] ?? ''}',
      apiKey: keys is List && keys.isNotEmpty && keys.first is Map
          ? '${keys.first['current_key'] ?? ''}'
          : '',
    );
    if ([
      p.projectId,
      p.messagingSenderId,
      p.appId,
      p.apiKey,
    ].any((v) => v.isEmpty)) {
      throw const FormatException(
        'It lacks the project ID, the project number, the app ID or the '
        'API key.',
      );
    }
    return p;
  }

  factory FirebaseProject.fromJson(Map<String, dynamic> j) => FirebaseProject(
    projectId: j['project_id'] as String,
    apiKey: j['api_key'] as String,
    appId: j['app_id'] as String,
    messagingSenderId: j['sender_id'] as String,
  );

  Map<String, dynamic> toJson() => {
    'project_id': projectId,
    'api_key': apiKey,
    'app_id': appId,
    'sender_id': messagingSenderId,
  };

  FirebaseOptions get options => FirebaseOptions(
    apiKey: apiKey,
    appId: appId,
    messagingSenderId: messagingSenderId,
    projectId: projectId,
  );

  @override
  bool operator ==(Object other) =>
      other is FirebaseProject &&
      other.projectId == projectId &&
      other.apiKey == apiKey &&
      other.appId == appId &&
      other.messagingSenderId == messagingSenderId;

  @override
  int get hashCode => Object.hash(projectId, apiKey, appId, messagingSenderId);

  /// The project kept in prefs; null for the one the app was built with.
  static FirebaseProject? read(SharedPreferences prefs) {
    final s = prefs.getString(prefsKey);
    if (s == null) return null;
    try {
      return FirebaseProject.fromJson(jsonDecode(s) as Map<String, dynamic>);
    } catch (_) {
      return null;
    }
  }

  static Future<void> write(SharedPreferences prefs, FirebaseProject? p) =>
      p == null
      ? prefs.remove(prefsKey)
      : prefs.setString(prefsKey, jsonEncode(p.toJson()));
}

/// Starts Firebase with p, or with the project the app was built with
/// (google-services.json in the build) when p is null. Android does not
/// start it by itself (FirebaseInitProvider is taken out of the
/// manifest), so that the project can be chosen here.
Future<FirebaseApp> startFirebase(FirebaseProject? p) => p == null
    ? Firebase.initializeApp()
    : Firebase.initializeApp(options: p.options);
