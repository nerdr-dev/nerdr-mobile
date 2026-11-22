import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/src/protocol/client.dart';
import 'package:mobile/src/protocol/lines.dart';

import 'fake_connector.dart';

void main() {
  late FakeConnector fake;
  late ProtocolClient client;

  setUp(() {
    fake = FakeConnector();
    client = ProtocolClient(fake.input, fake.output);
  });

  test('reads the welcome', () async {
    fake.welcome(['/a', '/b']);
    final w = await client.welcome;
    expect(w.protocol, 0);
    expect(w.connector, 'test');
    expect(w.folders, ['/a', '/b']);
  });

  test('an empty list of folders, and fields it does not know', () async {
    fake.say({'protocol': 0, 'connector': 'x', 'folders': [], 'new': 1});
    expect((await client.welcome).folders, isEmpty);
  });

  test('a refusal before the welcome fails it', () async {
    fake.say({'error': 'nerdr does not run here'});
    await expectLater(
      client.welcome,
      throwsA(
        isA<ConnectionClosed>().having(
          (e) => '$e',
          'why',
          'nerdr does not run here',
        ),
      ),
    );
  });

  test('matches answers to requests by their id', () async {
    fake.welcome();
    await client.welcome;
    final reqs = <Map<String, dynamic>>[];
    fake.requests.listen(reqs.add);
    final a = client.request('state', {'folder': '/w'});
    final b = client.request('read', {'folder': '/w', 'agent': 'x'});
    await pumpUntil(() => reqs.length == 2);
    expect(reqs[0], {'id': 1, 'op': 'state', 'folder': '/w'});
    expect(reqs[1]['op'], 'read');
    // Answered the other way round, with an event between.
    fake.say({
      'id': 2,
      'result': {'text': 'hi'},
    });
    fake.say({'event': 'waiting', 'waiting': [], 'folder': '/w'});
    fake.say({
      'id': 1,
      'result': {'root': '/w'},
    });
    expect(await a, {'root': '/w'});
    expect(await b, {'text': 'hi'});
  });

  test('an error answer is a RequestError with the sentence', () async {
    fake.welcome();
    fake.answer((_) => Exception('no such agent'));
    await expectLater(
      client.request('seen', {'agent': 'x'}),
      throwsA(
        isA<RequestError>()
            .having((e) => e.op, 'op', 'seen')
            .having((e) => e.message, 'message', 'Exception: no such agent'),
      ),
    );
  });

  test('hands on events, and passes by lines it cannot read', () async {
    final events = <Event>[];
    client.events.listen(events.add);
    fake.welcome();
    fake.sayRaw('not json\n[1,2]\n\n');
    fake.say({'event': 'folder', 'folder': '/w', 'running': true});
    fake.say({'id': 99, 'result': {}}); // nobody asked
    fake.say({'event': 'something_new', 'x': 1});
    await pumpUntil(() => events.length == 2);
    expect(events[0].name, 'folder');
    expect(events[0].folder, '/w');
    expect(events[1].name, 'something_new');
  });

  test('lines split across reads, several in one, and CRLF', () async {
    final events = <Event>[];
    client.events.listen(events.add);
    fake.sayRaw('{"protocol":0,"connector":"x","fol');
    fake.sayRaw('ders":[]}\r\n{"event":"a"}\n{"event"');
    fake.sayRaw(':"b"}\n');
    await client.welcome;
    await pumpUntil(() => events.length == 2);
    expect(events.map((e) => e.name), ['a', 'b']);
  });

  test('a line of 4 MB is taken', () async {
    fake.welcome();
    final text = 'x' * (4 * 1024 * 1024 - 100);
    fake.answer((_) => {'text': text});
    final res = await client.request('read');
    expect((res as Map)['text'], hasLength(text.length));
  });

  test('a line longer than that ends the connection', () async {
    fake.welcome();
    await client.welcome;
    final pending = client.request('read');
    fake.sayRaw('{"id":1,"result":"${'x' * (maxLine + 10)}');
    await expectLater(pending, throwsA(isA<ConnectionClosed>()));
    expect(client.isOpen, isFalse);
  });

  test('the end of the connection fails what waits', () async {
    fake.welcome();
    await client.welcome;
    final pending = client.request('state');
    var done = false;
    client.events.listen(null, onDone: () => done = true);
    await fake.end();
    await expectLater(pending, throwsA(isA<ConnectionClosed>()));
    await client.done;
    expect(done, isTrue);
    await expectLater(
      client.request('state'),
      throwsA(isA<ConnectionClosed>()),
    );
  });
}

/// Lets the streams run until cond holds.
Future<void> pumpUntil(bool Function() cond) async {
  for (var i = 0; i < 100 && !cond(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  expect(cond(), isTrue, reason: 'it did not come to pass');
}
