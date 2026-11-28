import 'package:material_ui/material_ui.dart';

import '../app.dart';
import '../folder_state.dart';
import '../protocol/models.dart';
import 'common.dart';

/// The parts a tab's agent asked to have split off into new tabs, as
/// nerdr's spinoff dialog shows them: one at a time, the first, to make a
/// tab for or skip.
class SpinoffCard extends StatelessWidget {
  const SpinoffCard(this.f, this.tab, {super.key});

  final FolderState f;
  final NerdrTab tab;

  @override
  Widget build(BuildContext context) {
    final s = tab.spinoff;
    final part = s?.first;
    if (s == null || part == null) return const SizedBox.shrink();
    final hub = AppScope.of(context).hub;
    final text = Theme.of(context).textTheme;
    final who = tab.ownAgent?.label;
    final n = s.parts.length, total = s.done + s.parts.length;
    final wants = n == 1 ? 'a new tab' : '$n new tabs';
    final busy = s.busy.isNotEmpty;
    Future<void> skip() => attempt(
      context,
      () => hub.request(f.id, 'spinoff_skip', {'tab': tab.id, 'part': part.id}),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            who == null
                ? '${tab.name} wants $wants'
                : '$who in ${tab.name} wants $wants',
            style: text.labelMedium,
          ),
          const SizedBox(height: 4),
          Text(
            total == 1
                ? part.branch
                : '${part.branch}  (${s.done + 1} of $total)',
            style: text.titleSmall,
          ),
          if (part.summary.isNotEmpty) Text(part.summary),
          if (part.commits.isNotEmpty)
            Text(
              'Can start with ${_commits(part.commits.length)}',
              style: text.bodySmall,
            ),
          if (s.failed case final failed?)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                '${failed.branch}: ${failed.err}',
                style: text.bodySmall?.copyWith(
                  color: Theme.of(context).colorScheme.error,
                ),
              ),
            ),
          if (busy)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(s.busy, style: text.bodySmall),
            )
          else if (!part.promptReady)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                'The agent is still writing its prompt.',
                style: text.bodySmall,
              ),
            ),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton(
                onPressed: busy ? null : skip,
                child: const Text('Skip'),
              ),
              FilledButton(
                onPressed: busy || !part.promptReady
                    ? null
                    : () => showDialog<void>(
                        context: context,
                        builder: (_) => _MakeDialog(f, tab, part),
                      ),
                child: const Text('Make tab…'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// The card above an agent's screen: no higher than maxHeight, and
/// scrolled within it, so that a long plan or error leaves the screen and
/// the keys their room.
class SpinoffBanner extends StatelessWidget {
  const SpinoffBanner(this.f, this.tab, {required this.maxHeight, super.key});

  final FolderState f;
  final NerdrTab tab;
  final double maxHeight;

  @override
  Widget build(BuildContext context) => Material(
    color: Theme.of(context).colorScheme.surfaceContainerHigh,
    child: ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxHeight),
      child: SingleChildScrollView(child: SpinoffCard(f, tab)),
    ),
  );
}

String _commits(int n) => n == 1 ? 'its commit' : 'its $n commits';

/// The branch, agent and start of the tab to make for part.
class _MakeDialog extends StatefulWidget {
  const _MakeDialog(this.f, this.tab, this.part);

  final FolderState f;
  final NerdrTab tab;
  final SpinoffPart part;

  @override
  State<_MakeDialog> createState() => _MakeDialogState();
}

class _MakeDialogState extends State<_MakeDialog> {
  late final branch = TextEditingController(
    text: widget.tab.spinoff?.failed?.branch.isNotEmpty == true
        ? widget.tab.spinoff!.failed!.branch
        : widget.part.branch,
  );
  String? agent;
  bool reuse = true;
  bool sending = false;

  @override
  void dispose() {
    branch.dispose();
    super.dispose();
  }

  Future<void> _make() async {
    setState(() => sending = true);
    final ok = await attempt(
      context,
      () => AppScope.of(context).hub.request(widget.f.id, 'spinoff_create', {
        'tab': widget.tab.id,
        'part': widget.part.id,
        'branch': branch.text.trim(),
        'kind': ?agent,
        if (widget.part.commits.isNotEmpty) 'reuse': reuse,
      }),
    );
    if (!mounted) return;
    if (ok) {
      Navigator.of(context).pop();
    } else {
      setState(() => sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    // Only those that may take the part: in a sandbox, for one sent from
    // a sandbox.
    final agents = widget.part.kindsOf(
      widget.f.state?.agents ?? const <String>[],
    );
    if (!agents.contains(agent)) {
      final own = widget.tab.ownAgent?.kind;
      agent = agents.contains(widget.part.kind)
          ? widget.part.kind
          : agents.contains(own)
          ? own
          : agents.firstOrNull;
    }
    final commits = widget.part.commits;
    return AlertDialog(
      title: const Text('New tab'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            controller: branch,
            autocorrect: false,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(
              labelText: 'Branch',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 16),
          if (agents.isNotEmpty)
            DropdownButtonFormField<String>(
              initialValue: agent,
              decoration: const InputDecoration(
                labelText: 'Agent',
                border: OutlineInputBorder(),
              ),
              items: [
                for (final a in agents)
                  DropdownMenuItem(value: a, child: Text(a)),
              ],
              onChanged: (a) => setState(() => agent = a),
            )
          else
            Text(
              widget.part.sandboxed
                  ? 'An agent in a sandbox sent this part, and no agent here '
                        'is set sandboxed: skip it, or set one so.'
                  : 'No agent here can take this part.',
              style: Theme.of(context).textTheme.bodyMedium
                  ?.copyWith(color: Theme.of(context).colorScheme.error),
            ),
          if (widget.part.sandboxed && agents.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                'Sent from a sandbox: only an agent set sandboxed can take it.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          if (commits.isNotEmpty)
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text('Start with ${_commits(commits.length)}'),
              subtitle: const Text('Otherwise the branch is written anew.'),
              value: reuse,
              onChanged: (on) => setState(() => reuse = on),
            ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: sending || agent == null || branch.text.trim().isEmpty
              ? null
              : _make,
          child: const Text('Make tab'),
        ),
      ],
    );
  }
}
