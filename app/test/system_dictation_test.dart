import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/src/voice/dictation.dart';
import 'package:mobile/src/voice/voice_config.dart';
import 'package:speech_to_text/speech_to_text.dart';

/// One recognizer for the app, as speech_to_text has, whose listen can be
/// held back.
class FakeRecognizer implements Recognizer {
  final log = <String>[];
  Completer<void>? listenGate;
  void Function(String, bool)? onResult;

  @override
  var isListening = false;

  @override
  Future<bool> initialize({
    required void Function(String error) onError,
    required void Function(String status) onStatus,
  }) async => true;

  @override
  Future<void> listen({
    required void Function(String words, bool isFinal) onResult,
    required SpeechListenOptions options,
  }) async {
    log.add('listen');
    this.onResult = onResult;
    isListening = true;
    await listenGate?.future;
  }

  @override
  Future<void> stop() async {
    log.add('stop');
    isListening = false;
  }

  @override
  Future<void> cancel() async {
    log.add('cancel');
    isListening = false;
  }
}

void main() {
  late FakeRecognizer r;

  setUp(() {
    r = FakeRecognizer();
    SystemDictation.recognizer = r;
    SystemDictation.reset();
  });

  VoiceController controller() => VoiceController(
    () async => SystemDictation(const VoiceConfig(engine: VoiceEngine.system)),
  );

  test('listens, and gives the final words', () async {
    final v = controller();
    final partial = <String>[];
    await v.start(partial.add);
    r.onResult!('hei', false);
    final f = v.finish();
    await pumpEventQueue();
    r.onResult!('hei der', true);
    expect(await f, 'hei der');
    // The final words come once it is stopped: given, not shown as partial.
    expect(partial, ['hei']);
    expect(r.log, ['listen', 'stop']);
  });

  test('an old screen stopping late does not stop a new one', () async {
    // The first screen starts, and its start hangs.
    r.listenGate = Completer<void>();
    final old = controller();
    final oldStart = old.start((_) {});
    await pumpEventQueue();
    expect(r.log, ['listen']);

    // The user leaves it, and starts speaking on another screen.
    old.dispose();
    final now = controller();
    final heard = <String>[];
    final nowStart = now.start(heard.add);
    await pumpEventQueue();

    // The first start comes back; the old screen's dictation is stopped
    // only after the new one took the recognizer over.
    final gate = r.listenGate!;
    r.listenGate = null;
    gate.complete();
    await oldStart;
    await nowStart;
    await pumpEventQueue();
    expect(r.log, ['listen', 'cancel', 'listen']);
    expect(r.isListening, isTrue, reason: 'the new screen still listens');
    expect(now.state, VoiceState.listening);

    // The new one is the one heard, and stops it.
    r.onResult!('ja', false);
    expect(heard, ['ja']);
    final f = now.finish();
    await pumpEventQueue();
    r.onResult!('ja takk', true);
    expect(await f, 'ja takk');
    expect(r.log.last, 'stop');
  });

  test('a cancel from the owner stops it', () async {
    final v = controller();
    await v.start((_) {});
    await v.cancel();
    await pumpEventQueue();
    expect(r.log, ['listen', 'cancel']);
    expect(r.isListening, isFalse);
  });
}
