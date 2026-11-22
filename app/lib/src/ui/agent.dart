import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../app.dart';
import '../protocol/models.dart';
import '../session.dart';
import 'common.dart';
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
    session = AppScope.of(context).session;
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

  @override
  Widget build(BuildContext context) {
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
        final tabId = ta?.tab.id ?? widget.tabId;
        return Scaffold(
          appBar: AppBar(
            bottom: f == null || f.tabs.isEmpty
                ? null
                : TabStrip(
                    folder: f,
                    tabId: tabId,
                    agentId: widget.agentId,
                    many: (f.tab(tabId ?? '')?.agents.length ?? 0) > 1,
                  ),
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
    required this.onSend,
    required this.onType,
  });

  final TextEditingController controller;
  final bool sending, canSend, blocked;
  final VoidCallback onSend, onType;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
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
                  hintText: canSend && !blocked ? 'Message' : 'Type',
                  border: const OutlineInputBorder(),
                  isDense: true,
                ),
              ),
            ),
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
  }
}
