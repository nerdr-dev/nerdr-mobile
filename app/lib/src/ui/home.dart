import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../app.dart';
import '../folder_state.dart';
import '../hub.dart';
import '../protocol/models.dart';
import '../push.dart';
import '../session.dart';
import 'agent.dart';
import 'common.dart';
import 'new_tab.dart';
import 'settings.dart';
import 'spinoff.dart';
import 'tab.dart';

/// The waiting list, and the tabs, of every folder of every server.
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  StreamSubscription<OpenTarget>? _opened;
  OpenTarget? _pending;
  Hub? _hub;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_hub != null) return;
    final scope = AppScope.of(context);
    _hub = scope.hub..addListener(_tryOpen);
    _pending = scope.push.takeInitial();
    _opened = scope.push.opened.listen((t) {
      _pending = t;
      _tryOpen();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _tryOpen());
  }

  @override
  void dispose() {
    _hub?.removeListener(_tryOpen);
    _opened?.cancel();
    super.dispose();
  }

  /// Opens the agent of a tapped notification, once its folder's state
  /// is there.
  void _tryOpen() {
    final t = _pending;
    if (t == null || !mounted) return;
    final f = _hub!.byKey(t.folder);
    if (f == null || f.state == null) return;
    _pending = null;
    Navigator.of(context).popUntil((r) => r.isFirst);
    if (t.agentId case final id? when f.find(id) != null) {
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => AgentScreen(place: f.id, agentId: id),
        ),
      );
    }
  }

  /// Mutes this device's notifications on every server, or unmutes them.
  Future<void> _toggleMute(BuildContext context) async {
    final scope = AppScope.of(context);
    final muted = !scope.settings.muted;
    final later = await scope.push.mute(muted, {
      for (final s in scope.hub.sessions) s.id: s.client,
    });
    if (!context.mounted) return;
    setState(() {});
    final what = muted ? 'muted' : 'on again';
    showError(
      context,
      later == 0
          ? 'Notifications $what.'
          : 'Notifications $what; $later of the servers are told when the '
                'app next connects to them.',
    );
  }

  @override
  Widget build(BuildContext context) {
    final scope = AppScope.of(context);
    final hub = scope.hub;
    return ListenableBuilder(
      listenable: hub,
      builder: (context, _) {
        final folders = hub.folders.values.toList();
        final running = folders.where((f) => f.running).toList();
        final stopped = [
          for (final s in hub.sessions)
            for (final f in s.stopped)
              if (!s.folders.containsKey(s.placeOf(f.folder))) (s, f),
        ];
        final down = [
          for (final s in hub.sessions)
            if (s.link != Link.connected) s,
        ];
        return Scaffold(
          appBar: AppBar(
            title: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Image.asset('assets/nerdr.png', width: 28, height: 28),
                const SizedBox(width: 10),
                Text(hub.needsYou > 0 ? 'nerdr (${hub.needsYou})' : 'nerdr'),
              ],
            ),
            actions: [
              LinkChip(hub.link, error: hub.error),
              if (scope.push.available && hub.sessions.isNotEmpty)
                IconButton(
                  icon: Icon(
                    scope.settings.muted
                        ? Icons.notifications_off
                        : Icons.notifications_active_outlined,
                  ),
                  tooltip: scope.settings.muted
                      ? 'Unmute notifications'
                      : 'Mute notifications',
                  onPressed: () => _toggleMute(context),
                ),
              IconButton(
                icon: const Icon(Icons.settings),
                tooltip: 'Settings',
                // A server's own switch there can unmute the bell.
                onPressed: () => Navigator.of(context)
                    .push(
                      MaterialPageRoute<void>(
                        builder: (_) => const SettingsScreen(),
                      ),
                    )
                    .then((_) {
                      if (mounted) setState(() {});
                    }),
              ),
            ],
          ),
          floatingActionButton: running.any((f) => f.state != null)
              ? FloatingActionButton.extended(
                  icon: const Icon(Icons.add),
                  label: const Text('New tab'),
                  onPressed: () => _newTab(context, running),
                )
              : null,
          body: RefreshIndicator(
            onRefresh: () async {
              hub.resume();
              await Future.wait([
                for (final f in running) hub.fetch(f.id),
                for (final s in hub.sessions) s.listStopped(),
              ]);
            },
            child: ListView(
              padding: screenPadding(context, all: 0, bottom: 88),
              children: [
                if (hub.sessions.isEmpty)
                  const _Empty(
                    'There is no server to connect to: add one in the '
                    'settings.',
                  ),
                for (final s in down) _LinkCard(s),
                if (hub.sessions.isNotEmpty &&
                    down.isEmpty &&
                    folders.isEmpty &&
                    stopped.isEmpty)
                  const _Empty(
                    'nerdr does not run on the machine yet. Start it in a '
                    'folder, and the folder comes here.',
                  ),
                for (final f in folders)
                  ..._folder(context, hub, f, many: folders.length > 1),
                if (stopped.isNotEmpty) ...[
                  const _Section('Not running'),
                  GroupCard(
                    children: [
                      for (final (s, f) in stopped)
                        _StoppedTile(s, f, many: hub.sessions.length > 1),
                    ],
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  List<Widget> _folder(
    BuildContext context,
    Hub hub,
    FolderState f, {
    required bool many,
  }) {
    final text = Theme.of(context).textTheme;
    final where = placeWhere(hub, f);
    final path = [
      if (where.isNotEmpty) where,
      if (f.folder.isNotEmpty) f.folder,
    ].join(': ');
    final session = hub.session(f.server);
    final header = many || !f.running
        ? ListTile(
            contentPadding: const EdgeInsets.only(left: 28, right: 12),
            title: Text(placeName(hub, f), style: text.titleMedium),
            subtitle: Text(f.running ? path : '$path\n${f.error}'),
            trailing: f.running
                ? _FolderMenu(f)
                // nerdr on a machine reached through another is started
                // there, not from here.
                : f.machine == null && session != null
                ? _StartButton(session, f.folder)
                : null,
          )
        : null;
    if (!f.running || f.state == null) {
      return [?header, if (f.running) const LinearProgressIndicator()];
    }
    // An agent waiting only for its parts to be gone through is shown by
    // them, not as one that asks on its screen.
    final waiting = [
      for (final w in f.waiting)
        if (!f.waitsForSpinoff(w)) w,
    ];
    final spinoffs = f.spinoffs;
    final needs =
        f.questions.isNotEmpty || spinoffs.isNotEmpty || waiting.isNotEmpty;
    return [
      ?header,
      if (needs) _Section('Needs you', trailing: many ? null : _FolderMenu(f)),
      if (needs)
        GroupCard(
          children: [
            for (final q in f.questions) _QuestionCard(f, q),
            for (final t in spinoffs) SpinoffCard(f, t),
            for (final w in waiting)
              ListTile(
                leading: AgentStateIcon(w.agent.state),
                title: Text(
                  w.tab.repo.isEmpty
                      ? w.tab.name
                      : '${w.tab.repo} · ${w.tab.name}',
                ),
                subtitle: Text(
                  '${w.agent.label} ${agentLook(context, w.agent.state).text}',
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => _openAgent(context, f, w.agent.id),
              ),
          ],
        ),
      _Section('Tabs', trailing: many || needs ? null : _FolderMenu(f)),
      if (f.tabs.isEmpty) const _Empty('No tabs.'),
      for (final g in tabsByRepo(f.tabs)) ...[
        _RepoHeader(g.repo.isEmpty ? 'No repository' : g.repo, g.tabs),
        GroupCard(children: [for (final t in g.tabs) _TabTile(f, t)]),
      ],
    ];
  }

  void _openAgent(BuildContext context, FolderState f, String id) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => AgentScreen(place: f.id, agentId: id),
      ),
    );
  }

  Future<void> _newTab(BuildContext context, List<FolderState> running) async {
    var folder = running.length == 1 ? running.single : null;
    folder ??= await showDialog<FolderState>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('New tab in'),
        children: [
          for (final f in running)
            SimpleDialogOption(
              child: Text(
                [
                  placeWhere(AppScope.of(context).hub, f),
                  f.folder,
                ].where((s) => s.isNotEmpty).join(': '),
              ),
              onPressed: () => Navigator.of(context).pop(f),
            ),
        ],
      ),
    );
    if (folder == null || !context.mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => NewTabScreen(place: folder!.id)),
    );
  }
}

class _Section extends StatelessWidget {
  const _Section(this.title, {this.trailing});

  final String title;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 16, 16, 0),
      child: Row(
        children: [
          Expanded(
            child: Text(
              title,
              style: Theme.of(context).textTheme.titleSmall
                  ?.copyWith(color: Theme.of(context).colorScheme.primary),
            ),
          ),
          ?trailing,
        ],
      ),
    );
  }
}

