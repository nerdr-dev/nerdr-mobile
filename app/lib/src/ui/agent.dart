import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../app.dart';
import '../protocol/models.dart';
import '../session.dart';
import '../voice/dictation.dart';
import '../voice/voice_config.dart';
import 'common.dart';

/// The keys offered for answering what an agent asks on its screen, as
/// nerdr's `type` names them, with how they are shown.
const answerKeys = [
  ('1', '1'),
  ('2', '2'),
  ('3', '3'),
  ('enter', 'Enter'),
  ('esc', 'Esc'),
  ('up', '↑'),
  ('down', '↓'),
  ('left', '←'),
  ('right', '→'),
  ('tab', 'Tab'),
  ('shift-tab', '⇧Tab'),
  ('y', 'y'),
  ('n', 'n'),
  ('space', 'Space'),
  ('backspace', '⌫'),
  ('ctrl-c', 'Ctrl-C'),
];

/// What an agent, or a terminal, shows, and the means to answer it.
class AgentScreen extends StatefulWidget {
  const AgentScreen({
    super.key,
    required this.folder,
    this.agentId,
    this.terminal,
    this.tabId,
  }) : assert(agentId != null || terminal != null);

  final String folder;
  final String? agentId;
  final Terminal? terminal;
  final String? tabId;

  @override
  State<AgentScreen> createState() => _AgentScreenState();
}

class _AgentScreenState extends State<AgentScreen> with WidgetsBindingObserver {
  /// How often the screen is read: nerdr's API has no event for it.
  static const every = Duration(milliseconds: 1000);
  static const lines = 150;

  late final Session session;
  late final VoiceController voice;
  final input = TextEditingController();
  final scroll = ScrollController();
  final across = ScrollController();
  Timer? _timer;
  String? text;
  String? error;
  var _reading = false;
  var _sending = false;
  var _follow = true;
  var _wrap = false;
  var _visible = true;

  String get target => widget.agentId ?? widget.terminal!.id;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final scope = AppScope.of(context);
    session = scope.session;
    voice = VoiceController(() => dictationFor(scope.settings));
    scroll.addListener(() {
      if (!scroll.hasClients) return;
      _follow = scroll.position.pixels >= scroll.position.maxScrollExtent - 24;
    });
    _seen();
    _read();
    _timer = Timer.periodic(every, (_) => _read());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _visible = state == AppLifecycleState.resumed;
    if (_visible) {
      _seen();
      _read();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    voice.dispose();
    input.dispose();
    scroll.dispose();
    across.dispose();
    super.dispose();
  }

  /// Counts as the user looking at the agent: a done agent goes idle, and
  /// its notification away.
  void _seen() {
    if (widget.agentId case final id?) {
      session
          .request(widget.folder, 'seen', {'agent': id})
          .catchError((_) => null);
    }
  }

  Future<void> _read() async {
    if (_reading || !_visible || session.link != Link.connected) return;
    _reading = true;
    try {
      final res = await session.request(widget.folder, 'read', {
        'target': target,
        'lines': lines,
      });
      final t = (res as Map?)?['text'] as String? ?? '';
      if (!mounted) return;
      if (t != text || error != null) {
        setState(() {
          text = t;
          error = null;
        });
        if (_follow) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (scroll.hasClients) {
              scroll.jumpTo(scroll.position.maxScrollExtent);
            }
          });
        }
      }
    } catch (e) {
      if (mounted) setState(() => error = '$e');
    } finally {
      _reading = false;
    }
  }

  Future<void> _type({String? text, List<String> keys = const []}) async {
    await attempt(
      context,
      () => session.request(widget.folder, 'type', {
        'target': target,
        'text': ?text,
        if (keys.isNotEmpty) 'keys': keys,
      }),
    );
    _follow = true;
    unawaited(Future.delayed(const Duration(milliseconds: 200), _read));
  }

  Future<void> _submit({required bool now}) async {
    final t = input.text;
    if (t.trim().isEmpty || _sending) return;
    setState(() => _sending = true);
    final ok = now
        ? await attempt(
            context,
            () => session.request(widget.folder, 'type', {
              'target': target,
              'text': t,
              'keys': ['enter'],
            }),
          )
        : await attempt(
            context,
            () => session.request(widget.folder, 'send', {
              'agent': target,
              'text': t,
            }),
          );
    if (!mounted) return;
    setState(() => _sending = false);
    if (ok) {
      input.clear();
      if (!now) {
        showError(
          context,
          'Sent: it is typed in once the agent is at its prompt.',
        );
      }
    }
  }

  /// What the field held when listening began, which the speech is put
  /// after.
  var _before = '';

  void _show(String spoken) {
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
      _show('');
      if (mounted) showError(context, '$e');
      return;
    }
    if (t == null || !mounted) return;
    _show(t);
    if (t.isEmpty) {
      showError(context, 'Nothing was heard.');
      return;
    }
    if (AppScope.of(context).settings.voice.autoSend) {
      final f = session.folders[widget.folder];
      final blocked =
          widget.agentId != null &&
          f?.find(widget.agentId!)?.agent.state == AgentStates.blocked;
      await _submit(now: widget.agentId == null || blocked);
    }
  }

  @override
  Widget build(BuildContext context) {
    final speech =
        AppScope.of(context).settings.voice.engine != VoiceEngine.off;
    return ListenableBuilder(
      listenable: session,
      builder: (context, _) {
        final f = session.folders[widget.folder];
        final ta = widget.agentId == null ? null : f?.find(widget.agentId!);
        final agent = ta?.agent;
        final title = agent != null
            ? '${ta!.tab.name}  ${agent.label}'
            : widget.terminal?.name ?? 'Agent';
        final look = agent == null ? null : agentLook(context, agent.state);
        final blocked = agent?.state == AgentStates.blocked;
        return Scaffold(
          appBar: AppBar(
            title: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, overflow: TextOverflow.ellipsis),
                if (look != null)
                  Text(
                    look.text +
                        (agent!.messagesWaiting > 0
                            ? ', ${agent.messagesWaiting} message${agent.messagesWaiting == 1 ? '' : 's'} waiting'
                            : ''),
                    style: Theme.of(context).textTheme.bodySmall
                        ?.copyWith(color: look.color),
                  ),
              ],
            ),
            actions: [
              IconButton(
                icon: Icon(_wrap ? Icons.wrap_text : Icons.notes),
                tooltip: _wrap ? 'Do not wrap lines' : 'Wrap lines',
                onPressed: () => setState(() => _wrap = !_wrap),
              ),
              LinkChip(session),
            ],
          ),
          body: Column(
            children: [
              if (error != null)
                MaterialBanner(
                  content: Text(error!),
                  actions: [
                    TextButton(onPressed: _read, child: const Text('Again')),
                  ],
                ),
              Expanded(child: _screen(context)),
              _Keys(
                onKey: (k) => _type(keys: [k]),
                highlight: blocked,
              ),
              _Input(
                controller: input,
                sending: _sending,
                canSend: widget.agentId != null,
                blocked: blocked,
                voice: speech ? voice : null,
                onListen: _listen,
                onHeard: _heard,
                onSend: () => _submit(now: false),
                onType: () => _submit(now: true),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _screen(BuildContext context) {
    final t = text;
    if (t == null) return const Center(child: CircularProgressIndicator());
    final style = TextStyle(
      fontFamily: 'monospace',
      fontFamilyFallback: const ['Courier', 'Menlo', 'RobotoMono'],
      fontSize: 11.5,
      height: 1.25,
      color: Theme.of(context).colorScheme.onSurface,
    );
    final body = SelectableText(t, style: style);
    return Container(
      color: Theme.of(context).colorScheme.surfaceContainerLowest,
      width: double.infinity,
      child: Scrollbar(
        controller: scroll,
        child: SingleChildScrollView(
          controller: scroll,
          padding: const EdgeInsets.all(8),
          child: _wrap
              ? body
              : SingleChildScrollView(
                  controller: across,
                  scrollDirection: Axis.horizontal,
                  child: body,
                ),
        ),
      ),
    );
  }
}

class _Keys extends StatelessWidget {
  const _Keys({required this.onKey, required this.highlight});

  final void Function(String key) onKey;
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      color: highlight ? cs.errorContainer : cs.surfaceContainer,
      height: 48,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
        children: [
          for (final (key, label) in answerKeys)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 2),
              child: ActionChip(
                label: Text(label),
                visualDensity: VisualDensity.compact,
                onPressed: () => onKey(key),
              ),
            ),
        ],
      ),
    );
  }
}

