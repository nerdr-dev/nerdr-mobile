import 'package:material_ui/material_ui.dart';

import '../app.dart';
import '../protocol/models.dart';
import 'common.dart';
import 'publish.dart';

/// What the task asks of the agent besides, for a web app to be looked at
/// from the phone: a dev server the preview finds among the tab's.
const webAppTask =
    'This is a web app I look at from my phone, through nerdr\'s preview. '
    'Once there is something to see, start its dev server in a terminal of '
    'this tab (nerdr can start one), listening on 127.0.0.1, keep it '
    'running, and tell me its port.';

/// Makes a tab on a new branch, with an agent started on a task; or first
/// a new repository for it.
class NewTabScreen extends StatefulWidget {
  const NewTabScreen({super.key, required this.place});

  final String place;

  @override
  State<NewTabScreen> createState() => _NewTabScreenState();
}

class _NewTabScreenState extends State<NewTabScreen> {
  final branch = TextEditingController();
  final task = TextEditingController();
  final model = TextEditingController();
  List<Repo>? repos;
  String? error;
  final chosen = <String>{};
  String? agent;
  var busy = false;
  var webApp = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({String? select}) async {
    try {
      final res = await AppScope.of(context).hub.request(widget.place, 'repos');
      if (!mounted) return;
      setState(() {
        repos = NerdrState.reposFromJson(res);
        if (select != null && repos!.any((r) => r.name == select)) {
          chosen
            ..clear()
            ..add(select);
        } else if (repos!.length == 1) {
          chosen.add(repos!.single.name);
        }
      });
    } catch (e) {
      if (mounted) setState(() => error = '$e');
    }
  }

  @override
  void dispose() {
    branch.dispose();
    task.dispose();
    model.dispose();
    super.dispose();
  }