/// The repository the tabs under it are in.
class _RepoHeader extends StatelessWidget {
  const _RepoHeader(this.repo, this.tabs);

  final String repo;
  final List<NerdrTab> tabs;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    // As nerdr's sidebar: the group's light, and how many tabs ask you and
    // are at work, for done outranks working in the light.
    final asks = tabs.where((t) => t.lit == AgentStates.blocked).length;
    final working = tabs.where((t) => t.lit == AgentStates.working).length;
    final small = text.labelLarge;
    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 12, 28, 0),
      child: Row(
        children: [
          AgentStateIcon(groupLit(tabs), size: 16),
          const SizedBox(width: 6),
          Expanded(
            child: Text(repo, style: small, overflow: TextOverflow.ellipsis),
          ),
          if (asks > 0)
            Text('$asks', style: small?.copyWith(color: NerdrColors.red)),
          if (working > 0)
            Padding(
              padding: const EdgeInsets.only(left: 6),
              child: Text(
                '$working',
                style: small?.copyWith(color: NerdrColors.yellow),
              ),
            ),
        ],
      ),
    );
  }
}

class _Empty extends StatelessWidget {
  const _Empty(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(28, 16, 28, 16),
    child: Text(text, style: Theme.of(context).textTheme.bodyMedium),
  );
}

