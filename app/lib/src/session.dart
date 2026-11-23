import 'dart:async';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/foundation.dart';

import 'folder_state.dart';
import 'protocol/client.dart';
import 'protocol/models.dart';
import 'transport.dart';

enum Link { off, connecting, connected, waiting }

/// What nerdr tells the user in its status bar.
class Notice {
  Notice(this.folder, this.text, this.important);

  final String folder;
  final String text;
  final bool important;
}

/// The connection to the connector, kept open while the app is in use,
/// and what it says of each folder's nerdr.
class Session extends ChangeNotifier {
  Session(this.dial, {this.onConnected, this.retries = _retries});

  /// Opens the transport to the connector.
  Dialer dial;

  /// Called on each new connection, as for registering for push.
  Future<void> Function(ProtocolClient client)? onConnected;

  /// How long to wait before trying again, after the 1st, 2nd... failure.
  final List<Duration> retries;
  static const _retries = [
    Duration(seconds: 1),
    Duration(seconds: 2),
    Duration(seconds: 5),
    Duration(seconds: 10),
    Duration(seconds: 30),
  ];

  Link link = Link.off;

  /// Why the last connection failed or ended.
  String? error;
  Welcome? welcome;

  /// The folders, in the order they came.
  final folders = <String, FolderState>{};

  /// The folders with saved tabs where nerdr does not run, and is not
  /// among [folders]: nerdr can be started there.
  List<StoppedFolder> stopped = const [];

  /// The folders nerdr is being started in.
  final starting = <String>{};

  final _notices = StreamController<Notice>.broadcast();

  /// nerdr's notices, as they come.
  Stream<Notice> get notices => _notices.stream;

  ProtocolClient? _client;
  Transport? _transport;
  Timer? _timer;
  var _failures = 0;
  var _started = false;

  /// State requests in flight, and those to ask again when they are back.
  final _fetching = <String>{};
  final _refetch = <String>{};

  /// Callers waiting for a fetch that starts after they asked, by folder.
  final _waiting = <String, List<Completer<bool>>>{};

  ProtocolClient? get client => _client;

  /// Starts connecting, and keeps the connection until [stop].
  void start() {
    _started = true;
    if (link == Link.off || link == Link.waiting) _connect();
  }

  /// Connects now if the connection is down, as when the app comes back
  /// to the foreground.
  void resume() {
    if (!_started) return;
    if (link == Link.waiting) {
      _failures = 0;
      _connect();
    } else if (link == Link.connected) {
      // The phone may have dropped the connection without a word while
      // the app was away; a request finds out.
      _client?.request('folders').catchError((_) => null);
    }
  }

  /// Closes the connection and stops trying.
  Future<void> stop() async {
    _started = false;
    _timer?.cancel();
    _timer = null;
    final c = _client, t = _transport;
    _client = null;
    _transport = null;
    link = Link.off;
    notifyListeners();
    await c?.close();
    await t?.close();
  }

  /// Closes the connection and opens it again, as after the settings
  /// changed.
  Future<void> restart() async {
    await stop();
    error = null;
    _failures = 0;
    start();
  }

  Future<void> _connect() async {
    _timer?.cancel();
    _timer = null;
    link = Link.connecting;
    notifyListeners();
    Transport? t;
    try {
      t = await dial();
      if (!_started) {
        await t.close();
        return;
      }
      final c = ProtocolClient(t.input, t.output);
      final w = await c.welcome.timeout(const Duration(seconds: 20));
      if (w.protocol != protocolVersion) {
        await c.close();
        throw StateError(
          'The connector speaks version ${w.protocol} of the protocol, and '
          'the app version $protocolVersion.',
        );
      }
      _client = c;
      _transport = t;
      welcome = w;
      link = Link.connected;
      error = null;
      _failures = 0;
      c.events.listen(_event);
      unawaited(c.done.then((_) => _ended(c, t!)));
      for (final f in w.folders) {
        _folder(f);
      }
      notifyListeners();
      await _listFolders(c);
      await listStopped();
      unawaited(onConnected?.call(c).catchError((_) {}));
    } catch (e) {
      final said = t?.errors ?? '';
      await t?.close();
      if (!_started) return;
      error = said.isNotEmpty ? said : '$e';
      _retry();
    }
  }

  void _ended(ProtocolClient c, Transport t) {
    if (_client != c) return;
    _client = null;
    _transport = null;
    final said = t.errors;
    error = said.isNotEmpty ? said : 'The connection ended.';
    unawaited(t.close());
    if (_started) {
      _retry();
    } else {
      link = Link.off;
      notifyListeners();
    }
  }

  void _retry() {
    link = Link.waiting;
    final wait = retries[_failures.clamp(0, retries.length - 1)];
    _failures++;
    _timer = Timer(wait, _connect);
    notifyListeners();
  }

  FolderState _folder(String folder) =>
      folders.putIfAbsent(folder, () => FolderState(folder));

