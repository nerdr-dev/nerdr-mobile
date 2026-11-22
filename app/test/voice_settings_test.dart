import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile/src/config.dart';
import 'package:mobile/src/ui/voice_settings.dart';
import 'package:mobile/src/voice/dictation.dart';
import 'package:mobile/src/voice/voice_config.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<(Settings, SharedPreferences)> fresh() async {
  SharedPreferences.setMockInitialValues({});
  FlutterSecureStorage.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  return (Settings(prefs, const FlutterSecureStorage()), prefs);
}

/// Everything the preferences hold, as text.
String allPrefs(SharedPreferences p) =>
    p.getKeys().map((k) => '$k=${p.get(k)}').join('\n');

/// Secure storage whose reads wait until the test lets them through.
class SlowSecure extends FlutterSecureStorage {
  const SlowSecure(this.reads);

  final Map<String, List<Completer<String?>>> reads;

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) {
    final c = Completer<String?>();
    reads.putIfAbsent(key, () => []).add(c);
    return c.future;
  }
}

void main() {
  group('Settings', () {
    test('speech is off at first, with OpenAI ready', () async {
      final (s, _) = await fresh();
      final v = s.voice;
      expect(v.engine, VoiceEngine.off);
      expect(v.language, VoiceLanguage.auto);
      expect(v.autoSend, isFalse);
      expect(v.provider, 'openai');
      expect(v.url, 'https://api.openai.com/v1');
      expect(await s.voiceApiKey('openai'), isNull);
    });

    test('keeps the voice settings', () async {
      final (s, _) = await fresh();
      final v = const VoiceConfig()
          .withProvider(VoiceProvider.groq)
          .copyWith(
            engine: VoiceEngine.byok,
            language: VoiceLanguage.nn,
            autoSend: true,
            prompt: 'nerdr, Flutter',
          );
      await s.setVoice(v);
      final back = s.voice;
      expect(back.toJson(), v.toJson());
      expect(back.url, 'https://api.groq.com/openai/v1');
      expect(back.model, 'whisper-large-v3');
      expect(back.language.whisper, 'nn');
    });

    test('keeps API keys in secure storage, by provider, never in the '
        'preferences', () async {
      final (s, prefs) = await fresh();
      await s.setVoice(const VoiceConfig(engine: VoiceEngine.byok));
      await s.setVoiceApiKey('openai', ' sk-openai-1 ');
      await s.setVoiceApiKey('groq', 'gsk-groq-2');
      expect(await s.voiceApiKey('openai'), 'sk-openai-1');
      expect(await s.voiceApiKey('groq'), 'gsk-groq-2');
      expect(allPrefs(prefs), isNot(contains('sk-openai')));
      expect(allPrefs(prefs), isNot(contains('gsk-groq')));
      await s.setVoiceApiKey('openai', '');
      expect(await s.voiceApiKey('openai'), isNull);
      expect(await s.voiceApiKey('groq'), 'gsk-groq-2');
    });

    test('takes unknown or broken stored values as the defaults', () async {
      SharedPreferences.setMockInitialValues({
        'voice': '{"engine":"telepathy","language":"klingon"}',
      });
      final s = Settings(
        await SharedPreferences.getInstance(),
        const FlutterSecureStorage(),
      );
      expect(s.voice.engine, VoiceEngine.off);
      expect(s.voice.language, VoiceLanguage.auto);
      SharedPreferences.setMockInitialValues({'voice': 'not json'});
      final s2 = Settings(
        await SharedPreferences.getInstance(),
        const FlutterSecureStorage(),
      );
      expect(s2.voice.engine, VoiceEngine.off);
    });

    test('BYOK without a key says to give one', () async {
      final (s, _) = await fresh();
      await s.setVoice(const VoiceConfig(engine: VoiceEngine.byok));
      await expectLater(
        dictationFor(s),
        throwsA(
          isA<DictationException>().having(
            (e) => e.message,
            'message',
            contains('API key for OpenAI'),
          ),
        ),
      );
    });
  });

  group('VoiceSettings', () {
    Future<Settings> pump(WidgetTester tester) async {
      final (s, _) = await fresh();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(child: VoiceSettings(settings: s)),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return s;
    }

    Future<void> choose(WidgetTester tester, String key, String item) async {
      await tester.tap(find.byKey(Key(key)));
      await tester.pumpAndSettle();
      await tester.tap(find.text(item).last);
      await tester.pumpAndSettle();
    }

    testWidgets('off shows only the engine', (tester) async {
      await pump(tester);
      expect(find.text('No microphone button.'), findsOneWidget);
      expect(find.byKey(const Key('voice-language')), findsNothing);
      expect(find.byKey(const Key('voice-key')), findsNothing);
    });

    testWidgets('BYOK: a provider, its model and key, the language and '
        'auto-send are kept', (tester) async {
      final s = await pump(tester);
      await choose(tester, 'voice-engine', 'A provider, with your own key');
      expect(s.voice.engine, VoiceEngine.byok);
      expect(find.byKey(const Key('voice-key')), findsOneWidget);

      await tester.tap(find.text('Groq'));
      await tester.pumpAndSettle();
      expect(s.voice.provider, 'groq');
      expect(s.voice.url, 'https://api.groq.com/openai/v1');
      expect(s.voice.model, 'whisper-large-v3');
      expect(find.text('https://api.groq.com/openai/v1'), findsOneWidget);
      expect(find.text('API key for Groq'), findsOneWidget);

      await choose(tester, 'voice-model-groq', 'whisper-large-v3-turbo');
      expect(s.voice.model, 'whisper-large-v3-turbo');

      await tester.enterText(find.byKey(const Key('voice-key')), 'gsk-1');
      await tester.pumpAndSettle();
      expect(await s.voiceApiKey('groq'), 'gsk-1');
      expect(await s.voiceApiKey('openai'), isNull);

      await choose(tester, 'voice-language', 'Norwegian, Nynorsk');
      expect(s.voice.language, VoiceLanguage.nn);

      await tester.tap(find.byKey(const Key('voice-auto-send')));
      await tester.pumpAndSettle();
      expect(s.voice.autoSend, isTrue);

      await tester.enterText(find.byKey(const Key('voice-prompt')), 'nerdr');
      await tester.pumpAndSettle();
      expect(s.voice.prompt, 'nerdr');

      // Back to OpenAI: its own key, which is not set.
      await tester.tap(find.text('OpenAI'));
      await tester.pumpAndSettle();
      expect(s.voice.url, 'https://api.openai.com/v1');
      final keyField = tester.widget<TextField>(
        find.byKey(const Key('voice-key')),
      );
      expect(keyField.controller!.text, isEmpty);
      expect(keyField.obscureText, isTrue);
    });

    testWidgets('another provider takes a URL and model as typed', (
      tester,
    ) async {
      final s = await pump(tester);
      await choose(tester, 'voice-engine', 'A provider, with your own key');
      await tester.tap(find.text('Other'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('voice-url')),
        'http://box:8000/v1',
      );
      await tester.enterText(
        find.byKey(const Key('voice-model')),
        'Systran/faster-whisper-small',
      );
      await tester.pumpAndSettle();
      expect(s.voice.provider, 'custom');
      expect(s.voice.url, 'http://box:8000/v1');
      expect(s.voice.model, 'Systran/faster-whisper-small');
    });

    testWidgets('a key that comes late, for a provider no longer chosen, is '
        'thrown away', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final reads = <String, List<Completer<String?>>>{};
      final s = Settings(
        await SharedPreferences.getInstance(),
        SlowSecure(reads),
      );
      await s.setVoice(const VoiceConfig(engine: VoiceEngine.byok));
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(child: VoiceSettings(settings: s)),
          ),
        ),
      );
      // OpenAI's key, asked for first, has not come.
      expect(find.byKey(const Key('voice-key')), findsNothing);

      await tester.tap(find.text('Groq'));
      await tester.pump();
      await tester.tap(find.text('OpenAI'));
      await tester.pump();
      expect(find.byKey(const Key('voice-key')), findsNothing);

      // The reads come back the other way round: the last first.
      final openai = reads['voice_api_key_openai']!;
      final groq = reads['voice_api_key_groq']!;
      expect(openai, hasLength(2));
      expect(groq, hasLength(1));
      openai.last.complete('sk-openai');
      await tester.pump();
      groq.single.complete('gsk-groq');
      openai.first.complete('sk-stale');
      await tester.pump();

      expect(find.text('API key for OpenAI'), findsOneWidget);
      final field = tester.widget<TextField>(
        find.byKey(const Key('voice-key')),
      );
      expect(field.controller!.text, 'sk-openai');
    });
  });
}
