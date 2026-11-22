import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/src/voice/transcription.dart';

/// What the fake server was sent.
class Got {
  Got(this.method, this.path, this.headers, this.fields, this.files);

  final String method, path;
  final HttpHeaders headers;
  final Map<String, String> fields;
  final Map<String, (String filename, String type, List<int> bytes)> files;
}

/// A multipart body, parsed as simply as the tests need.
(Map<String, String>, Map<String, (String, String, List<int>)>) parseMultipart(
  List<int> body,
  String boundary,
) {
  final fields = <String, String>{};
  final files = <String, (String, String, List<int>)>{};
  // latin1 keeps one char per byte, so the file's bytes survive.
  final s = latin1.decode(body);
  final parts = s.split('--$boundary');
  expect(parts.last, '--\r\n', reason: 'the body ends with the boundary');
  for (final p in parts.sublist(1, parts.length - 1)) {
    expect(p.startsWith('\r\n'), isTrue);
    expect(p.endsWith('\r\n'), isTrue);
    final part = p.substring(2, p.length - 2);
    final split = part.indexOf('\r\n\r\n');
    final head = part.substring(0, split);
    final value = part.substring(split + 4);
    final name = RegExp(r'name="([^"]*)"').firstMatch(head)!.group(1)!;
    final filename = RegExp(r'filename="([^"]*)"').firstMatch(head)?.group(1);
    if (filename == null) {
      fields[name] = utf8.decode(latin1.encode(value));
    } else {
      final type = RegExp(r'Content-Type: (.*)').firstMatch(head)!.group(1)!;
      files[name] = (filename, type.trim(), latin1.encode(value));
    }
  }
  return (fields, files);
}

void main() {
  late HttpServer server;
  late List<Got> got;
  late FutureOr<void> Function(HttpResponse res) answer;

  setUp(() async {
    got = [];
    answer = (res) {
      res.headers.contentType = ContentType.json;
      res.write(jsonEncode({'text': ' hei, kan du køyre flutter test? '}));
    };
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      final body = await req.fold<List<int>>([], (a, b) => a..addAll(b));
      final type = req.headers.contentType;
      final boundary = type?.parameters['boundary'];
      final (fields, files) = boundary == null
          ? (<String, String>{}, <String, (String, String, List<int>)>{})
          : parseMultipart(body, boundary);
      got.add(Got(req.method, req.uri.path, req.headers, fields, files));
      await answer(req.response);
      await req.response.close();
    });
  });

  tearDown(() => server.close(force: true));

  String base() => 'http://127.0.0.1:${server.port}/v1';
  final audio = Uint8List.fromList([0, 1, 2, 255, 13, 10, 45, 45, 0, 200]);

  TranscriptionClient client({String key = 'sk-secret-123', String? url}) =>
      TranscriptionClient(url: url ?? base(), model: 'whisper-1', apiKey: key);

  test('sends the file, the model and the key, and gives the text', () async {
    final c = client();
    final t = await c.transcribe(
      audio,
      language: 'nn',
      prompt: 'nerdr, pull request',
    );
    c.close();
    expect(t, 'hei, kan du køyre flutter test?');
    expect(got, hasLength(1));
    final g = got.single;
    expect(g.method, 'POST');
    expect(g.path, '/v1/audio/transcriptions');
    expect(g.headers.value('authorization'), 'Bearer sk-secret-123');
    expect(g.headers.contentType?.mimeType, 'multipart/form-data');
    expect(g.fields, {
      'model': 'whisper-1',
      'response_format': 'json',
      'language': 'nn',
      'prompt': 'nerdr, pull request',
    });
    final (filename, type, bytes) = g.files['file']!;
    expect(filename, 'speech.m4a');
    expect(type, 'audio/mp4');
    expect(bytes, audio);
  });

  test('leaves the language and the prompt out when not given', () async {
    final c = client();
    await c.transcribe(audio, prompt: '  ');
    c.close();
    expect(
      got.single.fields.keys,
      unorderedEquals(['model', 'response_format']),
    );
  });

  test('takes the endpoint itself as URL, and a trailing slash', () async {
    for (final u in ['${base()}/', '${base()}/audio/transcriptions']) {
      final c = client(url: u);
      await c.transcribe(audio);
      c.close();
    }
    expect(got.map((g) => g.path), everyElement('/v1/audio/transcriptions'));
  });

  test('says what the service said when it fails, without the key', () async {
    answer = (res) {
      res.statusCode = 401;
      res.headers.contentType = ContentType.json;
      res.write(
        jsonEncode({
          'error': {
            'message': 'Incorrect API key provided: sk-secret-123.',
            'type': 'invalid_request_error',
          },
        }),
      );
    };
    final c = client();
    final e = await c
        .transcribe(audio)
        .then<Object>((_) => 'no error', onError: (Object e) => e);
    c.close();
    expect(e, isA<TranscriptionException>());
    e as TranscriptionException;
    expect(e.status, 401);
    expect(e.message, 'Incorrect API key provided: [key].');
    expect('$e', isNot(contains('sk-secret-123')));
  });

  test('takes the key out of a long answer before cutting it', () async {
    const key = 'sk-0123456789abcdefghijklmnopqrstuvwxyz';
    // The key starts before the cut at 200 characters and ends after it.
    answer = (res) {
      res.statusCode = 400;
      res.write('${'x' * 190} bad key $key and more after it');
    };
    final c = client(key: key);
    final e = await c
        .transcribe(audio)
        .then<Object>((_) => 'no error', onError: (Object e) => e);
    c.close();
    expect(e, isA<TranscriptionException>());
    expect('$e', contains('bad key ['));
    expect('$e', isNot(contains('sk-0123')));
    expect('$e', isNot(contains('0123456789')));
  });

  test('fails on an answer that is not JSON, or has no text', () async {
    answer = (res) => res.write('<html>bad gateway</html>');
    final c = client();
    await expectLater(
      c.transcribe(audio),
      throwsA(isA<TranscriptionException>()),
    );
    answer = (res) => res.write(jsonEncode({'nothing': 1}));
    await expectLater(
      c.transcribe(audio),
      throwsA(isA<TranscriptionException>()),
    );
    answer = (res) {
      res.statusCode = 502;
      res.write('bad gateway');
    };
    await expectLater(
      c.transcribe(audio),
      throwsA(
        isA<TranscriptionException>()
            .having((e) => e.status, 'status', 502)
            .having((e) => e.message, 'message', 'bad gateway'),
      ),
    );
    c.close();
  });

  test('says when the service cannot be reached', () async {
    final port = server.port;
    await server.close(force: true);
    final c = TranscriptionClient(
      url: 'http://127.0.0.1:$port/v1',
      model: 'm',
      apiKey: 'sk-secret-123',
    );
    await expectLater(
      c.transcribe(audio),
      throwsA(
        isA<TranscriptionException>().having(
          (e) => e.message,
          'message',
          allOf(
            startsWith('Could not reach 127.0.0.1'),
            isNot(contains('sk-secret')),
          ),
        ),
      ),
    );
    c.close();
  });

  test('refuses a URL that is not one', () {
    expect(
      () => TranscriptionClient(url: 'not a url', model: 'm', apiKey: 'k'),
      throwsA(isA<TranscriptionException>()),
    );
    expect(
      TranscriptionClient.endpointFor('https://api.groq.com/openai/v1')
          .toString(),
      'https://api.groq.com/openai/v1/audio/transcriptions',
    );
  });
}
