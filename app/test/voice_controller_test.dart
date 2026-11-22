import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/src/voice/dictation.dart';

class FakeDictation implements Dictation {
  void Function(String)? partial;
  final done = Completer<String>();
  var cancelled = false;

  @override
  Future<void> start(void Function(String text) onPartial) async =>
      partial = onPartial;

  @override
  Future<String> finish() => done.future;

  @override
  Future<void> cancel() async => cancelled = true;
}

void main() {
  test('listens, gives partial text, then the text', () async {
    final d = FakeDictation();
    final v = VoiceController(() async => d);
    final heard = <String>[];
    await v.start(heard.add);
    expect(v.state, VoiceState.listening);
    d.partial!('hei');
    d.partial!('hei der');
    final f = v.finish();
    expect(v.state, VoiceState.working);
    d.partial!('late partial');
    d.done.complete('hei der, agent');
    expect(await f, 'hei der, agent');
    expect(v.state, VoiceState.idle);
    expect(heard, ['hei', 'hei der']);
  });

  test('a failure to start leaves it idle, and says why', () async {
    final v = VoiceController(() async => throw DictationException('no mic'));
    await expectLater(v.start((_) {}), throwsA(isA<DictationException>()));
    expect(v.state, VoiceState.idle);
    expect(await v.finish(), isNull);
  });

  test('cancelled while working, the text is thrown away', () async {
    final d = FakeDictation();
    final v = VoiceController(() async => d);
    await v.start((_) {});
    final f = v.finish();
    await v.cancel();
    expect(d.cancelled, isTrue);
    expect(v.state, VoiceState.idle);
    d.done.complete('too late');
    expect(await f, isNull);
  });

  test('a failed transcription goes back to idle', () async {
    final d = FakeDictation();
    final v = VoiceController(() async => d);
    await v.start((_) {});
    final f = v.finish();
    d.done.completeError(DictationException('bad key'));
    await expectLater(f, throwsA(isA<DictationException>()));
    expect(v.state, VoiceState.idle);
  });
}
