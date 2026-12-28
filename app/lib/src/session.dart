import 'dart:async';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/foundation.dart';

import 'config.dart';
import 'folder_state.dart';
import 'protocol/client.dart';
import 'protocol/models.dart';
import 'transport.dart';

enum Link { off, connecting, connected, waiting }

/// What nerdr tells the user in its status bar.
class Notice {
  Notice(this.folder, this.text, this.important, {this.place = ''});

  final String folder;
  final String text;
  final bool important;

  /// The folder's id, which requests to it are sent with.
  final String place;
}

/// The connection to the connector of one server, kept open while the
/// app is in use, and what it says of each folder's nerdr: those on the
/// machine, and those of the machines it reaches through it.
class Session extends ChangeNotifier {
  Session(this.dial, {this.server, this.onConnected, this.retries = _retries});

  /// Opens the transport to the connector.
  Dialer dial;

  /// The server, as the settings have it; null for a session on its own.
  ServerConfig? server;

  /// The server's ID, in the ID of each of its folders.
  String get id => server?.id ?? '';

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

  /// The host key the server showed when none is trusted for it yet. The
  /// session then waits, without trying again, until the user has trusted
  /// the key and it is started anew.
  HostKeyUnknown? untrusted;
  Welcome? welcome;

  /// The folders, by [FolderState.id], in the order they came.
  final folders = <String, FolderState>{};

  /// The folders with saved tabs where nerdr does not run, and is not
  /// among [folders]: nerdr can be started there.
  List<StoppedFolder> stopped = const [];

