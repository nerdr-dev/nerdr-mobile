import 'package:material_ui/material_ui.dart';

import '../app.dart';
import '../protocol/models.dart';
import 'common.dart';

/// How a branch is to be pushed, as the dialog asks it.
class PublishChoice {
  const PublishChoice({this.github = 'private', this.pr = true, this.to});

  /// "private" or "public": the repository GitHub gets, if it has none.
  final String github;

  /// Whether a pull request of the branch is opened.
  final bool pr;

  /// Where the dialog said the push goes: the owner/name on GitHub, or ""
  /// for a repository yet to be made there. The connector refuses the
  /// push when it would go elsewhere by then. Null when the connector
  /// could not say.
  final String? to;
}

/// Where a repository's pushes go, as `publish_where` says it.
class PublishTarget {
  const PublishTarget({this.repo = '', this.known = true});

  /// The owner/name on GitHub; "" for a repository not there yet.
  final String repo;

  /// False for a connector too old to say.
  final bool known;

  factory PublishTarget.fromJson(Object? j) =>
      PublishTarget(repo: j is Map ? j['repo'] as String? ?? '' : '');
}

/// Asks the connector where b's repository would be pushed.
Future<PublishTarget> publishTarget(
  Future<dynamic> Function(String op, Map<String, dynamic> params) request,
  Branch b,
) async {
  try {
    return PublishTarget.fromJson(
      await request('publish_where', {'repo': b.repo}),
    );
  } catch (e) {
    // A connector from before it could say passes the request to nerdr,
    // which has no such op: pushed as it was then. Only that answer, as
    // nerdr words it: any other failure can name a repository or a
    // folder, in any words, and must not let a push go unchecked.
    if ('$e'.startsWith('no op "publish_where"')) {
      return const PublishTarget(known: false);
    }
    rethrow;
  }
}

/// Pushes the tab's branch b, and its repository's base branch, to
/// GitHub; a repository with no origin is first made there, with gh on
/// the machine.
Future<void> publishBranch(BuildContext context, String place, Branch b) async {
  final hub = AppScope.of(context).hub;
  // Asked once, not at each build of the dialog, which hears how it went.
  final target = publishTarget((op, p) => hub.request(place, op, p), b)
    ..ignore();
  final choice = await showDialog<PublishChoice>(
    context: context,
    builder: (_) => PublishDialog(branch: b, target: target),
  );
  if (choice == null || !context.mounted) return;
  showError(context, 'Pushing ${b.repo}: ${b.branch}…');
  try {
    final res = await hub.request(place, 'publish_repo', {
      'repo': b.repo,
      'branch': b.branch,
      'github': choice.github,
      'pr': choice.pr,
      'to': ?choice.to,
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

/// Says where the push goes, and asks whether a pull request is opened,
/// and, for a repository not on GitHub yet, whether it is private or
/// public there.
///
/// Where it goes is what the repository's config says, which an agent can
/// write: so it is shown before anything is pushed, and Push waits for it.
class PublishDialog extends StatefulWidget {
  const PublishDialog({super.key, required this.branch, required this.target});

  final Branch branch;

  /// Where the repository would be pushed, as [publishTarget] asks it.
  final Future<PublishTarget> target;

  @override
  State<PublishDialog> createState() => _PublishDialogState();
}

class _PublishDialogState extends State<PublishDialog> {
  var github = 'private';
  var pr = true;
  PublishTarget? target;
  String? error;

  @override
  void initState() {
    super.initState();
    widget.target.then(
      (t) {
        if (mounted) setState(() => target = t);
      },
      onError: (Object e) {
        if (mounted) setState(() => error = '$e');
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final b = widget.branch;
    final theme = Theme.of(context);
    final small = theme.textTheme.bodySmall;
    final t = target;
    // Made on GitHub first: not there yet, or not known to be.
    final make = t != null && t.repo.isEmpty;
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
            if (error != null)
              Text(
                'Where it would be pushed could not be told: $error',
                style: TextStyle(color: theme.colorScheme.error),
              )
            else if (t == null)
              const LinearProgressIndicator()
            else if (!make) ...[
              Text('To the repository on GitHub:', style: small),
              const SizedBox(height: 4),
              Text(
                t.repo,
                key: const Key('publish-target'),
                style: theme.textTheme.titleMedium,
              ),
            ] else ...[
              Text(
                t.known
                    ? '${b.repo} is not on GitHub yet. It is made there:'
                    : 'If ${b.repo} is not on GitHub yet, it is made there:',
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
            ],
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
          onPressed: t == null
              ? null
              : () => Navigator.of(context).pop(
                  PublishChoice(
                    github: github,
                    pr: pr,
                    to: t.known ? t.repo : null,
                  ),
                ),
          child: const Text('Push'),
        ),
      ],
    );
  }
}
