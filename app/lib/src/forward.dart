import 'dart:async';
import 'dart:io';

import 'package:dartssh2/dartssh2.dart';

/// Opens a connection to the port on the machine, as Session.forward.
typedef PortDialer = Future<SSHSocket> Function();

/// A port on the phone's loopback that leads to a port on the machine, as
/// `ssh -L 0:host:port`: what a WebView loads a preview from. Each
/// connection to it is a new SSH channel.
class LocalForward {
  LocalForward._(this._server, this._dial) {
    _server.listen(_take);
  }

  /// Listens on a free port of the phone's loopback.
  static Future<LocalForward> start(PortDialer dial) async => LocalForward._(
    await ServerSocket.bind(InternetAddress.loopbackIPv4, 0),
    dial,
  );

  final ServerSocket _server;
  final PortDialer _dial;
  final _open = <Socket>{};
  var _closed = false;

  /// The last connection that could not be made, for the screen to say.
  final errors = StreamController<Object>.broadcast();

  int get port => _server.port;

  /// Where a WebView loads it from.
  Uri get url => Uri.parse('http://127.0.0.1:$port/');

  Future<void> _take(Socket local) async {
    if (_closed) {
      local.destroy();
      return;
    }
    _open.add(local);
    SSHSocket remote;
    try {
      remote = await _dial();
    } catch (e) {
      _open.remove(local);
      local.destroy();
      if (!_closed) errors.add(e);
      return;
    }
    if (_closed || !_open.contains(local)) {
      // Closed while SSH opened the channel: it is not wanted.
      remote.destroy();
      local.destroy();
      return;
    }
    // Each way; when one side ends, the other is closed.
    remote.stream.listen(
      local.add,
      onDone: () => local.close().catchError((_) => null),
      onError: (_) => local.destroy(),
      cancelOnError: true,
    );
    local.listen(
      remote.sink.add,
      onDone: () => remote.sink.close(),
      onError: (_) => remote.close(),
      cancelOnError: true,
    );
    unawaited(
      local.done.whenComplete(() => _open.remove(local)).catchError((_) {
        _open.remove(local);
      }),
    );
  }

  /// Stops listening, and ends the connections open.
  Future<void> close() async {
    if (_closed) return;
    // First, before any wait: a channel that opens or fails meanwhile is
    // then let go, not added to what is closed.
    _closed = true;
    await _server.close();
    for (final s in _open.toList()) {
      s.destroy();
    }
    await errors.close();
  }
}