  /// The folders nerdr is being started in, by their path.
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
    // Waiting for a host key to be trusted: the user may come back from
    // checking it with the dialog still open, and what it asks about
    // must still be what is trusted.
    if (untrusted != null) return;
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
    // An attempt to connect still on its way is of the server as it was.
    _attempt++;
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
    final stopped = stop();
    // A stop or dispose while this one closes calls the restart off.
    final mine = _attempt;
    await stopped;
    if (_disposed || mine != _attempt) return;
    error = null;
    _failures = 0;
    start();
  }

  /// Counts the attempts to connect; one that is no longer the last, as
  /// after [stop], must not take the session over when it gets through.
  var _attempt = 0;

  Future<void> _connect() async {
    _timer?.cancel();
    _timer = null;
    final attempt = ++_attempt;
    bool stale() => attempt != _attempt || !_started;
    untrusted = null;
    link = Link.connecting;
    notifyListeners();
    Transport? t;
    ProtocolClient? c;
    try {
      t = await dial();
      if (stale()) {
        await t.close();
        return;
      }
      c = ProtocolClient(t.input, t.output);
      final w = await c.welcome.timeout(const Duration(seconds: 20));
      if (stale()) {
        // The transport first: closing the client waits on its output.
        await t.close();
        unawaited(c.close());
        return;
      }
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
      final client = c;
      client.events.listen((e) {
        if (_client == client) _event(e);
      });
      unawaited(client.done.then((_) => _ended(client, t!)));
      for (final f in w.folders) {
        _folder(null, f);
      }
      notifyListeners();
      await _listFolders(client);
      if (_client != client) return;
      await listStopped();
      if (_client != client) return;
      unawaited(onConnected?.call(client).catchError((_) {}));
    } catch (e) {
      final said = t?.errors ?? '';
      if (c == null || _client != c) await t?.close();
      if (stale()) return;
      if (e is HostKeyUnknown) {
        // Trying again would show the same key: it waits for the user.
        untrusted = e;
        error = '$e';
        link = Link.waiting;
        notifyListeners();
        return;
      }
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

  /// The folder here, or the nerdr of machine, as it is known.
  FolderState _folder(String? machine, String folder) {
    final f = folders.putIfAbsent(
      placeId(id, machine, folder),
      () => FolderState(folder, machine: machine, server: id),
    );
    // A machine's folder is known once it was reached.
    if (folder.isNotEmpty) f.folder = folder;
    return f;
  }

  /// The ID of the folder here with the path folder.
  String placeOf(String folder) => placeId(id, null, folder);

  /// Takes the connector's folders as they are on a new connection. A
  /// connector started anew knows nothing of before: a folder it does not
  /// list, as a machine taken out of `[[servers]]` meanwhile, is gone, and
  /// those it does are fetched afresh, for what changed while away.
  ///
  /// A folder event that comes while the list is on its way is newer than
  /// the list, which the connector took before it: it wins.
  Future<void> _listFolders(ProtocolClient c) async {
    final evented = _listing = <String>{};
    try {
      final list = await c.request('folders');
      if (_client != c) return;
      final infos = [
        for (final j in list as List? ?? const [])
          if (j is Map<String, dynamic>) FolderInfo.fromJson(j),
      ];
      final listed = {
        for (final i in infos) placeId(id, i.machine, i.folder),
        for (final f in welcome?.folders ?? const <String>[])
          placeId(id, null, f),
      };
      for (final place in [...folders.keys]) {
        if (!listed.contains(place) && !evented.contains(place)) {
          _forget(place);
        }
      }
      for (final i in infos) {
        if (!evented.contains(placeId(id, i.machine, i.folder))) {
          _setFolder(i, fresh: true);
        }
      }
      notifyListeners();
    } catch (_) {
    } finally {
      if (identical(_listing, evented)) _listing = null;
    }
  }

  /// The folders a folder event came for while `folders` was asked.
  Set<String>? _listing;

  /// Forgets the folder place; those waiting for its state are told it
  /// will not come.
  void _forget(String place) {
    folders.remove(place);
    _refetch.remove(place);
    for (final w in _waiting.remove(place) ?? const <Completer<bool>>[]) {
      w.complete(false);
    }
  }

  void _setFolder(FolderInfo info, {bool fresh = false}) {
    if (info.gone) {
      _forget(placeId(id, info.machine, info.folder));
      return;
    }
    final f = _folder(info.machine, info.folder);
    final wasRunning = f.running;
    f
      ..running = info.running
      ..nerdr = info.nerdr
      ..error = info.error
      ..connectorKey = info.key ?? f.connectorKey;
    if (info.running && (fresh || !wasRunning || f.state == null)) {
      unawaited(fetch(f.id));
    }
  }

  void _event(Event ev) {
    if (ev.name == 'folder') {
      final info = FolderInfo.fromJson(ev.json);
      // The first event of a folder while the list is on its way stands
      // for the list: its state is fetched afresh, as the list's would be.
      final first = _listing?.add(placeId(id, info.machine, info.folder));
      _setFolder(info, fresh: first ?? false);
      if (info.running && info.machine == null) {
        stopped = [
          for (final s in stopped)
            if (s.folder != info.folder) s,
        ];
      }
      notifyListeners();
      return;
    }
    final folder = ev.folder ?? '';
    final machine = ev.machine;
    if (folder.isEmpty && machine == null) return;
    final f = _folder(machine, folder);
    final place = f.id;
    if (ev.name == 'notice') {
      _notices.add(
        Notice(
          folder,
          ev.json['text'] as String? ?? '',
          ev.json['important'] as bool? ?? false,
          place: place,
        ),
      );
      return;
    }
    if (_fetching.contains(place)) {
      // The state on its way may not hold this yet.
      _refetch.add(place);
    }
    if (!f.apply(ev)) unawaited(fetch(place));
    notifyListeners();
  }

  /// Asks the connector for the folders nerdr could be started in.
  Future<void> listStopped() async {
    final c = _client;
    if (c == null) return;
    try {
      final list = await c.request('stopped');
      // An answer of a connection no longer this session's, as of the
      // host before it was changed, is of another machine.
      if (_client != c) return;
      stopped = [
        for (final j in list as List? ?? const [])
          if (j is Map<String, dynamic>) StoppedFolder.fromJson(j),
      ];
    } catch (_) {
      if (_client != c) return;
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
      _folder(null, folder);
      stopped = [
        for (final s in stopped)
          if (s.folder != folder) s,
      ];
    } finally {
      starting.remove(folder);
      notifyListeners();
    }
  }

  /// Asks for the state of the folder with the ID place afresh; true when
  /// it came. The state it gives is one asked for after this call: if a
  /// fetch is on its way, it waits for the one after it.
  Future<bool> fetch(String place) async {
    final c = _client;
    final f = folders[place];
    if (c == null || f == null) {
      for (final w in _waiting.remove(place) ?? const <Completer<bool>>[]) {
        w.complete(false);
      }
      return false;
    }
    if (_fetching.contains(place)) {
      _refetch.add(place);
      final w = Completer<bool>();
      (_waiting[place] ??= []).add(w);
      return w.future;
    }
    _fetching.add(place);
    // Those who asked before this one began are answered by it.
    final covered = _waiting.remove(place) ?? const <Completer<bool>>[];
    var ok = false;
    try {
      final s = await c.request('state', f.params);
      if (s is Map<String, dynamic>) {
        f.state = NerdrState.fromJson(s);
        ok = true;
      }
    } catch (_) {
      // The folder event that follows says why.
    } finally {
      _fetching.remove(place);
      notifyListeners();
    }
    for (final w in covered) {
      w.complete(ok);
    }
    if (_refetch.remove(place)) await fetch(place);
    return ok;
  }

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

  /// Sends a request of nerdr's API to the nerdr of the folder with the
  /// ID place.
  Future<dynamic> request(
    String place,
    String op, [
    Map<String, dynamic>? params,
  ]) {
    final c = _client;
    if (c == null) return Future.error(ConnectionClosed('Not connected.'));
    final f = folders[place];
    if (f == null) {
      return Future.error(RequestError(op, 'There is no such folder.'));
    }
    return c.request(op, {...?params, ...f.params});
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

  var _disposed = false;

  /// A request on its way when the server was removed still ends, after.
  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    stop();
    _disposed = true;
    _notices.close();
    super.dispose();
  }
}
