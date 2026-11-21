import 'package:material_ui/material_ui.dart';

import '../protocol/models.dart';
import '../session.dart';

/// Shows what went wrong, as the connector said it.
void showError(BuildContext context, Object e) {
  if (!context.mounted) return;
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
}

/// Runs f, and says so if it fails; true when it did not.
Future<bool> attempt(BuildContext context, Future<void> Function() f) async {
  try {
    await f();
    return true;
  } catch (e) {
    if (context.mounted) showError(context, e);
    return false;
  }
}

/// The last part of a path, for a folder's name.
String baseName(String path) {
  final parts = path.split('/').where((p) => p.isNotEmpty);
  return parts.isEmpty ? path : parts.last;
}

/// How an agent's state is shown.
({IconData icon, Color color, String text}) agentLook(
  BuildContext context,
  String state,
) {
  final cs = Theme.of(context).colorScheme;
  return switch (state) {
    AgentStates.blocked => (
      icon: Icons.help,
      color: cs.error,
      text: 'asks you',
    ),
    AgentStates.done => (
      icon: Icons.check_circle,
      color: Colors.green,
      text: 'done',
    ),
    AgentStates.working => (
      icon: Icons.autorenew,
      color: cs.primary,
      text: 'working',
    ),
    AgentStates.starting => (
      icon: Icons.hourglass_top,
      color: cs.primary,
      text: 'starting',
    ),
    AgentStates.background => (
      icon: Icons.pending,
      color: cs.primary,
      text: 'in the background',
    ),
    AgentStates.idle => (
      icon: Icons.radio_button_unchecked,
      color: cs.outline,
      text: 'idle',
    ),
    AgentStates.asleep => (
      icon: Icons.bedtime,
      color: cs.outline,
      text: 'asleep',
    ),
    AgentStates.exited => (
      icon: Icons.stop_circle,
      color: cs.outline,
      text: 'exited',
    ),
    _ => (icon: Icons.circle_outlined, color: cs.outline, text: state),
  };
}

class AgentStateIcon extends StatelessWidget {
  const AgentStateIcon(this.state, {super.key});

  final String state;

  @override
  Widget build(BuildContext context) {
    final l = agentLook(context, state);
    return Icon(l.icon, color: l.color);
  }
}

/// A branch, with its pull request and CI.
class BranchLine extends StatelessWidget {
  const BranchLine(this.b, {super.key, this.showRepo = true});

  final Branch b;
  final bool showRepo;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final style = Theme.of(context).textTheme.bodySmall;
    final ci = switch (b.ci) {
      'pass' => Icon(Icons.check, size: 16, color: Colors.green),
      'fail' => Icon(Icons.close, size: 16, color: cs.error),
      'pending' => Icon(Icons.schedule, size: 16, color: cs.outline),
      _ => null,
    };
    return Wrap(
      spacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(showRepo ? '${b.repo}: ${b.branch}' : b.branch, style: style),
        Text(
          '+${b.linesAdded} −${b.linesDeleted}',
          style: style?.copyWith(color: cs.outline),
        ),
        if (b.ahead > 0 || b.behind > 0)
          Text('↑${b.ahead} ↓${b.behind}', style: style),
        if (!b.pushed) Text('not pushed', style: style),
        if (b.pr != null)
          Text(
            'PR #${b.pr}${b.prState.isEmpty || b.prState == 'OPEN' ? '' : ' ${b.prState.toLowerCase()}'}',
            style: style,
          ),
        ?ci,
      ],
    );
  }
}

/// The state of the connection, small, for the app bar.
class LinkChip extends StatelessWidget {
  const LinkChip(this.session, {super.key});

  final Session session;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final (icon, color, tip) = switch (session.link) {
      Link.connected => (Icons.cloud_done, Colors.green, 'Connected'),
      Link.connecting => (Icons.cloud_sync, cs.primary, 'Connecting'),
      Link.waiting => (
        Icons.cloud_off,
        cs.error,
        session.error ?? 'Not connected',
      ),
      Link.off => (Icons.cloud_off, cs.outline, 'Not connected'),
    };
    return Tooltip(
      message: tip,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Icon(icon, color: color),
      ),
    );
  }
}
