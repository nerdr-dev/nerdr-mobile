import 'package:material_ui/material_ui.dart';

import '../app.dart';
import '../protocol/models.dart';
import 'common.dart';

/// How a branch is to be pushed, as the dialog asks it.
class PublishChoice {
  const PublishChoice({this.github = 'private', this.pr = true});

  /// "private" or "public": the repository GitHub gets, if it has none.
  final String github;

  /// Whether a pull request of the branch is opened.
  final bool pr;
}

/// Pushes the tab's branch b, and its repository's base branch, to
/// GitHub; a repository with no origin is first made there, with gh on
/// the machine.
Future<void> publishBranch(BuildContext context, String place, Branch b) async {
  final choice = await showDialog<PublishChoice>(
    context: context,
    builder: (_) => PublishDialog(branch: b),
  );
  if (choice == null || !context.mounted) return;
  showError(context, 'Pushing ${b.repo}: ${b.branch}…');
  try {
    final res = await AppScope.of(context).hub.request(place, 'publish_repo', {
      'repo': b.repo,
      'branch': b.branch,
      'github': choice.github,
      'pr': choice.pr,
    });
    if (context.mounted) showError(context, publishedText(res));
  } catch (e) {
    if (!context.mounted) return;
    showError(
      context,
      '$e'.contains('no op')
          ? 'The connector on the machine is too old to push to GitHub: '
                'update nerdr-mobile there.'
          : e,
    );
  }
}

/// Whether there is something to push of b: a branch with no pull
/// request yet, pushed or not (its pull request can be opened again after
/// it failed), or commits after its open one.
bool canPublish(Branch b) => b.prUrl.isEmpty
    ? b.prState.isEmpty || b.prState == 'CLOSED'
    : b.prState == 'OPEN' && (b.commitsAfterPr > 0 || !b.pushed);

/// What publish_repo did, said in a line.
String publishedText(Object? res) {
  final m = res is Map ? res : const {};
  final pushed = [for (final b in m['pushed'] as List? ?? const []) '$b'];
  final parts = [
    if (m['made'] == true) 'Made ${m['url'] ?? 'the repository'} on GitHub',
    if (pushed.isNotEmpty) 'pushed ${pushed.join(' and ')}',
    if (m['pr'] case final String pr when pr.isNotEmpty)
      m['pr_was_open'] == true ? '$pr was open already' : 'opened $pr',
  ];
  var s = parts.isEmpty ? 'Nothing to push.' : '${parts.join(', ')}.';
  s = s[0].toUpperCase() + s.substring(1);
  if (m['uncommitted'] case final int n when n > 0) {
    s +=
        ' $n file${n == 1 ? ' has' : 's have'} changes not committed, '
        'and not pushed: ask the agent to commit them, and push again.';
  }
  for (final k in ['uncommitted_error', 'local_error']) {
    if (m[k] case final String e when e.isNotEmpty) s += ' $e';
  }
  return s;
}

/// Asks whether GitHub's repository is private or public, and whether a
/// pull request is opened.
class PublishDialog extends StatefulWidget {
  const PublishDialog({super.key, required this.branch});

  final Branch branch;

  @override
  State<PublishDialog> createState() => _PublishDialogState();
}

class _PublishDialogState extends State<PublishDialog> {
  var github = 'private';
  var pr = true;

  @override
  Widget build(BuildContext context) {
    final b = widget.branch;
    final small = Theme.of(context).textTheme.bodySmall;
    return AlertDialog(
      title: const Text('Push to GitHub'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Pushes ${b.branch}, and the base branch of ${b.repo}. Only '
              'what is committed is pushed.',
            ),
            const SizedBox(height: 16),
            Text(
              'If ${b.repo} is not on GitHub yet, it is made there:',
              style: small,
            ),
            const SizedBox(height: 8),
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(value: 'private', label: Text('Private')),
                ButtonSegment(value: 'public', label: Text('Public')),
              ],
              selected: {github},
              onSelectionChanged: (s) => setState(() => github = s.single),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Open a pull request'),
              value: pr,
              onChanged: (on) => setState(() => pr = on),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () =>
              Navigator.of(context).pop(PublishChoice(github: github, pr: pr)),
          child: const Text('Push'),
        ),
      ],
    );
  }
}
