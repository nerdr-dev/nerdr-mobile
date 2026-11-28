import 'dart:async';
import 'dart:io';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'config.dart';
import 'firebase_project.dart';
import 'protocol/client.dart';

/// The Android channel notifications are shown in, as the relay names it.
const channelId = 'needs_you';

/// Where a tapped notification leads: the folder by its key, and the
/// agent or nerdr's question.
class OpenTarget {
  OpenTarget({required this.folder, this.agentId, this.questionId});

  final String folder;
  final String? agentId;
  final int? questionId;

  static OpenTarget? fromData(Map<String, dynamic> data) {
    final folder = data['folder'];
    if (folder is! String || folder.isEmpty) return null;
    final agent = data['agent_id'] as String?;
    return OpenTarget(
      folder: folder,
      agentId: agent == null || agent.isEmpty ? null : agent,
      questionId: int.tryParse(data['question_id'] as String? ?? ''),
    );
  }
}

/// What iOS needs done natively: taking a notification away by its key,
/// and setting the count. See ios/Runner/AppDelegate.swift.
const _ios = MethodChannel('app.nerdr.mobile/notifications');

final _local = FlutterLocalNotificationsPlugin();

Future<void> _initLocal() async {
  await _local.initialize(
    settings: const InitializationSettings(
      android: AndroidInitializationSettings('@mipmap/ic_launcher'),
      iOS: DarwinInitializationSettings(
        requestAlertPermission: false,
        requestBadgePermission: false,
        requestSoundPermission: false,
      ),
    ),
  );
}

/// Does what a data message asks: retract takes the notification with its
/// key away, and badge sets the count. A notify is shown by the system.
Future<void> handleData(Map<String, dynamic> data) async {
  final type = data['type'];
  final key = data['key'] as String?;
  final badge = int.tryParse(data['badge'] as String? ?? '');
  if (Platform.isAndroid) {
    // FCM shows a notification with a tag under the ID 0. The count on
    // Android goes with the notifications themselves.
    if (type == 'retract' && key != null) {
      await _local.cancel(id: 0, tag: key);
    }
    return;
  }
  if (Platform.isIOS) {
    try {
      if (type == 'retract' && key != null) {
        await _ios.invokeMethod('remove', key);
      }
      if (badge != null) await _ios.invokeMethod('badge', badge);
    } on MissingPluginException {
      // Not in this engine.
    }
  }
}

/// The handler of messages that come while the app is not in front. It
/// runs on its own, without the rest of the app, so it reads which
/// Firebase project to start itself.
@pragma('vm:entry-point')
Future<void> backgroundMessage(RemoteMessage message) async {
  final prefs = await SharedPreferences.getInstance();
  try {
    await startFirebase(
      Platform.isAndroid ? FirebaseProject.read(prefs) : null,
    );
  } on FirebaseException {
    // Firebase runs already in the app, with the project it was started
    // with, and another has been chosen since: that one is used from the
    // next start.
    await Firebase.initializeApp();
  }
  await _initLocal();
  await handleData(message.data);
}

/// Push notifications through Firebase, with the project the user chose
/// in the settings, or else the one the app was built with. Without
/// either (no google-services.json or GoogleService-Info.plist in the
/// build), [available] is false and the rest of the app works without
/// them.
class Push {
  Push(this.settings);

  final Settings settings;

  bool available = false;

  /// Why push is not available.
  String? why;

  String? token;

  /// The project Firebase was started with: the user's own, or null for
  /// the one the app was built with. Another chosen since is used from
  /// the next start of the app.
  FirebaseProject? project;

  /// Whether Firebase started, and with which project ID.
  bool started = false;
  String? projectId;

  /// Called when Firebase gives a new token, to register it.
  void Function()? onToken;

  final _open = StreamController<OpenTarget>.broadcast();

  /// Notifications the user tapped.
  Stream<OpenTarget> get opened => _open.stream;

  OpenTarget? _initial;

  /// The notification the app was started from, once.
  OpenTarget? takeInitial() {
    final t = _initial;
    _initial = null;
    return t;
  }

  Future<void> init() async {
    if (Platform.isIOS) {
      // The first iOS app has no notifications: they need an Apple
      // developer account, APNs and Firebase, and they are not tried yet.
      // See app/README.md.
      why = 'Notifications are not in the iOS app yet.';
      return;
    }
    project = settings.firebaseProject;
    try {
      projectId = (await startFirebase(project)).options.projectId;
      started = true;
    } catch (e) {
      why = project != null
          ? 'Firebase could not be started with the project '
                '${project!.projectId}: $e'
          : 'This build of the app has no Firebase project, so there are no '
                'notifications until you import one of your own below.';
      return;
    }
    available = true;
    try {
      await _initLocal();
      await _local
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >()
          ?.createNotificationChannel(
            const AndroidNotificationChannel(
              channelId,
              'Needs you',
              description: 'An agent asks something or is done, or nerdr asks.',
              importance: Importance.high,
            ),
          );
      final fm = FirebaseMessaging.instance;
      FirebaseMessaging.onBackgroundMessage(backgroundMessage);
      // While the app is open and connected it shows what needs you
      // itself, so a notification is not shown on top of it.
      await fm.setForegroundNotificationPresentationOptions();
      FirebaseMessaging.onMessage.listen((m) => handleData(m.data));
      FirebaseMessaging.onMessageOpenedApp.listen((m) {
        final t = OpenTarget.fromData(m.data);
        if (t != null) _open.add(t);
      });
      final first = await fm.getInitialMessage();
      if (first != null) _initial = OpenTarget.fromData(first.data);
      await fm.requestPermission();
      // The registration token, which the relay sends to. register() and
      // onRegistered give an installation ID for FCM's direct send
      // instead, which the relay does not speak.
      // ignore: deprecated_member_use
      token = await fm.getToken();
      // ignore: deprecated_member_use
      fm.onTokenRefresh.listen((t) {
        token = t;
        onToken?.call();
      });
    } catch (e) {
      available = false;
      why = 'Notifications could not be set up: $e';
    }
  }

