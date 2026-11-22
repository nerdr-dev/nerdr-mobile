import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/src/forward.dart';

/// A plain TCP connection standing in for an SSH channel.
class _Tcp implements SSHSocket {
  _Tcp(this._s);
  final Socket _s;
  @override
  Stream<Uint8List> get stream => _s;
  @override
  StreamSink<List<int>> get sink => _s;
  @override
  Future<void> get done => _s.done;
  @override
  Future<void> close() => _s.close();
  @override
  void destroy() => _s.destroy();
  @override
  Future<void> flush() => _s.flush();
}

void main() {
  test('a request to the local port reaches the server, and back', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    server.listen((r) {
      r.response
        ..write('hello from ${r.uri.path}')
        ..close();
    });
    final f = await LocalForward.start(
      () async => _Tcp(await Socket.connect('127.0.0.1', server.port)),
    );
    addTearDown(f.close);
    for (final path in ['/', '/again']) {
      final c = HttpClient();
      final res = await (await c.getUrl(f.url.resolve(path))).close();
      expect(await res.transform(utf8.decoder).join(), 'hello from $path');
      c.close();
    }
  });

  test('says when the machine cannot be reached', () async {
    final f = await LocalForward.start(() => Future.error('refused'));
    addTearDown(f.close);
    final said = f.errors.stream.first;
    final c = HttpClient();
    await expectLater(
      c.getUrl(f.url).then((r) => r.close()),
      throwsA(anything),
    );
    expect(await said, 'refused');
    c.close();
  });

  group('closed while SSH opens the channel', () {
    /// Completes when the peer ends the connection.
    Future<void> ended(Socket s) {
      final c = Completer<void>();
      s.listen(
        (_) {},
        onDone: c.complete,
        onError: (_) => c.isCompleted ? null : c.complete(),
      );
      return c.future;
    }

    test('a dial that fails later is not said, nor thrown', () async {
      final dialing = Completer<void>();
      final fail = Completer<SSHSocket>();
      final f = await LocalForward.start(() {
        dialing.complete();
        return fail.future;
      });
      final said = <Object>[];
      f.errors.stream.listen(said.add);
      final s = await Socket.connect('127.0.0.1', f.port);
      final gone = ended(s);
      await dialing.future;
      await f.close();
      fail.completeError('too late');
      await gone.timeout(const Duration(seconds: 2));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(said, isEmpty);
    });

    test('a channel that opens later is closed, not used', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      final far = Completer<Socket>();
      server.listen(far.complete);
      final dialing = Completer<void>();
      final open = Completer<SSHSocket>();
      final f = await LocalForward.start(() {
        dialing.complete();
        return open.future;
      });
      final s = await Socket.connect('127.0.0.1', f.port);
      addTearDown(s.destroy);
      await dialing.future;
      await f.close();
      open.complete(_Tcp(await Socket.connect('127.0.0.1', server.port)));
      // The machine's end sees the channel closed at once.
      await ended(await far.future).timeout(const Duration(seconds: 2));
    });
  });
}
