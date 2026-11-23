import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../app.dart';
import '../folder_state.dart';
import '../protocol/models.dart';
import '../push.dart';
import '../session.dart';
import 'agent.dart';
import 'common.dart';
import 'new_tab.dart';
import 'settings.dart';
import 'tab.dart';

/// The waiting list, and the tabs, of every folder.
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  StreamSubscription<OpenTarget>? _opened;
  OpenTarget? _pending;
  Session? _session;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_session != null) return;
    final scope = AppScope.of(context);
    _session = scope.session..addListener(_tryOpen);
    _pending = scope.push.takeInitial();
    _opened = scope.push.opened.listen((t) {
      _pending = t;
      _tryOpen();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _tryOpen());
  }

  @override
  void dispose() {
    _session?.removeListener(_tryOpen);
    _opened?.cancel();
    super.dispose();
  }

  /// Opens the agent of a tapped notification, once its folder's state
  /// is there.
  void _tryOpen() {
    final t = _pending;
    if (t == null || !mounted) return;
    final f = _session!.byKey(t.folder);
    if (f == null || f.state == null) return;
    _pending = null;
    Navigator.of(context).popUntil((r) => r.isFirst);
    if (t.agentId case final id? when f.find(id) != null) {
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => AgentScreen(folder: f.folder, agentId: id),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final session = AppScope.of(context).session;
    return ListenableBuilder(
      listenable: session,
      builder: (context, _) {
        final folders = session.folders.values.toList();
        final running = folders.where((f) => f.running).toList();
        final stopped = [
          for (final s in session.stopped)
            if (!session.folders.containsKey(s.folder)) s,
        ];
        return Scaffold(
          appBar: AppBar(
            title: Text(
              session.needsYou > 0 ? 'nerdr (${session.needsYou})' : 'nerdr',
            ),
            actions: [
              LinkChip(session),
              IconButton(
                icon: const Icon(Icons.settings),
                tooltip: 'Settings',
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const SettingsScreen(),
                  ),
                ),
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
              session.resume();
              await Future.wait([
                for (final f in running) session.fetch(f.folder),
                session.listStopped(),
              ]);
            },
            child: ListView(
              padding: const EdgeInsets.only(bottom: 88),
              children: [
                if (session.link != Link.connected) _LinkCard(session),
                if (session.link == Link.connected &&
                    folders.isEmpty &&
                    stopped.isEmpty)
                  const _Empty(
                    'nerdr does not run on the machine yet. Start it in a '
                    'folder, and the folder comes here.',
                  ),
                for (final f in folders)
                  ..._folder(context, f, many: folders.length > 1),
                if (stopped.isNotEmpty) ...[
                  const _Section('Not running'),
                  GroupCard(
                    children: [for (final s in stopped) _StoppedTile(s)],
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
    FolderState f, {
    required bool many,
  }) {
    final text = Theme.of(context).textTheme;
    final header = many || !f.running
        ? ListTile(
            contentPadding: const EdgeInsets.only(left: 28, right: 12),
            title: Text(baseName(f.folder), style: text.titleMedium),
            subtitle: Text(f.running ? f.folder : '${f.folder}\n${f.error}'),
            trailing: f.running ? _FolderMenu(f) : _StartButton(f.folder),
          )
        : null;
    if (!f.running || f.state == null) {
      return [?header, if (f.running) const LinearProgressIndicator()];
    }
    final waiting = f.waiting;
    return [
      ?header,
      if (f.questions.isNotEmpty || waiting.isNotEmpty)
        _Section('Needs you', trailing: many ? null : _FolderMenu(f)),
      if (f.questions.isNotEmpty || waiting.isNotEmpty)
        GroupCard(
          children: [
            for (final q in f.questions) _QuestionCard(f, q),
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
      _Section(
        'Tabs',
        trailing: many || f.questions.isNotEmpty || waiting.isNotEmpty
            ? null
            : _FolderMenu(f),
      ),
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
        builder: (_) => AgentScreen(folder: f.folder, agentId: id),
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
              child: Text(f.folder),
              onPressed: () => Navigator.of(context).pop(f),
            ),
        ],
      ),
    );
    if (folder == null || !context.mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => NewTabScreen(folder: folder!.folder),
      ),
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

class _LinkCard extends StatelessWidget {
  const _LinkCard(this.session);

  final Session session;

  @override
  Widget build(BuildContext context) {
    final server = AppScope.of(context).settings.server;
    final where = server == null ? '' : '${server.user}@${server.address}';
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
              if (session.link == Link.waiting || session.link == Link.off)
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
    final session = AppScope.of(context).session;
    final about = q.agent.isEmpty ? null : f.find(q.agent);
    Future<void> answer(bool yes) => attempt(
      context,
      () => session.request(f.folder, 'answer', {'question': q.id, 'yes': yes}),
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
          builder: (_) => TabScreen(folder: f.folder, tabId: t.id),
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
    final session = AppScope.of(context).session;
    return PopupMenuButton<String>(
      onSelected: (v) async {
        if (v != 'quit') return;
        final sure = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Quit nerdr?'),
            content: Text(
              'This stops nerdr in ${f.folder}, and every agent, terminal '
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
          await attempt(context, () => session.request(f.folder, 'quit'));
        }
      },
      itemBuilder: (_) => const [
        PopupMenuItem(value: 'quit', child: Text('Quit nerdr…')),
      ],
    );
  }
}

/// A folder with saved tabs where nerdr does not run.
class _StoppedTile extends StatelessWidget {
  const _StoppedTile(this.s);

  final StoppedFolder s;

  @override
  Widget build(BuildContext context) {
    final saved = s.tabs == 1 ? '1 tab saved' : '${s.tabs} tabs saved';
    return ListTile(
      title: Text(baseName(s.folder)),
      subtitle: Text('${s.folder}\n$saved'),
      isThreeLine: true,
      trailing: _StartButton(s.folder),
    );
  }
}

/// Starts nerdr in a folder on the machine, its saved tabs with it.
class _StartButton extends StatelessWidget {
  const _StartButton(this.folder);

  final String folder;

  @override
  Widget build(BuildContext context) {
    final session = AppScope.of(context).session;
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
