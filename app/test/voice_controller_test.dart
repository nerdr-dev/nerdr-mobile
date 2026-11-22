import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/src/voice/dictation.dart';

class FakeDictation implements Dictation {
  FakeDictation({this.startGate, this.startError});

  /// If given, start waits for it.
  final Completer<void>? startGate;
  final Object? startError;
  void Function(String)? partial;
  final done = Completer<String>();
  var started = false;
  var cancelled = false;
  var finished = false;

  @override
  Future<void> start(void Function(String text) onPartial) async {
    await startGate?.future;
    if (startError case final e?) throw e;
    started = true;
    partial = onPartial;
  }

  @override
  Future<String> finish() {
    finished = true;
    return done.future;
  }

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

  test('a dictation that fails to start is stopped', () async {
    final d = FakeDictation(startError: DictationException('busy'));
    final v = VoiceController(() async => d);
    await expectLater(v.start((_) {}), throwsA(isA<DictationException>()));
    expect(d.cancelled, isTrue);
    expect(v.state, VoiceState.idle);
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

  test('cancelled while working, a failure is not news', () async {
    final d = FakeDictation();
    final v = VoiceController(() async => d);
    await v.start((_) {});
    final f = v.finish();
    await v.cancel();
    d.done.completeError(DictationException('connection closed'));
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

  group('while it starts', () {
    test('finish waits for the start, then stops it', () async {
      final made = Completer<Dictation>();
      final gate = Completer<void>();
      final d = FakeDictation(startGate: gate);
      final v = VoiceController(() => made.future);
      final s = v.start((_) {});
      final f = v.finish();
      expect(v.state, VoiceState.working);
      made.complete(d);
      await pumpEventQueue();
      expect(d.finished, isFalse, reason: 'not before it has started');
      gate.complete();
      await s;
      await pumpEventQueue();
      expect(d.started, isTrue);
      expect(d.finished, isTrue);
      d.done.complete('hei');
      expect(await f, 'hei');
      expect(v.state, VoiceState.idle);
    });

    test('finish gives nothing if the start fails', () async {
      final made = Completer<Dictation>();
      final v = VoiceController(() => made.future);
      final s = v.start((_) {});
      final f = v.finish();
      made.completeError(DictationException('no key'));
      await expectLater(s, throwsA(isA<DictationException>()));
      expect(await f, isNull);
      expect(v.state, VoiceState.idle);
    });

    test(
      'cancelled while the dictation is made, it is never started',
      () async {
        final made = Completer<Dictation>();
        final d = FakeDictation();
        final v = VoiceController(() => made.future);
        final s = v.start((_) {});
        await v.cancel();
        expect(v.state, VoiceState.idle);
        made.complete(d);
        await s;
        expect(d.started, isFalse);
        expect(d.cancelled, isTrue);
        expect(v.state, VoiceState.idle);
      },
    );

    test('cancelled while it starts, it is stopped once started', () async {
      final gate = Completer<void>();
      final d = FakeDictation(startGate: gate);
      final v = VoiceController(() async => d);
      final s = v.start((_) {});
      await pumpEventQueue();
      await v.cancel();
      expect(d.cancelled, isFalse);
      gate.complete();
      await s;
      expect(d.cancelled, isTrue);
      expect(v.state, VoiceState.idle);
      // And a new go works.
      final d2 = FakeDictation();
      final v2 = VoiceController(() async => d2);
      await v2.start((_) {});
      expect(v2.state, VoiceState.listening);
    });

    test('cancelled while it starts, a failure to start is not news', () async {
      final gate = Completer<void>();
      final d = FakeDictation(startGate: gate, startError: StateError('x'));
      final v = VoiceController(() async => d);
      final s = v.start((_) {});
      await pumpEventQueue();
      await v.cancel();
      gate.complete();
      await s; // does not throw
      expect(v.state, VoiceState.idle);
    });

    test('disposed while it starts, the dictation is stopped', () async {
      final made = Completer<Dictation>();
      final gate = Completer<void>();
      final d = FakeDictation(startGate: gate);
      final v = VoiceController(() => made.future);
      final s = v.start((_) {});
      final f = v.finish();
      v.dispose();
      made.complete(d);
      gate.complete();
      await s;
      expect(await f, isNull);
      expect(d.cancelled, isTrue);
      expect(d.finished, isFalse);
    });
  });
}
