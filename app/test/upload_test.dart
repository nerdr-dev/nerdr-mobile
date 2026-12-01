import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/src/protocol/client.dart';
import 'package:mobile/src/upload.dart';

void main() {
  test('a file goes in parts, and its path comes back', () async {
    final bytes = Uint8List.fromList(
      List.generate(uploadPart * 2 + 10, (i) => i % 251),
    );
    final got = <int>[];
    final sent = <Map<String, dynamic>>[];
    final seen = <double>[];
    final path = await uploadFile(
      (op, p) async {
        expect(op, 'upload');
        sent.add(p);
        got.addAll(base64.decode(p['data'] as String));
        return {
          'upload': 'u1',
          if (p['last'] == true) 'path': '/cache/u1/a.png',
        };
      },
      'a.png',
      bytes,
      progress: seen.add,
    );
    expect(path, '/cache/u1/a.png');
    expect(got, bytes);
    expect(sent.length, 3);
    expect(sent.first['name'], 'a.png');
    expect(sent.first.containsKey('upload'), isFalse);
    expect([for (final p in sent.skip(1)) p['upload']], ['u1', 'u1']);
    expect([for (final p in sent) p['last']], [false, false, true]);
    expect(seen.last, 1);
  });

  test('an empty file is one part', () async {
    final path = await uploadFile(
      (op, p) async => {'upload': 'u', 'path': '/c/e'},
      'e',
      Uint8List(0),
    );
    expect(path, '/c/e');
  });

  test('an older connector is told apart', () async {
    expect(
      uploadFile(
        (op, p) async => throw RequestError(op, 'there is no op upload'),
        'a',
        Uint8List(1),
      ),
      throwsA(
        isA<RequestError>().having(
          (e) => e.message,
          'message',
          contains('update it'),
        ),
      ),
    );
  });

  test('too big is refused before sending', () async {
    var asked = false;
    await expectLater(
      uploadFile(
        (op, p) async => asked = true,
        'big',
        Uint8List(uploadMax + 1),
      ),
      throwsA(isA<RequestError>()),
    );
    expect(asked, isFalse);
  });

  test('an answer without the upload ends it, not begins another', () async {
    var parts = 0;
    await expectLater(
      uploadFile(
        (op, p) async {
          parts++;
          return {};
        },
        'a',
        Uint8List(uploadPart + 1),
      ),
      throwsA(isA<RequestError>()),
    );
    expect(parts, 1);
  });
}
