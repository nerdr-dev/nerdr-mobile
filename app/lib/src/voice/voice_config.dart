/// How the app turns speech into text, as the settings say.
library;

/// Which engine listens.
enum VoiceEngine {
  /// No microphone button.
  off,

  /// The phone's own speech recognition: Android's, or Apple's on iOS.
  system,

  /// A transcription service the user chooses, with their own key: the
  /// sound goes from the phone straight to it.
  byok,
}

/// The language spoken, or left to the engine to find.
enum VoiceLanguage {
  auto('Automatic'),
  nn('Norwegian, Nynorsk'),
  nb('Norwegian, Bokmål'),
  en('English');

  const VoiceLanguage(this.label);

  final String label;

  /// The language as Whisper's API takes it (ISO 639-1), or null to let
  /// it find out by itself, which copes best with mixed speech.
  String? get whisper => switch (this) {
    auto => null,
    nn => 'nn',
    nb => 'no',
    en => 'en',
  };

  /// The locale for the phone's recognizer, or null for its own.
  /// The recognizers know Norwegian as Bokmål only.
  String? get locale => switch (this) {
    auto => null,
    nn || nb => 'nb_NO',
    en => 'en_US',
  };
}

/// A provider with an OpenAI-compatible transcription endpoint.
class VoiceProvider {
  const VoiceProvider(this.id, this.label, this.url, this.models);

  final String id;
  final String label;

  /// The API's base, to which /audio/transcriptions is added.
  final String url;

  /// The models offered, the first by default.
  final List<String> models;

  static const openai = VoiceProvider(
    'openai',
    'OpenAI',
    'https://api.openai.com/v1',
    ['gpt-4o-transcribe', 'gpt-4o-mini-transcribe', 'whisper-1'],
  );
  static const groq = VoiceProvider(
    'groq',
    'Groq',
    'https://api.groq.com/openai/v1',
    ['whisper-large-v3', 'whisper-large-v3-turbo'],
  );
  static const custom = VoiceProvider('custom', 'Other', '', []);

  static const all = [openai, groq, custom];

  static VoiceProvider byId(String id) =>
      all.firstWhere((p) => p.id == id, orElse: () => custom);
}

/// The voice settings, kept in shared preferences. The API key is not
/// here: it is in secure storage, by provider.
class VoiceConfig {
  const VoiceConfig({
    this.engine = VoiceEngine.off,
    this.language = VoiceLanguage.auto,
    this.autoSend = false,
    this.onDevice = false,
    this.provider = 'openai',
    String? url,
    String? model,
    this.prompt = '',
  }) : url = url ?? 'https://api.openai.com/v1',
       model = model ?? 'gpt-4o-transcribe';

  final VoiceEngine engine;
  final VoiceLanguage language;

  /// Send the text as soon as it comes, rather than leave it in the field
  /// to be looked over.
  final bool autoSend;

  /// The phone's recognizer: ask it to keep the sound on the phone. A
  /// wish only: speech_to_text uses an on-device recognizer where
  /// Android has one (12 and later), and otherwise asks the usual one to
  /// prefer offline, which it may not.
  final bool onDevice;

  /// For BYOK: the provider's ID, its API base and the model.
  final String provider;
  final String url;
  final String model;

  /// For BYOK: text given to the model as context, such as words it
  /// should know. Whisper also follows its spelling and style.
  final String prompt;

  VoiceConfig copyWith({
    VoiceEngine? engine,
    VoiceLanguage? language,
    bool? autoSend,
    bool? onDevice,
    String? provider,
    String? url,
    String? model,
    String? prompt,
  }) => VoiceConfig(
    engine: engine ?? this.engine,
    language: language ?? this.language,
    autoSend: autoSend ?? this.autoSend,
    onDevice: onDevice ?? this.onDevice,
    provider: provider ?? this.provider,
    url: url ?? this.url,
    model: model ?? this.model,
    prompt: prompt ?? this.prompt,
  );

  /// With provider p chosen, and its URL and first model.
  VoiceConfig withProvider(VoiceProvider p) => copyWith(
    provider: p.id,
    url: p.id == VoiceProvider.custom.id ? url : p.url,
    model: p.models.firstOrNull ?? model,
  );

  Map<String, dynamic> toJson() => {
    'engine': engine.name,
    'language': language.name,
    'auto_send': autoSend,
    'on_device': onDevice,
    'provider': provider,
    'url': url,
    'model': model,
    'prompt': prompt,
  };

  factory VoiceConfig.fromJson(Map<String, dynamic> j) => VoiceConfig(
    engine: VoiceEngine.values.asNameMap()[j['engine']] ?? VoiceEngine.off,
    language:
        VoiceLanguage.values.asNameMap()[j['language']] ?? VoiceLanguage.auto,
    autoSend: j['auto_send'] as bool? ?? false,
    onDevice: j['on_device'] as bool? ?? false,
    provider: j['provider'] as String? ?? 'openai',
    url: j['url'] as String?,
    model: j['model'] as String?,
    prompt: j['prompt'] as String? ?? '',
  );
}
