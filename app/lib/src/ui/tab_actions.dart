import 'package:material_ui/material_ui.dart';

import '../app.dart';
import '../protocol/models.dart';
import '../tab_close.dart';
import 'agent.dart';
import 'common.dart';
import 'tab_strip.dart';

/// What can be done to a tab from the app: a terminal, another agent, a
/// review, closing it or one of its panes. These are ops nerdr's API
/// gained after the rest (new_terminal, new_agent, review, close_tab;
/// nerdr-dev/nerdr#116; close_pane, nerdr-dev/nerdr#159); an
/// older nerdr answers them with "no op", which is said plainly. Their
/// errors are sentences for people, shown as they come.
class TabActions {
  TabActions(this.context, this.place, this.tab, {this.replace = false});

  final BuildContext context;
  final String place;
  final NerdrTab tab;

  /// Whether a new terminal or agent takes the place of the screen it was
  /// started from, as switching to it in the pane strip would.
  final bool replace;

  /// An older nerdr's answer, said so that the user knows what to do.
  static String explain(Object e) {
    final s = '$e';
    return s.contains('no op')
        ? 'This nerdr cannot do that yet: it needs a nerdr whose API has '
              'it. Update nerdr on the machine.'
        : s;
  }

  Future<dynamic> _request(String op, Map<String, dynamic> params) async {
    try {
      return await AppScope.of(context).hub.request(place, op, params);
    } catch (e) {
      if (context.mounted) showError(context, explain(e));
      rethrow;
    }
  }

  /// Opens a terminal in the tab's worktree, and goes to it.
  Future<void> newTerminal() async {
    try {
      final res = await _request('new_terminal', {'tab': tab.id});
      final id = (res as Map?)?['id'] as String?;
      if (id == null || !context.mounted) return;
      _open(
        AgentScreen(
          place: place,
          terminal: Terminal(id: id, name: 'terminal', running: true),
          tabId: tab.id,
        ),
      );
    } catch (_) {}
  }

  void _open(Widget screen) => replace
      ? switchTo(context, screen)
      : Navigator.of(context)
            .push(MaterialPageRoute<void>(builder: (_) => screen));

  /// Starts another agent beside the tab's own, of a kind the user picks,
  /// with a first message if they give one, and goes to it.
  Future<void> newAgent() async {
    final kinds = AppScope.of(context).hub.folders[place]?.state?.agents;
    final pick = await _pickAgent(
      title: 'New agent in ${tab.name}',
      kinds: kinds ?? const [],
      action: 'Start',
      withTask: true,
    );
    if (pick == null || !context.mounted) return;
    try {
      final res = await _request('new_agent', {
        'tab': tab.id,
        'agent': pick.kind!,
        if (pick.model.isNotEmpty) 'model': pick.model,
        if (pick.task.isNotEmpty) 'task': pick.task,
      });
      final id = (res as Map?)?['id'] as String?;
      if (id == null || !context.mounted) return;
      _open(AgentScreen(place: place, agentId: id, tabId: tab.id));
    } catch (_) {}
  }

  /// Has an agent's work reviewed, by a reviewer the user picks.
  Future<void> review() async {
    final workers = tab.agents.where((a) => !a.reviewer).toList();
    if (workers.isEmpty) {
      showError(context, 'There is no agent in the tab to review.');
      return;
    }
    var of = workers.first;
    if (workers.length > 1) {
      final chosen = await showDialog<Agent>(
        context: context,
        builder: (context) => SimpleDialog(
          title: const Text('Review whose work?'),
          children: [
            for (final a in workers)
              SimpleDialogOption(
                child: Text(a.label),
                onPressed: () => Navigator.of(context).pop(a),
              ),
          ],
        ),
      );
      if (chosen == null || !context.mounted) return;
      of = chosen;
    }
    final kinds = AppScope.of(context).hub.folders[place]?.state?.agents;
    final pick = await _pickAgent(
      title: 'Review ${of.label}\'s work',
      kinds: kinds ?? const [],
      action: 'Review',
      orDefault: true,
    );
    if (pick == null || !context.mounted) return;
    try {
      await _request('review', {
        'agent': of.id,
        'by': ?pick.kind,
        if (pick.model.isNotEmpty) 'model': pick.model,
      });
      // The reviewer comes as an agent of the tab, or a notice says why
      // not, as "nothing to review".
      if (context.mounted) showError(context, 'Asked for a review.');
    } catch (_) {}
  }

