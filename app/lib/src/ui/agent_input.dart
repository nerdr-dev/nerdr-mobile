import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../voice/dictation.dart';
import 'common.dart';

/// The field on an agent's screen, with its buttons: speak, type it in
/// now, and send as a message.
class AgentInput extends StatefulWidget {
  const AgentInput({
    super.key,
    required this.controller,
    required this.sending,
    required this.canSend,
    required this.blocked,
    required this.speech,
    required this.dictation,
    required this.onSpoken,
    required this.onSend,
    required this.onType,
    this.onAttach,
    this.attaching,
  });

  final TextEditingController controller;
  final bool sending, canSend, blocked;

  /// Whether the microphone button is shown.
  final bool speech;

  /// Makes the dictation for each time the button is used.
  final DictationFactory dictation;

  /// Given what was heard, once it is in the field and not empty.
  final Future<void> Function(String text) onSpoken;
  final VoidCallback onSend, onType;

  /// Picks files to send to the machine, images only with image; null
  /// when files cannot be sent there.
  final void Function({required bool image})? onAttach;

  /// How much of the files being sent is sent, from 0 to 1; null when
  /// none are.
  final double? attaching;

  @override
  State<AgentInput> createState() => _AgentInputState();
}

class _AgentInputState extends State<AgentInput> {
  late final VoiceController voice = VoiceController(widget.dictation);

  /// What the field held when listening began, which the speech is put
  /// after.
  var _before = '';

  TextEditingController get input => widget.controller;

  @override
  void dispose() {
    voice.dispose();
    super.dispose();
  }

  void _show(String spoken) {
    if (!mounted) return;
    final t = spoken.trim();
    final sep =
        _before.isEmpty ||
            _before.endsWith(' ') ||
            _before.endsWith('\n') ||
            t.isEmpty
        ? ''
        : ' ';
    final all = '$_before$sep$t';
    input.value = TextEditingValue(
      text: all,
      selection: TextSelection.collapsed(offset: all.length),
    );
  }

  Future<void> _listen() async {
    _before = input.text;
    try {
      await voice.start(_show);
    } catch (e) {
      if (mounted) showError(context, '$e');
    }
  }

