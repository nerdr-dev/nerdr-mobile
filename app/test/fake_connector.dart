import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:mobile/src/transport.dart';

/// A stand-in for `nerdr-mobile serve`: the test reads what the app sends
/// and says what the connector would.
class FakeConnector implements Transport {
  // Uint8List, as SSH gives.
  final _toApp = StreamController<Uint8List>();
  final _fromApp = StreamController<List<int>>();
  late final Stream<Map<String, dynamic>> requests = _fromApp.stream
      .transform(utf8.decoder)
      .transform(const LineSplitter())
      .map((l) => jsonDecode(l) as Map<String, dynamic>)
      .asBroadcastStream();
  var closed = false;

  @override
  Stream<List<int>> get input => _toApp.stream;

  @override
  StreamSink<List<int>> get output => _fromApp.sink;

  @override
  String errors = '';

  /// Sends a line as the connector.
  void say(Object line) => _toApp.add(utf8.encode('${jsonEncode(line)}\n'));

  void sayRaw(String bytes) => _toApp.add(utf8.encode(bytes));

  void welcome([List<String> folders = const ['/w']]) =>
      say({'protocol': 0, 'connector': 'test', 'folders': folders});

  /// Answers each request with what answer gives for it; null leaves it
  /// unanswered.
  void answer(Object? Function(Map<String, dynamic> req) answer) {
    requests.listen((req) {
      final res = answer(req);
      if (res is Exception) {
        say({'id': req['id'], 'error': '$res'});
      } else if (res != null) {
        say({'id': req['id'], 'result': res});
      }
    });
  }

  /// Ends the connection, as when the phone drops it.
  Future<void> end() => _toApp.close();

  @override
  Future<void> close() async {
    closed = true;
    if (!_toApp.isClosed) await _toApp.close();
  }
}