/// A server that is not connected, and why.
class _LinkCard extends StatelessWidget {
  const _LinkCard(this.session);

  final Session session;

  @override
  Widget build(BuildContext context) {
    final server = session.server;
    final where = server == null
        ? ''
        : server.name.trim().isEmpty
        ? '${server.user}@${server.address}'
        : '${server.label} (${server.user}@${server.address})';
    return GroupCard(
      children: [
        Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                session.link == Link.connecting
                    ? 'Connecting to $where…'
                    : 'Not connected to $where',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              if (session.error case final e?
                  when session.link != Link.connecting)
                Padding(padding: const EdgeInsets.only(top: 8), child: Text(e)),
              if (session.untrusted != null && session.link == Link.waiting)
                Align(
                  alignment: Alignment.centerRight,
                  child: FilledButton(
                    onPressed: () => checkHostKey(context, session),
                    child: const Text('Check the key…'),
                  ),
                )
              else if (session.link == Link.waiting || session.link == Link.off)
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(
                    onPressed: session.restart,
                    child: const Text('Try again'),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class _QuestionCard extends StatelessWidget {
  const _QuestionCard(this.f, this.q);

  final FolderState f;
  final Question q;

  @override
  Widget build(BuildContext context) {
    final hub = AppScope.of(context).hub;
    final about = q.agent.isEmpty ? null : f.find(q.agent);
    Future<void> answer(bool yes) => attempt(
      context,
      () => hub.request(f.id, 'answer', {'question': q.id, 'yes': yes}),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            about == null
                ? 'nerdr asks'
                : 'nerdr asks, for ${about.agent.label} in ${about.tab.name}',
            style: Theme.of(context).textTheme.labelMedium,
          ),
          const SizedBox(height: 4),
          Text(q.text),
          if (q.until case final until?)
            Text(
              'No, unless answered by ${TimeOfDay.fromDateTime(until.toLocal()).format(context)}',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton(
                onPressed: () => answer(false),
                child: const Text('No'),
              ),
              FilledButton(
                onPressed: () => answer(true),
                child: const Text('Yes'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _TabTile extends StatelessWidget {
  const _TabTile(this.f, this.t);

  final FolderState f;
  final NerdrTab t;

  @override
  Widget build(BuildContext context) {
    final small = Theme.of(context).textTheme.bodySmall;
    return ListTile(
      leading: AgentStateIcon(
        t.lit,
        tip: [
          for (final a in t.agents)
            '${a.label} ${agentLook(context, a.state).text}',
        ].join('\n'),
      ),
      title: Text(t.name, overflow: TextOverflow.ellipsis),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (t.status.isNotEmpty)
            Text(
              t.status,
              style: small,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          for (final b in t.branches)
            BranchLine(b, showRepo: t.branches.length > 1),
        ],
      ),
      onTap: () => Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => TabScreen(place: f.id, tabId: t.id),
        ),
      ),
    );
  }
}

/// What can be done with a folder's nerdr as a whole.
class _FolderMenu extends StatelessWidget {
  const _FolderMenu(this.f);

  final FolderState f;

  @override
  Widget build(BuildContext context) {
    final hub = AppScope.of(context).hub;
    final where = f.machine == null ? f.folder : '${f.folder} on ${f.machine}';
    return PopupMenuButton<String>(
      onSelected: (v) async {
        if (v != 'quit') return;
        final sure = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Quit nerdr?'),
            content: Text(
              'This stops nerdr in $where, and every agent, terminal '
              'and plugin there. The tabs are kept, and come back when '
              'nerdr is started again, from here or on the machine.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: Theme.of(context).colorScheme.error,
                ),
                onPressed: () => Navigator.of(context).pop(true),
                child: const Text('Quit nerdr'),
              ),
            ],
          ),
        );
        if (sure == true && context.mounted) {
          await attempt(context, () => hub.request(f.id, 'quit'));
        }
      },
      itemBuilder: (_) => const [
        PopupMenuItem(value: 'quit', child: Text('Quit nerdr…')),
      ],
    );
  }
}

/// A folder with saved tabs where nerdr does not run, on session's
/// machine.
class _StoppedTile extends StatelessWidget {
  const _StoppedTile(this.session, this.s, {required this.many});

  final Session session;
  final StoppedFolder s;

  /// Whether there are several servers, so the tile says whose it is.
  final bool many;

  @override
  Widget build(BuildContext context) {
    final saved = s.tabs == 1 ? '1 tab saved' : '${s.tabs} tabs saved';
    final server = many ? session.server?.label : null;
    return ListTile(
      title: Text(
        server == null ? baseName(s.folder) : '${baseName(s.folder)} · $server',
      ),
      subtitle: Text('${s.folder}\n$saved'),
      isThreeLine: true,
      trailing: _StartButton(session, s.folder),
    );
  }
}

/// Starts nerdr in a folder on session's machine, its saved tabs with it.
class _StartButton extends StatelessWidget {
  const _StartButton(this.session, this.folder);

  final Session session;
  final String folder;

  @override
  Widget build(BuildContext context) {
    if (session.starting.contains(folder)) {
      return const SizedBox.square(
        dimension: 24,
        child: CircularProgressIndicator(strokeWidth: 2),
      );
    }
    return FilledButton.tonalIcon(
      icon: const Icon(Icons.play_arrow),
      label: const Text('Start'),
      onPressed: session.link == Link.connected
          ? () => attempt(context, () => session.startNerdr(folder))
          : null,
    );
  }
}
