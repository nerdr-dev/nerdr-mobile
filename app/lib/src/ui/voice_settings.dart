import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../config.dart';
import '../voice/voice_config.dart';

/// The settings for speech: the engine, the language, and for BYOK the
/// provider and its key. Each change is kept at once.
class VoiceSettings extends StatefulWidget {
  const VoiceSettings({super.key, required this.settings});

  final Settings settings;

  @override
  State<VoiceSettings> createState() => _VoiceSettingsState();
}

class _VoiceSettingsState extends State<VoiceSettings> {
  late VoiceConfig v;
  final url = TextEditingController();
  final model = TextEditingController();
  final prompt = TextEditingController();
  final key = TextEditingController();
  var _keyLoaded = false;

  /// Counts the key loads, so that one which comes back after another
  /// was asked for, as when the provider is changed twice quickly, is
  /// thrown away.
  var _keyLoad = 0;
  var _showKey = false;

  @override
  void initState() {
    super.initState();
    v = widget.settings.voice;
    url.text = v.url;
    model.text = v.model;
    prompt.text = v.prompt;
    _loadKey();
  }

  @override
  void dispose() {
    for (final c in [url, model, prompt, key]) {
      c.dispose();
    }
    super.dispose();
  }

  /// Loads the key of the provider chosen now. Until it has come, the
  /// field is not there to edit.
  Future<void> _loadKey() async {
    final load = ++_keyLoad;
    final provider = v.provider;
    _keyLoaded = false;
    final k = await widget.settings.voiceApiKey(provider);
    if (!mounted || load != _keyLoad || provider != v.provider) return;
    setState(() {
      key.text = k ?? '';
      _keyLoaded = true;
    });
  }

  Future<void> _set(VoiceConfig n) async {
    final providerChanged = n.provider != v.provider;
    setState(() {
      v = n;
      if (providerChanged) {
        // The old provider's key is not shown under the new one's name.
        key.clear();
        unawaited(_loadKey());
      }
    });
    if (url.text != n.url) url.text = n.url;
    if (model.text != n.model) model.text = n.model;
    await widget.settings.setVoice(n);
  }

