import 'dart:async';
import 'dart:convert';

import 'lines.dart';

/// The version of the protocol this app speaks; 0 while it is a draft.
const protocolVersion = 0;

/// The connector's first line.
class Welcome {
  Welcome(this.protocol, this.connector, this.folders);

  final int protocol;
  final String connector;
  final List<String> folders;

  factory Welcome.fromJson(Map<String, dynamic> j) => Welcome(
    (j['protocol'] as num?)?.toInt() ?? 0,
    j['connector'] as String? ?? '',
    [for (final f in j['folders'] as List? ?? const []) f as String],
  );
}

/// The connector refused a request; [message] is its sentence for people.
class RequestError implements Exception {
  RequestError(this.op, this.message);

  final String op;
  final String message;

  @override
  String toString() => message;
}

/// The connection ended before the answer came.
class ConnectionClosed implements Exception {
  ConnectionClosed([this.why]);

  final String? why;

  @override
  String toString() => why ?? 'the connection to the connector ended';
}

/// An event: a line with an `event` field and no `id`.
class Event {
  Event(this.json);

  final Map<String, dynamic> json;

  String get name => json['event'] as String;
  String? get folder => json['folder'] as String?;

  /// The machine, for an event of a nerdr on another machine than the
  /// connector's.
  String? get machine => switch (json['machine']) {
    final String m when m.isNotEmpty && m != 'local' => m,
    _ => null,
  };
}

/// A client of the app's protocol (docs/protocol.md) over any stream of
/// bytes each way. It reads the welcome, matches answers to requests by
/// their id and hands on the events.
class ProtocolClient {
  ProtocolClient(Stream<List<int>> input, this._output) {
    // map, for a stream of a subtype, as SSH's of Uint8List: transform
    // takes the stream's own type.
    _sub = input
        .map<List<int>>((b) => b)
        .transform(lineSplitter())
        .listen(_line, onError: _fail, onDone: () => _end(null));
    // Whoever asks for the welcome gets its error; it is not unhandled.
    _welcome.future.ignore();
  }

  final StreamSink<List<int>> _output;
  late final StreamSubscription<String> _sub;
  final _welcome = Completer<Welcome>();
  final _events = StreamController<Event>.broadcast(sync: true);
  final _waiting = <int, (String, Completer<dynamic>)>{};
  final _done = Completer<void>();
  var _next = 0;
  Object? _ended;

  /// The connector's welcome.
  Future<Welcome> get welcome => _welcome.future;

  /// The events, as they come.
  Stream<Event> get events => _events.stream;

  /// Completes when the connection ends, for whatever reason.
  Future<void> get done => _done.future;

  bool get isOpen => _ended == null;

  /// Sends op with params and waits for its result. Fails with
  /// [RequestError] when the connector refused it, and [ConnectionClosed]
  /// when the connection ended first.
  Future<dynamic> request(String op, [Map<String, dynamic>? params]) {
    if (_ended != null) return Future.error(ConnectionClosed('$_ended'));
    final id = ++_next;
    final c = Completer<dynamic>();
    _waiting[id] = (op, c);
    final line = jsonEncode({...?params, 'id': id, 'op': op});
    try {
      _output.add(utf8.encode('$line\n'));
    } catch (e) {
      _waiting.remove(id);
      return Future.error(ConnectionClosed('$e'));
    }
    return c.future;
  }

  void _line(String line) {
    if (line.trim().isEmpty) return;
    Object? v;
    try {
      v = jsonDecode(line);
    } on FormatException {
      return;
    }
    if (v is! Map<String, dynamic>) return;
    if (!_welcome.isCompleted) {
      if (v.containsKey('protocol')) {
        _welcome.complete(Welcome.fromJson(v));
      } else if (v['error'] is String) {
        _fail(ConnectionClosed(v['error'] as String));
      }
      return;
    }
    final id = v['id'];
    if (id == null) {
      if (v['event'] is String) _events.add(Event(v));
      return;
    }
    if (id is! int) return;
    final w = _waiting.remove(id);
    if (w == null) return;
    final (op, c) = w;
    if (v['error'] is String) {
      c.completeError(RequestError(op, v['error'] as String));
    } else {
      c.complete(v['result']);
    }
  }

  void _fail(Object e) {
    _end(e);
    _sub.cancel();
  }

  void _end(Object? why) {
    if (_ended != null) return;
    _ended = why ?? ConnectionClosed();
    final err = why is ConnectionClosed
        ? why
        : ConnectionClosed(why?.toString());
    if (!_welcome.isCompleted) _welcome.completeError(err);
    for (final (_, c) in _waiting.values) {
      c.completeError(err);
    }
    _waiting.clear();
    _events.close();
    _done.complete();
  }

  /// Ends the connection.
  Future<void> close() async {
    _end(ConnectionClosed('closed'));
    await _sub.cancel();
    try {
      await _output.close();
    } catch (_) {}
  }
}