  Future<void> _listFolders(ProtocolClient c) async {
    try {
      final list = await c.request('folders');
      for (final j in list as List? ?? const []) {
        if (j is Map<String, dynamic>) _setFolder(FolderInfo.fromJson(j));
      }
      notifyListeners();
    } catch (_) {}
  }

  void _setFolder(FolderInfo info) {
    final f = _folder(info.folder);
    final wasRunning = f.running;
    f
      ..running = info.running
      ..nerdr = info.nerdr
      ..error = info.error;
    if (info.running && (!wasRunning || f.state == null)) {
      unawaited(fetch(info.folder));
    }
  }

  void _event(Event ev) {
    if (ev.name == 'folder') {
      final info = FolderInfo.fromJson(ev.json);
      _setFolder(info);
      if (info.running) {
        stopped = [
          for (final s in stopped)
            if (s.folder != info.folder) s,
        ];
      }
      notifyListeners();
      return;
    }
    final folder = ev.folder;
    if (folder == null) return;
    final f = _folder(folder);
    if (ev.name == 'notice') {
      _notices.add(
        Notice(
          folder,
          ev.json['text'] as String? ?? '',
          ev.json['important'] as bool? ?? false,
        ),
      );
      return;
    }
    if (_fetching.contains(folder)) {
      // The state on its way may not hold this yet.
      _refetch.add(folder);
    }
    if (!f.apply(ev)) unawaited(fetch(folder));
    notifyListeners();
  }

  /// Asks the connector for the folders nerdr could be started in.
  Future<void> listStopped() async {
    final c = _client;
    if (c == null) return;
    try {
      final list = await c.request('stopped');
      stopped = [
        for (final j in list as List? ?? const [])
          if (j is Map<String, dynamic>) StoppedFolder.fromJson(j),
      ];
    } catch (_) {
      // A connector from before `stopped`, or nerdr list failing: the
      // folders it serves can still be started.
      stopped = const [];
    }
    notifyListeners();
  }

  /// Starts nerdr in folder, on the machine. It is followed from then on:
  /// a folder event says when it is reached.
  Future<void> startNerdr(String folder) async {
    final c = _client;
    if (c == null) throw ConnectionClosed('Not connected.');
    if (!starting.add(folder)) return;
    notifyListeners();
    try {
      await c.request('start', {'folder': folder});
      _folder(folder);
      stopped = [
        for (final s in stopped)
          if (s.folder != folder) s,
      ];
    } finally {
      starting.remove(folder);
      notifyListeners();
    }
  }

  /// Asks for folder's state afresh; true when it came. The state it
  /// gives is one asked for after this call: if a fetch is on its way, it
  /// waits for the one after it.
  Future<bool> fetch(String folder) async {
    final c = _client;
    if (c == null) {
      for (final w in _waiting.remove(folder) ?? const <Completer<bool>>[]) {
        w.complete(false);
      }
      return false;
    }
    if (_fetching.contains(folder)) {
      _refetch.add(folder);
      final w = Completer<bool>();
      (_waiting[folder] ??= []).add(w);
      return w.future;
    }
    _fetching.add(folder);
    // Those who asked before this one began are answered by it.
    final covered = _waiting.remove(folder) ?? const <Completer<bool>>[];
    var ok = false;
    try {
      final s = await c.request('state', {'folder': folder});
      if (s is Map<String, dynamic>) {
        _folder(folder).state = NerdrState.fromJson(s);
        ok = true;
      }
    } catch (_) {
      // The folder event that follows says why.
    } finally {
      _fetching.remove(folder);
      notifyListeners();
    }
    for (final w in covered) {
      w.complete(ok);
    }
    if (_refetch.remove(folder)) await fetch(folder);
    return ok;
  }

  /// Sends a request of nerdr's API to folder's nerdr.
  /// Reaches host:port on the machine through the connection, for a
  /// preview; fails when not connected, or over a transport that cannot.
  Future<SSHSocket> forward(String host, int port) {
    final t = _transport;
    if (t == null) return Future.error(ConnectionClosed('Not connected.'));
    if (t is! Forwarding) {
      return Future.error(
        UnsupportedError('This connection cannot reach ports.'),
      );
    }
    return (t as Forwarding).forward(host, port);
  }

  Future<dynamic> request(
    String folder,
    String op, [
    Map<String, dynamic>? params,
  ]) {
    final c = _client;
    if (c == null) return Future.error(ConnectionClosed('Not connected.'));
    return c.request(op, {...?params, 'folder': folder});
  }

  /// The folder whose notifications have key.
  FolderState? byKey(String key) {
    for (final f in folders.values) {
      if (f.key == key) return f;
    }
    return null;
  }

  /// How much needs the user, in every folder.
  int get needsYou => folders.values.fold(
    0,
    (n, f) => n + f.waiting.length + f.questions.length,
  );

  @override
  void dispose() {
    stop();
    _notices.close();
    super.dispose();
  }
}
