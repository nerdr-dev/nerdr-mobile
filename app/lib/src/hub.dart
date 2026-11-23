import 'dart:async';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/foundation.dart';

import 'config.dart';
import 'folder_state.dart';
import 'protocol/client.dart';
import 'session.dart';
import 'transport.dart';

/// Every server's session at once, as the settings list them, and the
/// folders of all of them together. A folder is named by its
/// [FolderState.id], which says its server too.
class Hub extends ChangeNotifier {
  Hub(this.servers, this.dialer, {this.onConnected});

  /// The servers to be connected to, as the settings have them now.
  final List<ServerConfig> Function() servers;

  /// Opens the transport to a server's connector.
  final Dialer Function(ServerConfig server) dialer;

  /// Called on each new connection to a server, as for registering for
  /// push.
  final Future<void> Function(Session s, ProtocolClient c)? onConnected;

  /// The sessions, in the order of the servers.
  final sessions = <Session>[];

  final _notices = StreamController<Notice>.broadcast();
  final _subs = <Session, StreamSubscription<Notice>>{};
  var _started = false;

  /// nerdr's notices, from every server, as they come.
  Stream<Notice> get notices => _notices.stream;

  /// Connects to every server, and keeps the connections.
  void start() {
    _started = true;
    sync();
  }

  /// Takes the servers as the settings have them now: connects to those
  /// added, again to those changed, and leaves those removed.
  void sync() {
    if (!_started) return;
    final want = servers();
    for (final s in [...sessions]) {
      if (!want.any((c) => c.id == s.id)) _drop(s);
    }
    final next = <Session>[];
    for (final c in want) {
      var s = sessions.where((s) => s.id == c.id).firstOrNull;
      if (s == null) {
        s = Session(
          dialer(c),
          server: c,
          onConnected: (client) async => onConnected?.call(s!, client),
        );
        s.addListener(notifyListeners);
        _subs[s] = s.notices.listen(_notices.add);
        s.start();
      } else if (!sameServer(s.server, c)) {
        s
          ..server = c
          ..dial = dialer(c);
        // Its folders were of the server as it was.
        s.folders.clear();
        s.stopped = const [];
        s.starting.clear();
        unawaited(s.restart());
      } else {
        s.server = c; // its name, which needs no new connection
      }
      next.add(s);
    }
    sessions
      ..clear()
      ..addAll(next);
    notifyListeners();
  }

  void _drop(Session s) {
    sessions.remove(s);
    s.removeListener(notifyListeners);
    unawaited(_subs.remove(s)?.cancel());
    s.dispose();
  }

  /// Every folder of every server, by ID.
  Map<String, FolderState> get folders => {
    for (final s in sessions) ...s.folders,
  };

  /// The session the folder with the ID place is of.
  Session? sessionOf(String place) {
    for (final s in sessions) {
      if (s.folders.containsKey(place)) return s;
    }
    return null;
  }

  /// The session of the server with id.
  Session? session(String id) => sessions.where((s) => s.id == id).firstOrNull;

  /// Sends a request of nerdr's API to the nerdr of the folder place.
  Future<dynamic> request(
    String place,
    String op, [
    Map<String, dynamic>? params,
  ]) {
    final s = sessionOf(place);
    if (s == null) return Future.error(ConnectionClosed('Not connected.'));
    return s.request(place, op, params);
  }

  /// Asks for the state of the folder place afresh; true when it came.
  Future<bool> fetch(String place) async =>
      await sessionOf(place)?.fetch(place) ?? false;

  /// Reaches host:port through the connection the folder place is
  /// reached over, for a preview.
  Future<SSHSocket> forward(String place, String host, int port) {
    final s = sessionOf(place);
    if (s == null) return Future.error(ConnectionClosed('Not connected.'));
    return s.forward(host, port);
  }

  /// Whether a port can be previewed for the folder place: only on the
  /// machine the app reaches over SSH, not on one reached through it.
  bool canPreview(String place) {
    final f = folders[place];
    return f != null && f.machine == null;
  }

  /// The folder whose notifications have key, of any server.
  FolderState? byKey(String key) {
    for (final s in sessions) {
      if (s.byKey(key) case final f?) return f;
    }
    return null;
  }

  /// How much needs the user, on every server.
  int get needsYou => sessions.fold(0, (n, s) => n + s.needsYou);

  /// How the connections are, together: the worst of them.
  Link get link {
    if (sessions.isEmpty) return Link.off;
    for (final l in [Link.waiting, Link.connecting, Link.off]) {
      if (sessions.any((s) => s.link == l)) return l;
    }
    return Link.connected;
  }

  /// Why the servers that are not connected are not, one to a line.
  String? get error {
    final why = [
      for (final s in sessions)
        if (s.link != Link.connected && s.error != null)
          '${s.server?.label ?? ''}: ${s.error}',
    ];
    return why.isEmpty ? null : why.join('\n');
  }

  /// Connects again where the connection is down, as when the app comes
  /// back to the foreground.
  void resume() {
    for (final s in sessions) {
      s.resume();
    }
  }

  @override
  void dispose() {
    for (final s in [...sessions]) {
      _drop(s);
    }
    _notices.close();
    super.dispose();
  }
}

/// Whether a and b reach the same connector the same way: they may be
/// named differently.
bool sameServer(ServerConfig? a, ServerConfig? b) {
  if (a == null || b == null) return false;
  return mapEquals(a.toJson()..remove('name'), b.toJson()..remove('name'));
}
