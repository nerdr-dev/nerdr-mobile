import 'dart:async';
import 'dart:math';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../app.dart';
import '../protocol/client.dart';
import '../protocol/models.dart';
import '../hub.dart';
import '../session.dart';
import '../upload.dart';
import '../voice/dictation.dart';
import '../voice/voice_config.dart';
import 'agent_input.dart';
import 'common.dart';
import 'preview.dart';
import 'spinoff.dart';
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

  /// How often nerdr is told again that the screen is still shown here:
  /// a claim on the pane's size that is not renewed lapses in nerdr.
  static const viewEvery = Duration(seconds: 20);

  /// The text of the screen, its size in cells measured from.
  static const fontSize = 11.5, lineHeight = 1.25, padding = 8.0;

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

  /// How much of the files being attached is sent; null when none are.
  double? _attaching;
  var _picking = false;
  var _follow = true;
  var _wrap = false;
  var _visible = true;

  /// Whether the program keeps its history itself, on the alternate
  /// screen, and takes the wheel: a swipe past the end of the text then
  /// scrolls it, with `scroll`. False too with a nerdr without `scroll`.
  var _wheel = false, _noScroll = false;

  /// What a swipe past the end has moved, in pixels, not yet sent as
  /// wheel steps (up positive); whether a `scroll` is on its way; and
  /// until when the screen says it scrolls the agent's own view.
  var _swiped = 0.0, _scrollOnWay = false, _scrolling = false;
  Timer? _scrolled;

  /// Whether the swipe going on has gone past the end; and the fling a
  /// swipe past the end left behind, sent on as wheel steps as it slows.
  var _pastEnd = false;
  Timer? _fling;

  /// Whether a read came while one was on its way, to be done after it.
  var _readAgain = false;

  /// The screen's size in cells, as laid out now; and the size claimed
  /// in nerdr, from when `view` is sent, until `unview` is or it fails.
  (int, int)? _cells, _claimed;

  /// Counts the claims and lets go sent, so that the answer to an older
  /// one does not undo what came after it.
  var _claims = 0;

  /// Whether this nerdr has no `view`; and whether a page is over this one.
  var _noView = false, _covered = false;

  /// The nerdr reached at the last tick: the connection, and the nerdr
  /// it reaches; null when not reached.
  Object? _reached;
  Timer? _viewTimer, _viewSoon;
  Animation<double>? _over;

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
    _reached = _nerdr();
    _seen();
    _read();
    _timer = Timer.periodic(every, (_) => _tick());
    _viewTimer = Timer.periodic(viewEvery, (_) => _view(renew: true));
  }

  /// Follows whether a page is pushed over this one: its own route's
  /// secondary animation, which a dialog or menu over it leaves alone.
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final over = ModalRoute.of(context)?.secondaryAnimation;
    if (over == _over) return;
    _over?.removeStatusListener(_coveredChanged);
    _over = over?..addStatusListener(_coveredChanged);
  }

  void _coveredChanged(AnimationStatus status) {
    final covered = status == AnimationStatus.completed;
    if (covered == _covered) return;
    _covered = covered;
    _view();
  }

  /// The nerdr reached now, as told apart from one reached before: over
  /// another connection, or another run or version of it.
  Object? _nerdr() {
    final s = hub.sessionOf(widget.place), f = hub.folders[widget.place];
    if (s?.link != Link.connected || f == null || !f.running) return null;
    return (s!.client, f.nerdr);
  }

  void _tick() {
    _read();
    // Another nerdr, or another connection to it, has not the claim, and
    // perhaps has view.
    final now = _nerdr();
    if (now != null && now != _reached) {
      _noView = false;
      _view(renew: true);
    }
    _reached = now;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final was = _visible;
    _visible = state == AppLifecycleState.resumed;
    if (_visible) {
      _seen();
      _read();
    }
    if (was != _visible) _view();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    _viewTimer?.cancel();
    _viewSoon?.cancel();
    _scrolled?.cancel();
    _fling?.cancel();
    _over?.removeStatusListener(_coveredChanged);
    _visible = false;
    _view();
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
    if (_reading) {
      _readAgain = true;
      return;
    }
    if (!_visible || hub.sessionOf(widget.place)?.link != Link.connected) {
      return;
    }
    _reading = true;
    try {
      final res = await hub.request(widget.place, 'read', {
        'target': target,
        'lines': lines,
      });
      final map = res as Map?;
      final t = map?['text'] as String? ?? '';
      // Told on every read: the program goes to the alternate screen and
      // back with the text unchanged. A nerdr without them says neither.
      final wheel = !_noScroll && map?['alt'] == true && map?['wheel'] == true;
      if (!mounted) return;
      if (wheel != _wheel) setState(() => _wheel = wheel);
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
      if (_readAgain) {
        _readAgain = false;
        unawaited(_read());
      }
    }
  }

  /// A swipe past the top or the bottom of the text, overscroll pixels
  /// of it (negative past the top): with a program that keeps its own
  /// history, it scrolls that, [stepsPerLine] wheel steps for each line
  /// swiped; and a swipe let go of fast goes on, slowing, as a fling does.
  bool _scrollNotified(ScrollNotification n) {
    if (!_wheel || n.metrics.axis != Axis.vertical) return false;
    if (n is ScrollStartNotification && n.dragDetails != null) {
      _pastEnd = false;
    } else if (n is OverscrollNotification && n.dragDetails != null) {
      _pastEnd = true;
      _swiped -= n.overscroll;
      _sendScroll();
    } else if (n is ScrollEndNotification && _pastEnd) {
      _pastEnd = false;
      final v = n.dragDetails?.primaryVelocity ?? 0;
      if (v.abs() > 50) _startFling(v);
    }
    return false;
  }

  /// Goes on with a swipe let go of at [velocity] pixels a second (down
  /// positive), as the text would go on scrolling, until it stops.
  void _startFling(double velocity) {
    _fling?.cancel();
    final sim = ClampingScrollSimulation(position: 0, velocity: velocity);
    final watch = Stopwatch()..start();
    var at = 0.0;
    _fling = Timer.periodic(const Duration(milliseconds: 16), (t) {
      final s = watch.elapsedMicroseconds / 1e6;
      final x = sim.x(s);
      _swiped += x - at;
      at = x;
      if (sim.isDone(s) || !mounted || !_wheel) t.cancel();
      if (mounted) _sendScroll();
    });
  }

  /// A finger put down stops a fling, and what it had yet to send.
  void _stopFling(PointerDownEvent _) {
    if (_fling?.isActive ?? false) {
      _fling!.cancel();
      _swiped = 0;
    }
  }

  /// Sends what was swiped as whole wheel steps, one `scroll` at a time:
  /// what is swiped meanwhile goes with the next.
  Future<void> _sendScroll() async {
    final line = _lineHeight / stepsPerLine;
    final steps = (_swiped / line).truncate().clamp(-scrollMax, scrollMax);
    if (_scrollOnWay || steps == 0) return;
    _swiped -= steps * line;
    _scrollOnWay = true;
    _scrolled?.cancel();
    if (!_scrolling) setState(() => _scrolling = true);
    try {
      await hub.request(widget.place, 'scroll', {
        'target': target,
        'lines': steps,
      });
      unawaited(_read());
    } catch (e) {
      // Not to be scrolled after all: until a read says it is again.
      if ('$e'.contains('no op')) _noScroll = true;
      _swiped = 0;
      if (mounted) setState(() => _wheel = false);
    } finally {
      _scrollOnWay = false;
    }
    if (!mounted) return;
    _scrolled = Timer(const Duration(milliseconds: 800), () {
      if (mounted) setState(() => _scrolling = false);
    });
    if (_wheel) unawaited(_sendScroll());
  }

  /// The most wheel steps sent at once.
  static const scrollMax = 40;

  /// The wheel steps sent for a line's height swiped: a step scrolls the
  /// agent by a line, and one to one it took swipe after swipe to get far.
  static const stepsPerLine = 2;

  /// The height of a line of the screen, as last laid out.
  var _lineHeight = fontSize * lineHeight;

  /// Brings the claim on the pane's size in nerdr in line with the
  /// screen: shown here, it claims [_cells], so that the program draws for
  /// it while this is the screen last used; left, under another page or
  /// in the background, it lets go. renew claims again what is claimed,
  /// to keep it from lapsing, or what failed to be. An older nerdr has no
  /// `view`: then the screen is shown in the size the pane has.
  void _view({bool renew = false}) {
    if (_noView) return;
    if (!_visible || _covered || !mounted) {
      if (_claimed == null) return;
      _claimed = null;
      _claims++;
      hub
          .request(widget.place, 'unview', {'target': target})
          .catchError((_) => null);
      return;
    }
    final cells = _cells;
    if (cells == null ||
        (!renew && cells == _claimed) ||
        hub.sessionOf(widget.place)?.link != Link.connected) {
      return;
    }
    // Claimed from now: a let go sent before the answer comes must be
    // sent all the same, as nerdr may have taken the size already.
    final fresh = cells != _claimed;
    _claimed = cells;
    final claim = ++_claims;
    if (fresh) _follow = true;
    hub
        .request(widget.place, 'view', {
          'target': target,
          'cols': cells.$1,
          'rows': cells.$2,
        })
        .catchError((Object e) {
          if ('$e'.contains('no op')) _noView = true;
          // Not claimed after all, unless something came after it: the
          // next renew tries again.
          if (claim == _claims) _claimed = null;
          return null;
        });
  }

  /// The size in cells of a screen of width × height, keyboard what the
  /// keyboard takes of it, counted in so that it opening does not
  /// shrink the pane. The Scaffold takes the keyboard out of the
  /// MediaQuery under it, so it is read above.
  (int, int) _measure(
    BuildContext context,
    double width,
    double height,
    double keyboard,
  ) {
    final painter = TextPainter(
      text: TextSpan(text: 'M' * 20, style: _style(context)),
      textDirection: TextDirection.ltr,
      textScaler: MediaQuery.textScalerOf(context),
    )..layout();
    final cell = painter.width / 20, line = painter.height;
    painter.dispose();
    _lineHeight = line;
    final h = height + keyboard;
    return (
      ((width - 2 * padding) / cell).floor().clamp(20, 500),
      ((h - 2 * padding) / line).floor().clamp(5, 300),
    );
  }

  /// A new size is told once it has settled, not on every frame of the
  /// keyboard or a rotation.
  void _laidOut((int, int) cells) {
    if (cells == _cells) return;
    _cells = cells;
    _viewSoon?.cancel();
    _viewSoon = Timer(const Duration(milliseconds: 300), _view);
  }

  /// The style the screen's text is shown in, the inherited one with it,
  /// as SelectableText merges them: the same for measuring it.
  TextStyle _style(BuildContext context) =>
      DefaultTextStyle.of(context).style.merge(
        TextStyle(
          fontFamily: 'monospace',
          fontFamilyFallback: const ['Courier', 'Menlo', 'RobotoMono'],
          fontSize: fontSize,
          height: lineHeight,
          color: Theme.of(context).colorScheme.onSurface,
        ),
      );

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

  /// Picks files, sends them to the machine and puts where they are
  /// kept there in the field, for the agent to read.
  Future<void> _attach({required bool image}) async {
    // Taken from when the picker opens: a second tap meanwhile is not
    // another.
    if (_attaching != null || _picking) return;
    _picking = true;
    final List<PlatformFile> files;
    try {
      files = await FilePicker.pickFiles(
        type: image ? FileType.image : FileType.any,
      );
    } catch (e) {
      if (mounted) showError(context, 'The file could not be had: $e');
      return;
    } finally {
      _picking = false;
    }
    if (files.isEmpty || !mounted) return;
    setState(() => _attaching = 0);
    final paths = <String>[];
    try {
      for (final (i, f) in files.indexed) {
        if (!mounted) break;
        // Told before it is read: a long video would not fit in memory.
        final size = f.lengthSync() ?? await f.length();
        if (size == null) {
          throw RequestError('upload', 'The size of ${f.name} is not known.');
        }
        if (size > uploadMax) {
          throw RequestError(
            'upload',
            '${f.name} is too big: a file may be ${uploadMax >> 20} MB at most.',
          );
        }
        final bytes = await f.readAsBytes();
        paths.add(
          await uploadFile(
            (op, params) => hub.request(widget.place, op, params),
            f.name,
            bytes,
            progress: (p) {
              if (mounted) setState(() => _attaching = (i + p) / files.length);
            },
          ),
        );
      }
    } catch (e) {
      if (mounted) showError(context, e);
    }
    if (!mounted) return;
    setState(() => _attaching = null);
    if (paths.isEmpty) return;
    final t = input.text;
    final sep = t.isEmpty || t.endsWith(' ') || t.endsWith('\n') ? '' : ' ';
    final all = '$t$sep${paths.join(' ')} ';
    input.value = TextEditingValue(
      text: all,
      selection: TextSelection.collapsed(offset: all.length),
    );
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
    // What the keyboard takes of the screen: its height, less the margin
    // at the bottom (for the home indicator) that it takes the place of.
    final mq = MediaQuery.of(context);
    final keyboard = max(
      0.0,
      mq.viewInsets.bottom - (mq.viewPadding.bottom - mq.padding.bottom),
    );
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
              // What the agent waits on is nerdr's, not on its screen.
              if (f != null &&
                  tab?.spinoff != null &&
                  tab!.ownAgent?.id == widget.agentId)
                SpinoffBanner(
                  f,
                  tab,
                  // A third of what the keyboard leaves at most.
                  maxHeight: max(0.0, mq.size.height - keyboard) / 3,
                ),
              if (error != null)
                MaterialBanner(
                  content: Text(error!),
                  actions: [
                    TextButton(onPressed: _read, child: const Text('Again')),
                  ],
                ),
              Expanded(
                child: LayoutBuilder(
                  builder: (context, box) {
                    _laidOut(
                      _measure(context, box.maxWidth, box.maxHeight, keyboard),
                    );
                    return _screen(context);
                  },
                ),
              ),
              _Keys(
                onKey: (k) => _type(keys: [k]),
                highlight: blocked,
              ),
              AgentInput(
                controller: input,
                // What is typed waits for the files it names.
                sending: _sending || _attaching != null,
                canSend: widget.agentId != null,
                blocked: blocked,
                speech: speech,
                dictation: _dictation,
                onSpoken: _spoken,
                onSend: () => _submit(now: false),
                onType: () => _submit(now: true),
                // Files go to the connector's own machine only.
                onAttach: switch (hub.folders[widget.place]) {
                  final f? when f.machine == null => _attach,
                  _ => null,
                },
                attaching: _attaching,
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
        'close' => _close(tab!),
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
        if (tab != null && TabActions.canClosePane(tab, target))
          PopupMenuItem(
            value: 'close',
            child: ListTile(
              leading: const Icon(Icons.close),
              title: Text(
                widget.agentId == null ? 'Close terminal…' : 'Close agent…',
              ),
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

  /// Closes the pane shown, once the user has said so, and goes to the
  /// tab's first agent, which is always there.
  Future<void> _close(NerdrTab tab) async {
    final closed = await TabActions(
      context,
      widget.place,
      tab,
    ).closePane(target);
    if (!closed || !mounted) return;
    switchTo(
      context,
      AgentScreen(place: widget.place, agentId: tab.id, tabId: tab.id),
    );
  }

  Widget _screen(BuildContext context) {
    final t = text;
    if (t == null) return const Center(child: CircularProgressIndicator());
    final body = SelectableText(t, style: _style(context));
    final cs = Theme.of(context).colorScheme;
    return Container(
      color: cs.surfaceContainerLowest,
      width: double.infinity,
      child: Stack(
        children: [
          Listener(
            onPointerDown: _stopFling,
            child: NotificationListener<ScrollNotification>(
              onNotification: _scrollNotified,
              child: Scrollbar(
                controller: scroll,
                child: SingleChildScrollView(
                  controller: scroll,
                  // A swipe past the end is told as overscroll, as the
                  // clamping physics tell it, even with text that fits.
                  physics: _wheel
                      ? const AlwaysScrollableScrollPhysics(
                          parent: ClampingScrollPhysics(),
                        )
                      : null,
                  padding: const EdgeInsets.all(padding),
                  child: _wrap
                      ? body
                      : SingleChildScrollView(
                          controller: across,
                          scrollDirection: Axis.horizontal,
                          child: body,
                        ),
                ),
              ),
            ),
          ),
          if (_scrolling)
            Positioned(
              top: 8,
              right: 8,
              child: IgnorePointer(
                child: Chip(
                  avatar: const Icon(Icons.swap_vert, size: 16),
                  label: const Text('Scrolling the agent'),
                  visualDensity: VisualDensity.compact,
                  backgroundColor: cs.secondaryContainer,
                ),
              ),
            ),
        ],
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