  /// Whether the agent or terminal id of tab can be closed by itself: all
  /// but the tab's first agent, which has the tab's own ID and goes only
  /// with the tab, as in nerdr.
  static bool canClosePane(NerdrTab tab, String id) =>
      id != tab.id &&
      (tab.agents.any((a) => a.id == id) ||
          tab.terminals.any((t) => t.id == id));

  /// Closes the agent or terminal id of the tab, stopping what runs in
  /// it, once the user has said so; true when it is closed. An agent's
  /// conversation is kept by its program, as when nerdr closes it.
  Future<bool> closePane(String id) async {
    if (!canClosePane(tab, id)) return false;
    final agent = tab.agents.where((a) => a.id == id).firstOrNull;
    final term = tab.terminals.where((t) => t.id == id).firstOrNull;
    final name = agent != null
        ? agent.label
        : (term!.name.isEmpty ? 'the terminal' : term.name);
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Close $name?'),
        content: Text(
          agent != null
              ? 'This stops the agent. Its conversation is kept by '
                    '${agent.kind}.'
              : 'This stops what runs in the terminal.',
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
            child: const Text('Close'),
          ),
        ],
      ),
    );
    if (sure != true || !context.mounted) return false;
    try {
      await _request('close_pane', {'target': id});
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Closes the tab, once the user has said so; true when it is closed.
  Future<bool> close() async {
    var remove = false;
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setState) => AlertDialog(
          title: Text('Close ${tab.name}?'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('This stops every agent and terminal in the tab.'),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: remove,
                onChanged: (v) => setState(() => remove = v ?? false),
                title: const Text('Delete its worktree too'),
                subtitle: const Text(
                  'Never by force: nerdr refuses if work not committed or '
                  'not pushed would be lost. The branch is kept unless its '
                  'PR is merged.',
                ),
              ),
            ],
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
              child: const Text('Close the tab'),
            ),
          ],
        ),
      ),
    );
    if (sure != true || !context.mounted) return false;
    final session = AppScope.of(context).hub.sessionOf(place);
    if (session == null) {
      showError(context, 'Not connected.');
      return false;
    }
    final first = await closeTab(
      session,
      place,
      tab.id,
      remove: remove,
      name: tab.name,
    );
    if (!context.mounted) return first.closed == Closed.yes;
    if (first.closed != Closed.no || !remove) {
      showError(context, explain(first.message));
      return first.closed == Closed.yes;
    }
    // Refused with remove, the tab open: offer to close and keep it.
    final keep = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Not closed'),
        content: Text(first.message),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Close, keep the worktree'),
          ),
        ],
      ),
    );
    if (keep != true || !context.mounted) return false;
    final again = await closeTab(session, place, tab.id, name: tab.name);
    if (context.mounted) showError(context, explain(again.message));
    return again.closed == Closed.yes;
  }

  /// The kind is null for the config's own, when [orDefault] offers it.
  Future<({String? kind, String model, String task})?> _pickAgent({
    required String title,
    required List<String> kinds,
    required String action,
    bool orDefault = false,
    bool withTask = false,
  }) {
    if (kinds.isEmpty && !orDefault) {
      showError(context, 'nerdr says of no agents to start.');
      return Future.value();
    }
    String? kind = orDefault ? null : kinds.first;
    final model = TextEditingController();
    final task = TextEditingController();
    return showDialog<({String? kind, String model, String task})>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setState) => AlertDialog(
          title: Text(title),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 8,
                  children: [
                    if (orDefault)
                      ChoiceChip(
                        label: const Text('default'),
                        tooltip: 'The reviewer nerdr\'s config gives',
                        selected: kind == null,
                        onSelected: (_) => setState(() => kind = null),
                      ),
                    for (final k in kinds)
                      ChoiceChip(
                        label: Text(k),
                        selected: k == kind,
                        onSelected: (_) => setState(() => kind = k),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: model,
                  autocorrect: false,
                  decoration: const InputDecoration(
                    labelText: 'Model',
                    hintText: 'the agent\'s own when empty',
                    border: OutlineInputBorder(),
                  ),
                ),
                if (withTask) ...[
                  const SizedBox(height: 12),
                  TextField(
                    controller: task,
                    minLines: 2,
                    maxLines: 6,
                    decoration: const InputDecoration(
                      labelText: 'Task',
                      hintText: 'its first message; none when empty',
                      border: OutlineInputBorder(),
                    ),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop((
                kind: kind,
                model: model.text.trim(),
                task: task.text.trim(),
              )),
              child: Text(action),
            ),
          ],
        ),
      ),
    );
    // The controllers are left to go with the dialog: disposed when it
    // returns, they would be while it still animates away.
  }
}