  /// Makes a new repository on the machine, and on GitHub if asked, and
  /// chooses it for the tab.
  Future<void> _newRepo() async {
    final want = await showDialog<NewRepo>(
      context: context,
      builder: (_) => const NewRepoDialog(),
    );
    if (want == null || !mounted) return;
    setState(() => busy = true);
    try {
      final res = await AppScope.of(context).hub
          .request(widget.place, 'new_repo', want.toJson());
      if (!mounted) return;
      final made = res is Map ? res : const {};
      final name = made['name'] as String? ?? want.name;
      await _load(select: name);
      if (!mounted) return;
      if (branch.text.trim().isEmpty) branch.text = 'start';
      final ghError = made['github_error'] as String?;
      final email = _emailNote(made);
      if (ghError != null && made['github_error_code'] == 'private_email') {
        // The user's private email address: refused as often as pushed.
        await showDialog<void>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Not pushed to GitHub'),
            content: SingleChildScrollView(
              child: Text('Made $name on the machine. $ghError$email'),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('OK'),
              ),
            ],
          ),
        );
        return;
      }
      if (ghError != null && ghError.isNotEmpty && made['url'] is String) {
        // On GitHub, but empty: nerdr makes no tab in it until its base
        // branch is pushed.
        await pushBase(
          context,
          widget.place,
          name,
          'main', // as new_repo makes it
          why:
              'Made $name on the machine and on GitHub, but it was not '
              'pushed: $ghError$email',
        );
        return;
      }
      showError(
        context,
        ghError != null && ghError.isNotEmpty
            ? 'Made $name on the machine, but not on GitHub: $ghError$email'
            : made['url'] is String
            ? 'Made $name, and ${made['url']}.$email'
            : 'Made $name.',
      );
    } catch (e) {
      // An older connector passes new_repo on to nerdr, which has no such op.
      if (mounted) {
        showError(
          context,
          '$e'.contains('no op')
              ? 'The connector on the machine is too old to make a '
                    'repository: update nerdr-mobile there.'
              : e,
        );
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _make() async {
    final session = AppScope.of(context).hub;
    if (chosen.isEmpty || branch.text.trim().isEmpty) {
      showError(context, 'Choose a repository, and name the branch.');
      return;
    }
    setState(() => busy = true);
    try {
      final res = await session.request(widget.place, 'new_tab', {
        'repos': chosen.toList(),
        'branch': branch.text.trim(),
        if (agent != null) 'agent': agent,
        if (model.text.trim().isNotEmpty) 'model': model.text.trim(),
        if (_task().isNotEmpty) 'task': _task(),
      });
      if (!mounted) return;
      final b = (res as Map?)?['branch'] ?? branch.text.trim();
      showError(
        context,
        'Making the tab $b. It comes in the list once its worktrees are made.',
      );
      Navigator.of(context).pop();
    } catch (e) {
      if (mounted) {
        setState(() => busy = false);
        showError(context, e);
      }
    }
  }

  String _task() => [
    task.text.trim(),
    if (webApp) webAppTask,
  ].where((s) => s.isNotEmpty).join('\n\n');

  @override
  Widget build(BuildContext context) {
    final f = AppScope.of(context).hub.folders[widget.place];
    final agents = f?.state?.agents ?? const <String>[];
    // A repository is made by the connector, on its own machine only.
    final canMakeRepo = f != null && f.machine == null;
    return Scaffold(
      appBar: AppBar(title: const Text('New tab')),
      body: switch ((repos, error)) {
        (_, final e?) => Center(child: Text(e)),
        (null, _) => const Center(child: CircularProgressIndicator()),
        (final repos?, _) => ListView(
          padding: screenPadding(context),
          children: [
            // Making a repository on GitHub takes some seconds.
            if (busy) const LinearProgressIndicator(),
            Text('Repositories', style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 8),
            if (repos.isEmpty) const Text('nerdr knows no repositories here.'),
            Wrap(
              spacing: 8,
              children: [
                if (canMakeRepo)
                  ActionChip(
                    avatar: const Icon(Icons.add),
                    label: const Text('New repository'),
                    onPressed: busy ? null : _newRepo,
                  ),
                for (final r in repos)
                  FilterChip(
                    label: Text(r.name),
                    tooltip: r.path,
                    selected: chosen.contains(r.name),
                    onSelected: (on) => setState(
                      () => on ? chosen.add(r.name) : chosen.remove(r.name),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 16),
            TextField(
              controller: branch,
              autocorrect: false,
              decoration: const InputDecoration(
                labelText: 'Branch',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 16),
            if (agents.isNotEmpty)
              DropdownButtonFormField<String>(
                initialValue: agent ?? agents.first,
                decoration: const InputDecoration(
                  labelText: 'Agent',
                  border: OutlineInputBorder(),
                ),
                items: [
                  for (final a in agents)
                    DropdownMenuItem(value: a, child: Text(a)),
                ],
                onChanged: (a) => setState(() => agent = a),
              ),
            const SizedBox(height: 16),
            TextField(
              controller: model,
              autocorrect: false,
              decoration: const InputDecoration(
                labelText: 'Model (optional)',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: task,
              minLines: 4,
              maxLines: 12,
              decoration: const InputDecoration(
                labelText: 'Task',
                alignLabelWithHint: true,
                border: OutlineInputBorder(),
              ),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('A web app to preview'),
              subtitle: const Text(
                'The agent starts its dev server, for Preview in the tab.',
              ),
              value: webApp,
              onChanged: (on) => setState(() => webApp = on),
            ),
            const SizedBox(height: 16),
            FilledButton.icon(
              icon: const Icon(Icons.add),
              label: const Text('Make the tab'),
              onPressed: busy ? null : _make,
            ),
          ],
        ),
      },
    );
  }
}

/// What new_repo did with the address the repository commits with, said
/// whether or not it was pushed: it stays so.
String _emailNote(Map<dynamic, dynamic> made) => switch (made) {
  {'email': final String e} =>
    '\n\nThe repository commits as $e, as GitHub refused your own address, '
        'which is private there.',
  {'email_error': final String e} => '\n\n$e',
  _ => '',
};

/// A repository to make, as the dialog asks for it.
class NewRepo {
  const NewRepo({required this.name, this.github = '', this.description = ''});

  final String name;

  /// "private" or "public" for a repository on GitHub too, "" for none.
  final String github;
  final String description;

  Map<String, dynamic> toJson() => {
    'name': name,
    if (github.isNotEmpty) 'github': github,
    if (description.isNotEmpty) 'description': description,
  };
}

final _repoName = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]*$');

/// Asks for a new repository's name, and whether GitHub has it too.
class NewRepoDialog extends StatefulWidget {
  const NewRepoDialog({super.key});

  @override
  State<NewRepoDialog> createState() => _NewRepoDialogState();
}

class _NewRepoDialogState extends State<NewRepoDialog> {
  final name = TextEditingController();
  final description = TextEditingController();
  var github = '';

  @override
  void dispose() {
    name.dispose();
    description.dispose();
    super.dispose();
  }

  String? get _nameError {
    final n = name.text.trim();
    if (n.isEmpty || _repoName.hasMatch(n) && !n.endsWith('.git')) return null;
    return "Letters, digits, '.', '-' and '_'";
  }

  @override
  Widget build(BuildContext context) {
    final n = name.text.trim();
    final ok = n.isNotEmpty && _nameError == null;
    return AlertDialog(
      title: const Text('New repository'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: name,
              autofocus: true,
              autocorrect: false,
              decoration: InputDecoration(
                labelText: 'Name',
                errorText: _nameError,
                border: const OutlineInputBorder(),
              ),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: description,
              minLines: 1,
              maxLines: 4,
              decoration: const InputDecoration(
                labelText: 'Description (optional)',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 16),
            Text('GitHub', style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 8),
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(value: '', label: Text('None')),
                ButtonSegment(value: 'private', label: Text('Private')),
                ButtonSegment(value: 'public', label: Text('Public')),
              ],
              selected: {github},
              onSelectionChanged: (s) => setState(() => github = s.single),
            ),
            const SizedBox(height: 8),
            Text(
              github.isEmpty
                  ? 'Made on the machine only, with a first commit. Push '
                        "it to GitHub later, from the tab's branch."
                  : 'Made on the machine, and on GitHub with gh, as origin, '
                        'the first commit pushed.',
              style: Theme.of(context).textTheme.bodySmall,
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
          onPressed: ok
              ? () => Navigator.of(context).pop(
                  NewRepo(
                    name: n,
                    github: github,
                    description: description.text.trim(),
                  ),
                )
              : null,
          child: const Text('Make'),
        ),
      ],
    );
  }
}