class _Input extends StatelessWidget {
  const _Input({
    required this.controller,
    required this.sending,
    required this.canSend,
    required this.blocked,
    required this.voice,
    required this.onListen,
    required this.onHeard,
    required this.onSend,
    required this.onType,
  });

  final TextEditingController controller;
  final bool sending, canSend, blocked;

  /// Null when speech is off.
  final VoiceController? voice;
  final VoidCallback onListen, onHeard, onSend, onType;

  @override
  Widget build(BuildContext context) {
    final field = SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 4, 4, 4),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(
              child: TextField(
                controller: controller,
                minLines: 1,
                maxLines: 5,
                textInputAction: TextInputAction.newline,
                decoration: InputDecoration(
                  hintText: voice?.state == VoiceState.listening
                      ? 'Listening…'
                      : canSend && !blocked
                      ? 'Message'
                      : 'Type',
                  border: const OutlineInputBorder(),
                  isDense: true,
                ),
              ),
            ),
            if (voice case final v?)
              _MicButton(voice: v, onListen: onListen, onHeard: onHeard),
            IconButton(
              icon: const Icon(Icons.keyboard_return),
              tooltip: 'Type it in now, with enter',
              onPressed: sending ? null : onType,
            ),
            if (canSend)
              IconButton.filled(
                icon: const Icon(Icons.send),
                tooltip: 'Send as a message, typed in at its prompt',
                onPressed: sending ? null : onSend,
              ),
          ],
        ),
      ),
    );
    final v = voice;
    if (v == null) return field;
    return ListenableBuilder(listenable: v, builder: (_, _) => field);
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

  DateTime? _down;
  var _wasListening = false;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final state = widget.voice.state;
    return Listener(
      onPointerDown: (_) {
        _down = DateTime.now();
        _wasListening = state == VoiceState.listening;
        if (state == VoiceState.idle) widget.onListen();
      },
      onPointerUp: (_) {
        final held = _down != null && DateTime.now().difference(_down!) >= hold;
        _down = null;
        if (widget.voice.state != VoiceState.listening) return;
        if (_wasListening || held) widget.onHeard();
      },
      onPointerCancel: (_) => _down = null,
      child: switch (state) {
        VoiceState.idle => IconButton(
          icon: const Icon(Icons.mic_none),
          tooltip: 'Speak: hold, or tap to start and to stop',
          onPressed: () {},
        ),
        VoiceState.listening => IconButton.filled(
          style: IconButton.styleFrom(
            backgroundColor: cs.error,
            foregroundColor: cs.onError,
          ),
          icon: const Icon(Icons.mic),
          tooltip: 'Stop listening',
          onPressed: () {},
        ),
        VoiceState.working => const Padding(
          padding: EdgeInsets.all(12),
          child: SizedBox.square(
            dimension: 24,
            child: CircularProgressIndicator(strokeWidth: 2.5),
          ),
        ),
      },
    );
  }
}