  @override
  Widget build(BuildContext context) {
    final provider = VoiceProvider.byId(v.provider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DropdownButtonFormField<VoiceEngine>(
          key: const Key('voice-engine'),
          initialValue: v.engine,
          decoration: const InputDecoration(
            labelText: 'Speech to text',
            border: OutlineInputBorder(),
          ),
          items: [
            const DropdownMenuItem(value: VoiceEngine.off, child: Text('Off')),
            DropdownMenuItem(
              value: VoiceEngine.system,
              enabled: Platform.isAndroid || Platform.isIOS,
              child: const Text('The phone\'s recognizer'),
            ),
            const DropdownMenuItem(
              value: VoiceEngine.byok,
              child: Text('A provider, with your own key'),
            ),
          ],
          onChanged: (e) => e == null ? null : _set(v.copyWith(engine: e)),
        ),
        const SizedBox(height: 8),
        Text(switch (v.engine) {
          VoiceEngine.off => 'No microphone button.',
          VoiceEngine.system =>
            'The phone\'s own recognizer. Where the sound goes is up to it: '
                'unless its language is downloaded, it may go to Google (or '
                'Apple, on an iPhone).',
          VoiceEngine.byok =>
            'The sound goes from the phone straight to the provider, with '
                'your key, and nowhere else: not to nerdr or the machine.',
        }, style: Theme.of(context).textTheme.bodySmall),
        if (v.engine != VoiceEngine.off) ...[
          const SizedBox(height: 12),
          DropdownButtonFormField<VoiceLanguage>(
            key: const Key('voice-language'),
            initialValue: v.language,
            decoration: const InputDecoration(
              labelText: 'Language',
              helperText:
                  'Automatic copes best with mixed Norwegian and '
                  'English.',
              border: OutlineInputBorder(),
            ),
            items: [
              for (final l in VoiceLanguage.values)
                DropdownMenuItem(value: l, child: Text(l.label)),
            ],
            onChanged: (l) => l == null ? null : _set(v.copyWith(language: l)),
          ),
          SwitchListTile(
            key: const Key('voice-auto-send'),
            contentPadding: EdgeInsets.zero,
            title: const Text('Send at once'),
            subtitle: const Text(
              'Send what was heard as soon as it comes, rather than leave '
              'it in the field to look over.',
            ),
            value: v.autoSend,
            onChanged: (on) => _set(v.copyWith(autoSend: on)),
          ),
        ],
        if (v.engine == VoiceEngine.system)
          SwitchListTile(
            key: const Key('voice-on-device'),
            contentPadding: EdgeInsets.zero,
            title: const Text('Prefer the phone'),
            subtitle: const Text(
              'Asks the recognizer to keep the sound on the phone. It is a '
              'wish, not a promise: the app cannot tell what the recognizer '
              'does, and where it has nothing on the phone (before Android '
              '12, or without the language downloaded) it may still use '
              'the network. To be sure, use a provider you trust, or none.',
            ),
            value: v.onDevice,
            onChanged: (on) => _set(v.copyWith(onDevice: on)),
          ),
        if (v.engine == VoiceEngine.byok) ...[
          const SizedBox(height: 4),
          Wrap(
            spacing: 8,
            children: [
              for (final p in VoiceProvider.all)
                ChoiceChip(
                  label: Text(p.label),
                  selected: p.id == provider.id,
                  onSelected: (_) => _set(v.withProvider(p)),
                ),
            ],
          ),
          const SizedBox(height: 12),
          _field(
            url,
            'URL',
            const Key('voice-url'),
            hint: 'https://api.example.com/v1',
            helper: plainHttp(v.url)
                ? 'Not https: the key and what you say go unencrypted. Use '
                      'it only on a private network, such as Tailscale.'
                : null,
            onChanged: (s) => _set(v.copyWith(url: s.trim())),
          ),
          if (provider.models.isEmpty)
            _field(
              model,
              'Model',
              const Key('voice-model'),
              onChanged: (s) => _set(v.copyWith(model: s.trim())),
            )
          else
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: DropdownButtonFormField<String>(
                key: ValueKey('voice-model-${provider.id}'),
                initialValue: provider.models.contains(v.model)
                    ? v.model
                    : provider.models.first,
                decoration: const InputDecoration(
                  labelText: 'Model',
                  border: OutlineInputBorder(),
                ),
                items: [
                  for (final m in provider.models)
                    DropdownMenuItem(value: m, child: Text(m)),
                ],
                onChanged: (m) => m == null ? null : _set(v.copyWith(model: m)),
              ),
            ),
          if (!_keyLoaded)
            const LinearProgressIndicator()
          else
            _field(
              key,
              'API key for ${provider.label}',
              const Key('voice-key'),
              obscure: !_showKey,
              hint: 'kept in the phone\'s secure storage',
              suffix: IconButton(
                icon: Icon(_showKey ? Icons.visibility_off : Icons.visibility),
                tooltip: _showKey ? 'Hide the key' : 'Show the key',
                onPressed: () => setState(() => _showKey = !_showKey),
              ),
              onChanged: (s) => widget.settings.setVoiceApiKey(provider.id, s),
            ),
          _field(
            prompt,
            'Words it should know',
            const Key('voice-prompt'),
            hint: 'nerdr, Flutter, pull request, CI',
            helper:
                'Sent with the sound as context; it also follows its '
                'spelling, so write it in Nynorsk to get Nynorsk.',
            onChanged: (s) => _set(v.copyWith(prompt: s)),
          ),
        ],
      ],
    );
  }

  Widget _field(
    TextEditingController c,
    String label,
    Key k, {
    String? hint,
    String? helper,
    bool obscure = false,
    Widget? suffix,
    required ValueChanged<String> onChanged,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: TextField(
      key: k,
      controller: c,
      autocorrect: false,
      enableSuggestions: !obscure,
      obscureText: obscure,
      onChanged: onChanged,
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        helperText: helper,
        helperMaxLines: 3,
        suffixIcon: suffix,
        border: const OutlineInputBorder(),
      ),
    ),
  );
}

/// Whether url is plain http to another machine: the API key and the sound
/// would go there unencrypted.
bool plainHttp(String url) {
  final u = Uri.tryParse(url.trim());
  if (u == null || u.scheme != 'http') return false;
  return !const {'localhost', '127.0.0.1', '::1'}.contains(u.host);
}
