import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';
import 'package:speech_to_text/speech_recognition_result.dart';
import 'package:speech_to_text/speech_to_text.dart';

import '../config.dart';
import 'transcription.dart';
import 'voice_config.dart';

/// One go at listening: started, then finished for its text or
/// cancelled.
abstract class Dictation {
  /// Starts listening. onPartial is given the text so far, if the engine
  /// has it while it listens.
  Future<void> start(void Function(String text) onPartial);

  /// Stops listening, and gives what was said.
  Future<String> finish();

  /// Stops listening, and throws away what was heard.
  Future<void> cancel();
}

/// Makes the dictation the settings ask for, or throws a
/// [DictationException] saying what is missing.
typedef DictationFactory = Future<Dictation> Function();

class DictationException implements Exception {
  DictationException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// The dictation for the settings now.
Future<Dictation> dictationFor(Settings settings) async {
  final v = settings.voice;
  switch (v.engine) {
    case VoiceEngine.off:
      throw DictationException('Speech is off in the settings.');
    case VoiceEngine.system:
      return SystemDictation(v);
    case VoiceEngine.byok:
      final key = await settings.voiceApiKey(v.provider);
      if (key == null || key.isEmpty) {
        throw DictationException(
          'Give the API key for ${VoiceProvider.byId(v.provider).label} in '
          'the settings.',
        );
      }
      return ByokDictation(
        TranscriptionClient(url: v.url, model: v.model, apiKey: key),
        language: v.language.whisper,
        prompt: v.prompt,
      );
  }
}

/// The phone's speech recognizer, as [SystemDictation] uses it: one for
/// the whole app.
abstract class Recognizer {
  Future<bool> initialize({
    required void Function(String error) onError,
    required void Function(String status) onStatus,
  });

  Future<void> listen({
    required void Function(String words, bool isFinal) onResult,
    required SpeechListenOptions options,
  });

  bool get isListening;
  Future<void> stop();
  Future<void> cancel();
}

/// The recognizer of speech_to_text: Android's, or Apple's on iOS.
class SpeechToTextRecognizer implements Recognizer {
  final _speech = SpeechToText();

  @override
  Future<bool> initialize({
    required void Function(String error) onError,
    required void Function(String status) onStatus,
  }) => _speech.initialize(
    onError: (e) => onError(e.errorMsg),
    onStatus: onStatus,
  );

  @override
  Future<void> listen({
    required void Function(String words, bool isFinal) onResult,
    required SpeechListenOptions options,
  }) async {
    await _speech.listen(
      onResult: (SpeechRecognitionResult r) =>
          onResult(r.recognizedWords, r.finalResult),
      listenOptions: options,
    );
  }

  @override
  bool get isListening => _speech.isListening;

  @override
  Future<void> stop() => _speech.stop();

  @override
  Future<void> cancel() => _speech.cancel();
}

/// The phone's own recognizer.
///
/// There is one recognizer, and more than one screen may use it, a new
/// one starting while an old one still stops. So what is done with it is
/// done one thing at a time, and only the dictation that started it last
/// (its owner) stops or cancels it.
class SystemDictation implements Dictation {
  SystemDictation(this.config);

  final VoiceConfig config;

  @visibleForTesting
  static Recognizer recognizer = SpeechToTextRecognizer();

  /// The dictation that started the recognizer last. speech_to_text is
  /// initialized once, with its listeners, so they reach it through this.
  static SystemDictation? _owner;

  static Future<void> _last = Future.value();

  /// Runs f once all before it are done.
  static Future<T> _serial<T>(Future<T> Function() f) {
    final r = _last.then((_) => f());
    _last = r.then((_) {}, onError: (_) {});
    return r;
  }

  var _text = '';
  String? _error;
  Completer<void>? _final;

  void _done() {
    if (!(_final?.isCompleted ?? true)) _final!.complete();
  }

  @override
  Future<void> start(void Function(String text) onPartial) => _serial(() async {
    final ok = await recognizer.initialize(
      onError: (e) {
        _owner?._error = e;
        _owner?._done();
      },
      onStatus: (s) {
        if (s == SpeechToText.doneStatus) _owner?._done();
      },
    );
    if (!ok) {
      throw DictationException(
        'The phone has no speech recognition the app may use, or the '
        'microphone was not allowed.',
      );
    }
    // Take it over from one that did not stop it.
    if (recognizer.isListening) await recognizer.cancel();
    _owner = this;
    _final = Completer<void>();
    await recognizer.listen(
      onResult: (words, isFinal) {
        if (!identical(_owner, this)) return;
        _text = words;
        onPartial(_text);
        if (isFinal) _done();
      },
      options: SpeechListenOptions(
        listenMode: ListenMode.dictation,
        partialResults: true,
        onDevice: config.onDevice,
        localeId: config.language.locale,
        autoPunctuation: true,
        cancelOnError: true,
        // Held as long as the button is: Android stops at silence anyway.
        pauseFor: const Duration(seconds: 30),
        listenFor: const Duration(minutes: 5),
      ),
    );
  });

  @override
  Future<String> finish() async {
    await _serial(() async {
      if (identical(_owner, this) && recognizer.isListening) {
        await recognizer.stop();
      }
    });
    await _final?.future.timeout(const Duration(seconds: 3), onTimeout: () {});
    if (_text.isEmpty && _error != null) {
      throw DictationException(_describe(_error!));
    }
    return _text.trim();
  }

  @override
  Future<void> cancel() => _serial(() async {
    if (!identical(_owner, this)) return;
    _owner = null;
    await recognizer.cancel();
  });

