import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';

import 'config.dart';

/// A connection the protocol goes over: bytes each way. Today SSH; later
/// the relay.
abstract class Transport {
  Stream<List<int>> get input;
  StreamSink<List<int>> get output;

  /// What the other side said on its standard error, for when it ends
  /// without a word of the protocol.
  String get errors;

  Future<void> close();
}

/// A transport that can also reach a TCP port on the machine, as
/// `ssh -L`: SSH does, the relay will not.
abstract class Forwarding {
  /// A connection to host:port, as seen from the machine.
  Future<SSHSocket> forward(String host, int port);
}

/// Opens a transport.
typedef Dialer = Future<Transport> Function();

/// The server's host key is not the one remembered for it.
class HostKeyChanged implements Exception {
  HostKeyChanged(this.address, this.was, this.now);

  final String address;
  final HostKey was, now;

  @override
  String toString() =>
      'The host key of $address has changed, so the app will not connect: '
      'it was $was, and is now $now. If you know why, forget the old key '
      'in the settings.';
}

/// The server shows a host key and none is trusted for it yet. The app
/// does not connect until the user has looked at [key] and trusted it:
/// taken unseen, the first key could be that of anyone between the phone
/// and the machine.
class HostKeyUnknown implements Exception {
  HostKeyUnknown(this.address, this.key);

  final String address;
  final HostKey key;

  @override
  String toString() =>
      'The host key of $address is not trusted yet: check it, and trust it '
      'to connect.';
}

/// What to do with the server's host key: [known] is the one trusted for
/// it, and no other is taken. With none, the connection fails with
/// [HostKeyUnknown], which says the key shown.
class HostKeyPolicy {
  HostKeyPolicy({required this.known});

  final HostKey? known;
}

/// Runs config's command over SSH, as [ServerConfig.remote] puts it, and
/// speaks over its standard input and output.
Future<Transport> dialSsh(
  ServerConfig config,
  SshKey key,
  HostKeyPolicy hostKeys, {
  Duration timeout = const Duration(seconds: 15),
}) async {
  Exception? refused;
  final socket = await SSHSocket.connect(
    config.host,
    config.port,
    timeout: timeout,
  );
  final client = SSHClient(
    socket,
    username: config.user,
    identities: [key.pair],
    keepAliveInterval: const Duration(seconds: 15),
    onVerifyHostKey: (type, fingerprint) async {
      final now = HostKey(type, utf8.decode(fingerprint));
      final was = hostKeys.known;
      if (was == now) return true;
      refused = was == null
          ? HostKeyUnknown(config.address, now)
          : HostKeyChanged(config.address, was, now);
      return false;
    },
  );
  try {
    await client.authenticated.timeout(timeout);
    final session = await client.execute(config.remote);
    return _SshTransport(client, session);
  } catch (e) {
    client.close();
    if (refused != null) throw refused!;
    rethrow;
  }
}

class _SshTransport implements Transport, Forwarding {
  _SshTransport(this.client, this.session) {
    session.stderr.listen((b) {
      if (_errors.length < 4096) {
        _errors.write(utf8.decode(b, allowMalformed: true));
      }
    });
    _output = _Sink(session.stdin);
    session.done.whenComplete(client.close);
  }

  final SSHClient client;
  final SSHSession session;
  late final _Sink _output;
  final _errors = StringBuffer();

  @override
  Stream<List<int>> get input => session.stdout;

  @override
  StreamSink<List<int>> get output => _output;

  @override
  String get errors => _errors.toString().trim();

  @override
  Future<SSHSocket> forward(String host, int port) async {
    try {
      return await client.forwardLocal(host, port);
    } on SSHChannelOpenError catch (e) {
      throw ForwardRefused(host, port, '$e');
    }
  }

  @override
  Future<void> close() async {
    session.close();
    client.close();
  }
}

/// The machine's SSH server would not open a connection to a port.
class ForwardRefused implements Exception {
  ForwardRefused(this.host, this.port, this.why);

  final String host;
  final int port;
  final String why;

  @override
  String toString() =>
      'SSH would not reach $host:$port ($why). Is a server there? If the '
      'app\'s key in authorized_keys has no-port-forwarding, or sshd has '
      'AllowTcpForwarding no, previews cannot work.';
}

/// session.stdin takes `Uint8List`; the protocol client gives `List<int>`.
class _Sink implements StreamSink<List<int>> {
  _Sink(this._inner);

  final StreamSink<Uint8List> _inner;

  @override
  void add(List<int> data) =>
      _inner.add(data is Uint8List ? data : Uint8List.fromList(data));

  @override
  void addError(Object error, [StackTrace? stackTrace]) =>
      _inner.addError(error, stackTrace);

  @override
  Future addStream(Stream<List<int>> stream) =>
      _inner.addStream(stream.map(Uint8List.fromList));

  @override
  Future close() => _inner.close();

  @override
  Future get done => _inner.done;
}