  Future<void> _heard() async {
    final String? t;
    try {
      t = await voice.finish();
    } catch (e) {
      if (!mounted) return;
      _show('');
      showError(context, '$e');
      return;
    }
    if (t == null || !mounted) return;
    _show(t);
    if (t.isEmpty) {
      showError(context, 'Nothing was heard.');
      return;
    }
    await widget.onSpoken(t);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: voice,
      builder: (context, _) {
        // While it listens or transcribes, the field and the buttons
        // wait: what was heard would overwrite what was typed, or bring
        // back what was sent.
        final busy = voice.state != VoiceState.idle;
        return SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(8, 4, 4, 4),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(
                  child: TextField(
                    controller: input,
                    readOnly: busy,
                    minLines: 1,
                    maxLines: 5,
                    textInputAction: TextInputAction.newline,
                    decoration: InputDecoration(
                      prefixIcon: widget.onAttach == null
                          ? null
                          : _AttachButton(
                              progress: widget.attaching,
                              enabled: !busy && !widget.sending,
                              onAttach: widget.onAttach!,
                            ),
                      hintText: voice.state == VoiceState.listening
                          ? 'Listening…'
                          : widget.canSend && !widget.blocked
                          ? 'Message'
                          : 'Type',
                      border: const OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ),
                // What is heard would take the place of the paths the
                // files being sent put in the field.
                if (widget.speech && widget.attaching == null)
                  _MicButton(voice: voice, onListen: _listen, onHeard: _heard),
                IconButton(
                  icon: const Icon(Icons.keyboard_return),
                  tooltip: 'Type it in now, with enter',
                  onPressed: widget.sending || busy ? null : widget.onType,
                ),
                if (widget.canSend)
                  IconButton.filled(
                    icon: const Icon(Icons.send),
                    tooltip: 'Send as a message, typed in at its prompt',
                    onPressed: widget.sending || busy ? null : widget.onSend,
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// Sends an image or another file to the machine, for the agent to
/// read: what it is kept as there goes in the field.
class _AttachButton extends StatelessWidget {
  const _AttachButton({
    required this.progress,
    required this.enabled,
    required this.onAttach,
  });

  final double? progress;
  final bool enabled;
  final void Function({required bool image}) onAttach;

  @override
  Widget build(BuildContext context) {
    if (progress case final p?) {
      return Padding(
        padding: const EdgeInsets.all(12),
        child: SizedBox.square(
          dimension: 20,
          child: CircularProgressIndicator(
            value: p > 0 ? p : null,
            strokeWidth: 2.5,
            semanticsLabel: 'Sending the file',
          ),
        ),
      );
    }
    return PopupMenuButton<bool>(
      icon: const Icon(Icons.attach_file),
      tooltip: 'Attach an image or a file',
      enabled: enabled,
      onSelected: (image) => onAttach(image: image),
      itemBuilder: (_) => const [
        PopupMenuItem(
          value: true,
          child: ListTile(
            leading: Icon(Icons.image_outlined),
            title: Text('Image'),
          ),
        ),
        PopupMenuItem(
          value: false,
          child: ListTile(
            leading: Icon(Icons.insert_drive_file_outlined),
            title: Text('File'),
          ),
        ),
      ],
    );
  }
}

/// Hold to speak, and let go to stop; or tap to start, and tap again to
/// stop.
class _MicButton extends StatefulWidget {
  const _MicButton({
    required this.voice,
    required this.onListen,
    required this.onHeard,
  });

  final VoiceController voice;
  final VoidCallback onListen, onHeard;

  @override
  State<_MicButton> createState() => _MicButtonState();
}

class _MicButtonState extends State<_MicButton> {
  /// Held longer than this, letting go stops; shorter, it was a tap.
  static const hold = Duration(milliseconds: 400);

  /// When the pointer went down, by the events' own clock.
  Duration? _down;
  var _wasListening = false;

  /// A touch was handled by the pointer events, so the button's own
  /// press, which follows it, is not handled again. Presses that come
  /// with no touch, from TalkBack, VoiceOver or a keyboard, toggle.
  var _touched = false;

  void _press() {
    if (_touched) {
      _touched = false;
      return;
    }
    switch (widget.voice.state) {
      case VoiceState.idle:
        widget.onListen();
      case VoiceState.listening:
        widget.onHeard();
      case VoiceState.working:
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Listener(
      // The state is read when the pointer moves, not when built.
      onPointerDown: (e) {
        _touched = true;
        _down = e.timeStamp;
        final state = widget.voice.state;
        _wasListening = state == VoiceState.listening;
        if (state == VoiceState.idle) widget.onListen();
      },
      onPointerUp: (e) {
        final held = _down != null && e.timeStamp - _down! >= hold;
        _down = null;
        // The press, if it comes, comes in this same event; after it, a
        // press is not from a touch.
        scheduleMicrotask(() => _touched = false);
        if (widget.voice.state != VoiceState.listening) return;
        if (_wasListening || held) widget.onHeard();
      },
      onPointerCancel: (_) {
        _down = null;
        scheduleMicrotask(() => _touched = false);
      },
      child: switch (widget.voice.state) {
        VoiceState.idle => IconButton(
          icon: const Icon(Icons.mic_none),
          tooltip: 'Speak: hold, or tap to start and to stop',
          onPressed: _press,
        ),
        VoiceState.listening => IconButton.filled(
          style: IconButton.styleFrom(
            backgroundColor: cs.error,
            foregroundColor: cs.onError,
          ),
          icon: const Icon(Icons.mic),
          tooltip: 'Stop listening',
          onPressed: _press,
        ),
        VoiceState.working => const Padding(
          padding: EdgeInsets.all(12),
          child: SizedBox.square(
            dimension: 24,
            child: CircularProgressIndicator(
              strokeWidth: 2.5,
              semanticsLabel: 'Turning the speech into text',
            ),
          ),
        ),
      },
    );
  }
}