  /// For tests: forgets the owner, and what was under way.
  @visibleForTesting
  static void reset() {
    _owner = null;
    _last = Future.value();
  }

  static String _describe(String e) => switch (e) {
    'error_no_match' || 'error_speech_timeout' => 'Nothing was heard.',
    'error_network' ||
    'error_network_timeout' ||
    'error_server' => 'The recognizer could not reach its server.',
    'error_language_not_supported' || 'error_language_unavailable' =>
      'The recognizer does not have that language; download it in the '
          'phone\'s settings, or let it go over the network.',
    'error_permission' ||
    'error_insufficient_permissions' => 'The microphone was not allowed.',
    _ => 'Speech recognition failed: $e',
  };
}

/// Records the sound, then sends it to the provider, with the user's key.
class ByokDictation implements Dictation {
  ByokDictation(
    this.client, {
    this.language,
    this.prompt,
    AudioRecorder? recorder,
  }) : _recorder = recorder ?? AudioRecorder();

  final TranscriptionClient client;
  final String? language;
  final String? prompt;
  final AudioRecorder _recorder;
  var _stopped = false;

  @override
  Future<void> start(void Function(String text) onPartial) async {
    if (!await _recorder.hasPermission()) {
      throw DictationException('The microphone was not allowed.');
    }
    final dir = await getTemporaryDirectory();
    await _recorder.start(
      const RecordConfig(
        encoder: AudioEncoder.aacLc,
        sampleRate: 16000,
        numChannels: 1,
        bitRate: 48000,
        noiseSuppress: true,
      ),
      path:
          '${dir.path}/nerdr-speech-${DateTime.now().millisecondsSinceEpoch}.m4a',
    );
  }

  @override
  Future<String> finish() async {
    _stopped = true;
    final path = await _recorder.stop();
    unawaited(_recorder.dispose());
    if (path == null) throw DictationException('Nothing was recorded.');
    final file = File(path);
    try {
      final audio = await file.readAsBytes();
      // Under a quarter second of AAC is a tap, not speech.
      if (audio.length < 2000) return '';
      return await client.transcribe(audio, language: language, prompt: prompt);
    } finally {
      client.close();
      unawaited(file.delete().then((_) => null, onError: (_) => null));
    }
  }

  @override
  Future<void> cancel() async {
    // Closing the client also breaks off a transcription under way.
    client.close();
    if (_stopped) return;
    _stopped = true;
    await _recorder.cancel();
    unawaited(_recorder.dispose());
  }
}

enum VoiceState { idle, listening, working }

/// The microphone button's state: listening, then the text put in the
/// field.
///
/// Each go is a session, with its own number: cancelling, or disposing,
/// ends it, and whatever of it is still under way (making the dictation,
/// starting it, transcribing) sees so when it comes back, stops the
/// dictation, and gives nothing.
class VoiceController extends ChangeNotifier {
  VoiceController(this._make);

  final DictationFactory _make;
  var state = VoiceState.idle;
  var _session = 0;
  var _disposed = false;

  /// The dictation, once it is listening.
  Dictation? _current;

  /// The start under way, which finish waits for.
  Future<void>? _starting;

  void _set(VoiceState s) {
    state = s;
    if (!_disposed) notifyListeners();
  }

  /// Starts listening; partial text, if the engine has it, goes to
  /// onPartial. Errors are thrown, and leave it idle.
  Future<void> start(void Function(String text) onPartial) async {
    if (_disposed || state != VoiceState.idle) return;
    final id = ++_session;
    _set(VoiceState.listening);
    final starting = _start(id, onPartial);
    _starting = starting;
    try {
      await starting;
    } catch (_) {
      // A start that was cancelled meanwhile fails unheard.
      if (id != _session) return;
      _session++;
      _set(VoiceState.idle);
      rethrow;
    } finally {
      if (identical(_starting, starting)) _starting = null;
    }
  }

  Future<void> _start(int id, void Function(String) onPartial) async {
    final d = await _make();
    if (id != _session) {
      await _quietly(d.cancel);
      return;
    }
    try {
      await d.start((t) {
        if (id == _session && state == VoiceState.listening) onPartial(t);
      });
    } catch (_) {
      await _quietly(d.cancel);
      rethrow;
    }
    if (id != _session) {
      // Cancelled while it started.
      await _quietly(d.cancel);
      return;
    }
    _current = d;
  }

  /// Stops and gives the text, or null if there was nothing listening,
  /// or it was cancelled meanwhile.
  Future<String?> finish() async {
    if (state != VoiceState.listening) return null;
    final id = _session;
    _set(VoiceState.working);
    try {
      if (_starting case final s?) {
        try {
          await s;
        } catch (_) {
          return null; // start says why.
        }
      }
      final d = _current;
      if (id != _session || d == null) return null;
      final t = await d.finish();
      return id == _session ? t : null;
    } catch (_) {
      if (id != _session) return null; // Cancelled: its failure is not news.
      rethrow;
    } finally {
      if (id == _session) {
        _current = null;
        if (state == VoiceState.working) _set(VoiceState.idle);
      }
    }
  }

  Future<void> cancel() async {
    _session++;
    final d = _current;
    _current = null;
    if (state != VoiceState.idle) _set(VoiceState.idle);
    if (d != null) await _quietly(d.cancel);
  }

  static Future<void> _quietly(Future<void> Function() f) async {
    try {
      await f();
    } catch (_) {
      // Stopping what is being thrown away.
    }
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(cancel());
    super.dispose();
  }
}