  /// Registrations on their way, by server ID, one after another.
  final _pending = <String, Future<void>>{};

  /// The servers this device is being unregistered from: no new
  /// registration is begun with them until [release].
  final _held = <String>{};

  /// Registers the device with the connector of the server with the ID
  /// server, as on each connection, so a new token replaces the old. Each
  /// connector gives the device an ID of its own.
  Future<void> register(String server, ProtocolClient c) {
    final f = (_pending[server] ?? Future<void>.value())
        .catchError((_) {})
        .then((_) => _register(server, c));
    _pending[server] = f;
    f.whenComplete(() {
      if (_pending[server] == f) _pending.remove(server);
    }).ignore();
    return f;
  }

  /// Stops registering with server, and waits for a registration on its
  /// way, so that the device's ID there is known and kept, to unregister
  /// it. [release] lets registrations go on.
  Future<void> hold(String server) async {
    _held.add(server);
    try {
      await _pending[server];
    } catch (_) {}
  }

  void release(String server) => _held.remove(server);

  Future<void> _register(String server, ProtocolClient c) async {
    final t = token;
    if (!available || t == null || _held.contains(server)) return;
    final known = settings.pushDevice(server);
    final res = await c.request('push_register', {
      'platform': Platform.isIOS ? 'ios' : 'android',
      'token': t,
      'name': settings.deviceName,
      'device': ?known,
    });
    if (res is Map && res['device'] is String) {
      // While the bell is muted, every server is: one new to this device
      // turns it on, and so does one that forgot it, as another phone
      // can make it. That is kept before the device's ID, so that a
      // connection lost in between still owes it.
      if (settings.muted && settings.pushOwed(server) == null) {
        await settings.setPushOwed(server, false);
      }
      await settings.setPushDevice(server, res['device'] as String);
      // What the user muted or unmuted while this server was not reached.
      if (settings.pushOwed(server) case final on?) await _pay(server, c, on);
      _registered.add(server);
    }
  }

  final _registered = StreamController<String>.broadcast();

  /// The ID of each server whose connector has just registered this
  /// device.
  Stream<String> get registered => _registered.stream;

  /// The push_set on its way to each server, by server ID: they are sent
  /// one after another, so the connector gets them in the order chosen.
  final _setting = <String, Future<void>>{};

  /// The latest choice for each server, by server ID: only the answer to
  /// that one may take away what is owed to it.
  final _latest = <String, Object>{};

  Future<void> _send(String server, ProtocolClient c, bool on) {
    final f = (_setting[server] ?? Future<void>.value())
        .catchError((_) {})
        .then((_) async {
          final d = settings.pushDevice(server);
          if (d == null) throw StateError('not registered with $server');
          await c.request('push_set', {'device': d, 'on': on});
        });
    _setting[server] = f;
    f.whenComplete(() {
      if (_setting[server] == f) _setting.remove(server);
    }).ignore();
    return f;
  }

  /// Tells server what is owed to it, on, and forgets it once told,
  /// unless another choice was made meanwhile.
  Future<void> _pay(String server, ProtocolClient c, bool on) async {
    final ticket = _latest[server] = Object();
    await _send(server, c, on);
    if (_latest[server] == ticket) await settings.setPushOwed(server, null);
  }

  /// Turns this device's notifications on or off at server's connector,
  /// as the user chose for that server alone: that goes before what the
  /// bell owed it, and one turned on unmutes the bell once it is, as not
  /// everything is muted then. One that fails changes neither.
  Future<void> set(String server, ProtocolClient c, bool on) async {
    if (settings.pushDevice(server) == null) return;
    final ticket = _latest[server] = Object();
    await settings.setPushOwed(server, null);
    await _send(server, c, on);
    // Once the server is on, and the user chose nothing since.
    if (on && settings.muted && _latest[server] == ticket) {
      await settings.setMuted(false);
    }
  }

  /// Mutes this device's notifications on every server, or unmutes them:
  /// the servers given with a client are told now, and the rest, and
  /// those that could not be told, when the app next connects to them.
  /// Gives how many could not be told now.
  Future<int> mute(bool muted, Map<String, ProtocolClient?> servers) async {
    await settings.setMuted(muted);
    var later = 0;
    await Future.wait([
      for (final MapEntry(key: server, value: c) in servers.entries)
        () async {
          _latest[server] = Object();
          await settings.setPushOwed(server, !muted);
          try {
            if (c == null || settings.pushDevice(server) == null) {
              later++;
              return;
            }
            await _pay(server, c, !muted);
          } catch (_) {
            later++;
          }
        }(),
    ]);
    return later;
  }
}
