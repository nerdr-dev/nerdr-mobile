import 'package:material_ui/material_ui.dart';

import '../app.dart';
import '../protocol/models.dart';
import 'common.dart';

/// Makes a tab on a new branch, with an agent started on a task.
class NewTabScreen extends StatefulWidget {
  const NewTabScreen({super.key, required this.folder});

  final String folder;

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

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final res = await AppScope.of(context).session
          .request(widget.folder, 'repos');
      if (!mounted) return;
      setState(() {
        repos = NerdrState.reposFromJson(res);
        if (repos!.length == 1) chosen.add(repos!.single.name);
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

  Future<void> _make() async {
    final session = AppScope.of(context).session;
    if (chosen.isEmpty || branch.text.trim().isEmpty) {
      showError(context, 'Choose a repository, and name the branch.');
      return;
    }
    setState(() => busy = true);
    try {
      final res = await session.request(widget.folder, 'new_tab', {
        'repos': chosen.toList(),
        'branch': branch.text.trim(),
        if (agent != null) 'agent': agent,
        if (model.text.trim().isNotEmpty) 'model': model.text.trim(),
        if (task.text.trim().isNotEmpty) 'task': task.text.trim(),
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

  @override
  Widget build(BuildContext context) {
    final f = AppScope.of(context).session.folders[widget.folder];
    final agents = f?.state?.agents ?? const <String>[];
    return Scaffold(
      appBar: AppBar(title: const Text('New tab')),
      body: switch ((repos, error)) {
        (_, final e?) => Center(child: Text(e)),
        (null, _) => const Center(child: CircularProgressIndicator()),
        (final repos?, _) => ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Text('Repositories', style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 8),
            if (repos.isEmpty) const Text('nerdr knows no repositories here.'),
            Wrap(
              spacing: 8,
              children: [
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
            const SizedBox(height: 24),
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
