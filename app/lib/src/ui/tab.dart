import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../app.dart';
import '../protocol/models.dart';
import 'agent.dart';
import 'common.dart';
import 'preview.dart';
import 'publish.dart';
import 'tab_actions.dart';

/// A tab: what it was asked, where the work stands, its agents, branches
/// and terminals.
class TabScreen extends StatelessWidget {
  const TabScreen({super.key, required this.place, required this.tabId});

  final String place;
  final String tabId;

  @override
  Widget build(BuildContext context) {
    final hub = AppScope.of(context).hub;
    return ListenableBuilder(
      listenable: hub,
      builder: (context, _) {
        final t = hub.folders[place]?.tab(tabId);
        if (t == null) {
          return Scaffold(
            appBar: AppBar(),
            body: const Center(child: Text('The tab is closed.')),
          );
        }
        final text = Theme.of(context).textTheme;
        final asleep = t.agents.any((a) => a.state == AgentStates.asleep);
        return Scaffold(
          appBar: AppBar(
            title: Text(t.name),
            actions: [
              LinkChip.of(hub.sessionOf(place)),
              PopupMenuButton<String>(
                onSelected: (v) async {
                  if (v != 'close') return;
                  final closed = await TabActions(context, place, t).close();
                  if (closed && context.mounted) Navigator.of(context).pop();
                },
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'close', child: Text('Close tab…')),
                ],
              ),
            ],
          ),
          body: ListView(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    FilledButton.tonalIcon(
                      icon: const Icon(Icons.terminal),
                      label: const Text('Terminal'),
                      onPressed: () =>
                          TabActions(context, place, t).newTerminal(),
                    ),
                    FilledButton.tonalIcon(
                      icon: const Icon(Icons.smart_toy_outlined),
                      label: const Text('Agent'),
                      onPressed: () => TabActions(context, place, t).newAgent(),
                    ),
                    FilledButton.tonalIcon(
                      icon: const Icon(Icons.public),
                      label: const Text('Preview'),
                      // A machine reached through another has no SSH
                      // connection of the app's to forward a port over.
                      onPressed: hub.canPreview(place)
                          ? () => pickPreview(context, place, t)
                          : null,
                    ),
                    FilledButton.tonalIcon(
                      icon: const Icon(Icons.rate_review_outlined),
                      label: const Text('Review'),
                      onPressed: () => TabActions(context, place, t).review(),
                    ),
                  ],
                ),
              ),
              if (asleep)
                ListTile(
                  leading: const Icon(Icons.bedtime),
                  title: const Text('Its agents were put to sleep'),
                  trailing: FilledButton.tonal(
                    onPressed: () => attempt(
                      context,
                      () => hub.request(place, 'wake', {'tab': t.id}),
                    ),
                    child: const Text('Wake'),
                  ),
                ),
              if (t.status.isNotEmpty)
                ListTile(title: const Text('Status'), subtitle: Text(t.status)),
              if (t.task.isNotEmpty)
                ListTile(
                  title: const Text('Last task'),
                  subtitle: Text(
                    t.task,
                    maxLines: 6,
                    overflow: TextOverflow.ellipsis,
                  ),
                  onTap: () => showDialog<void>(
                    context: context,
                    builder: (context) => AlertDialog(
                      title: const Text('Last task'),
                      content: SingleChildScrollView(
                        child: SelectableText(t.task),
                      ),
                    ),
                  ),
                ),
              _header(context, 'Agents'),
              for (final a in t.agents)
                ListTile(
                  leading: AgentStateIcon(a.state),
                  title: Text(
                    [
                      a.label,
                      if (a.model.isNotEmpty) a.model,
                      if (a.reviewer) 'reviewer',
                    ].join('  ·  '),
                  ),
                  subtitle: Text(
                    [
                      agentLook(context, a.state).text,
                      if (a.contextPercent case final p?)
                        'context ${p.round()}%',
                      if (a.messagesWaiting > 0)
                        '${a.messagesWaiting} message${a.messagesWaiting == 1 ? '' : 's'} waiting',
                    ].join(', '),
                  ),
                  trailing: _trailing(context, t, a.id),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => AgentScreen(place: place, agentId: a.id),
                    ),
                  ),
                ),
              if (t.branches.isNotEmpty) _header(context, 'Branches'),
              for (final b in t.branches)
                ListTile(
                  title: Text('${b.repo}: ${b.branch}'),
                  subtitle: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      BranchLine(b, showRepo: false),
                      Text(
                        '${b.filesChanged} file${b.filesChanged == 1 ? '' : 's'} changed'
                        '${b.commitsAfterPr > 0 ? ', ${b.commitsAfterPr} commits after the PR' : ''}',
                        style: text.bodySmall,
                      ),
                    ],
                  ),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // Pushed by the connector, on its own machine only.
                      if (canPublish(b) && hub.canPreview(place))
                        IconButton(
                          icon: const Icon(Icons.cloud_upload_outlined),
                          tooltip: 'Push to GitHub',
                          onPressed: () => publishBranch(context, place, b),
                        ),
                      if (b.prUrl.isNotEmpty)
                        IconButton(
                          icon: const Icon(Icons.copy),
                          tooltip: 'Copy the link to the PR',
                          onPressed: () {
                            Clipboard.setData(ClipboardData(text: b.prUrl));
                            showError(context, 'Copied ${b.prUrl}');
                          },
                        ),
                    ],
                  ),
                ),
              if (t.terminals.isNotEmpty) _header(context, 'Terminals'),
              for (final term in t.terminals)
                ListTile(
                  leading: Icon(
                    term.running ? Icons.terminal : Icons.stop_circle_outlined,
                  ),
                  title: Text(term.name),
                  subtitle: term.command.isEmpty ? null : Text(term.command),
                  trailing: _trailing(context, t, term.id),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => AgentScreen(
                        place: place,
                        terminal: term,
                        tabId: t.id,
                      ),
                    ),
                  ),
                ),
              const SizedBox(height: 24),
            ],
          ),
        );
      },
    );
  }

  /// The end of an agent's or terminal's row: a button to close it, but
  /// for the tab's first agent, and the way to it.
  Widget _trailing(BuildContext context, NerdrTab t, String id) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      if (TabActions.canClosePane(t, id))
        IconButton(
          icon: const Icon(Icons.close),
          tooltip: 'Close',
          onPressed: () => TabActions(context, place, t).closePane(id),
        ),
      const Icon(Icons.chevron_right),
    ],
  );

  Widget _header(BuildContext context, String title) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
    child: Text(
      title,
      style: Theme.of(context).textTheme.titleSmall
          ?.copyWith(color: Theme.of(context).colorScheme.primary),
    ),
  );
}
