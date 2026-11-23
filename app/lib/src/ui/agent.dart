import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../app.dart';
import '../protocol/models.dart';
import '../hub.dart';
import '../session.dart';
import '../voice/dictation.dart';
import '../voice/voice_config.dart';
import 'agent_input.dart';
import 'common.dart';
import 'preview.dart';
import 'tab.dart';
import 'tab_actions.dart';
import 'tab_strip.dart';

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
    required this.place,
    this.agentId,
    this.terminal,
    this.tabId,
  }) : assert(agentId != null || terminal != null);

  final String place;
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

  late final Hub hub;
  late final DictationFactory _dictation;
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
    hub = scope.hub;
    _dictation = () => dictationFor(scope.settings);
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
    input.dispose();
    scroll.dispose();
    across.dispose();
    super.dispose();
  }

  /// Counts as the user looking at the agent: a done agent goes idle, and
  /// its notification away.
  void _seen() {
    if (widget.agentId case final id?) {
      hub.request(widget.place, 'seen', {'agent': id}).catchError((_) => null);
    }
  }

  Future<void> _read() async {
    if (_reading ||
        !_visible ||
        hub.sessionOf(widget.place)?.link != Link.connected) {
      return;
    }
    _reading = true;
    try {
      final res = await hub.request(widget.place, 'read', {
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
      () => hub.request(widget.place, 'type', {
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
            () => hub.request(widget.place, 'type', {
              'target': target,
              'text': t,
              'keys': ['enter'],
            }),
          )
        : await attempt(
            context,
            () =>
                hub.request(widget.place, 'send', {'agent': target, 'text': t}),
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

  /// With Send at once, what was heard is sent as the buttons would: as a
  /// message, or typed in with enter when the agent asks something or it
  /// is a terminal.
  Future<void> _spoken(String text) async {
    if (!AppScope.of(context).settings.voice.autoSend) return;
    final f = hub.folders[widget.place];
    final blocked =
        widget.agentId != null &&
        f?.find(widget.agentId!)?.agent.state == AgentStates.blocked;
    await _submit(now: widget.agentId == null || blocked);
  }

  @override
  Widget build(BuildContext context) {
    final speech =
        AppScope.of(context).settings.voice.engine != VoiceEngine.off;
    return ListenableBuilder(
      listenable: hub,
      builder: (context, _) {
        final f = hub.folders[widget.place];
        final ta = widget.agentId == null ? null : f?.find(widget.agentId!);
        final agent = ta?.agent;
        final title = agent != null
            ? '${ta!.tab.name}  ${agent.label}'
            : widget.terminal?.name ?? 'Agent';
        final look = agent == null ? null : agentLook(context, agent.state);
        final blocked = agent?.state == AgentStates.blocked;
        final tabId = ta?.tab.id ?? widget.tabId;
        final tab = f?.tab(tabId ?? '');
        return Scaffold(
          appBar: AppBar(
            bottom: PaneStrip.shows(tab)
                ? PaneStrip(
                    place: widget.place,
                    tab: tab!,
                    agentId: widget.agentId,
                    terminalId: widget.terminal?.id,
                  )
                : null,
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
              LinkChip.of(hub.sessionOf(widget.place)),
              NeedsYouButton(
                hub: hub,
                place: widget.place,
                tabId: tabId,
                agentId: widget.agentId,
              ),
              _menu(context, tab),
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
              AgentInput(
                controller: input,
                sending: _sending,
                canSend: widget.agentId != null,
                blocked: blocked,
                speech: speech,
                dictation: _dictation,
                onSpoken: _spoken,
                onSend: () => _submit(now: false),
                onType: () => _submit(now: true),
              ),
            ],
          ),
        );
      },
    );
  }

  /// What can be done from here: what the tab's screen offers, and how
  /// the screen is shown.
  Widget _menu(BuildContext context, NerdrTab? tab) {
    TabActions actions() =>
        TabActions(context, widget.place, tab!, replace: true);
    return PopupMenuButton<String>(
      onSelected: (v) => switch (v) {
        'terminal' => actions().newTerminal(),
        'agent' => actions().newAgent(),
        'review' => actions().review(),
        'preview' => pickPreview(context, widget.place, tab!),
        'tab' => Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => TabScreen(place: widget.place, tabId: tab!.id),
          ),
        ),
        _ => setState(() => _wrap = !_wrap),
      },
      itemBuilder: (_) => [
        PopupMenuItem(
          value: 'terminal',
          enabled: tab != null,
          child: const ListTile(
            leading: Icon(Icons.terminal),
            title: Text('New terminal'),
          ),
        ),
        PopupMenuItem(
          value: 'agent',
          enabled: tab != null,
          child: const ListTile(
            leading: Icon(Icons.smart_toy_outlined),
            title: Text('New agent…'),
          ),
        ),
        PopupMenuItem(
          value: 'review',
          enabled: tab != null,
          child: const ListTile(
            leading: Icon(Icons.rate_review_outlined),
            title: Text('Code review…'),
          ),
        ),
        PopupMenuItem(
          value: 'preview',
          enabled: tab != null && hub.canPreview(widget.place),
          child: const ListTile(
            leading: Icon(Icons.public),
            title: Text('Preview…'),
          ),
        ),
        const PopupMenuDivider(),
        PopupMenuItem(
          value: 'tab',
          enabled: tab != null,
          child: const ListTile(
            leading: Icon(Icons.info_outline),
            title: Text('The tab'),
          ),
        ),
        PopupMenuItem(
          value: 'wrap',
          child: ListTile(
            leading: Icon(_wrap ? Icons.wrap_text : Icons.notes),
            title: Text(_wrap ? 'Do not wrap lines' : 'Wrap lines'),
          ),
        ),
      ],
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
