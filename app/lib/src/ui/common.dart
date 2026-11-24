import 'package:material_ui/material_ui.dart';

import '../folder_state.dart';
import '../hub.dart';
import '../protocol/models.dart';
import '../session.dart';

/// A list's padding on a screen: all around, and below it room for
/// Android's buttons or gesture bar, which the app is drawn under. A
/// ListView given padding of its own leaves that out.
EdgeInsets screenPadding(
  BuildContext context, {
  double all = 16,
  double bottom = 16,
}) => EdgeInsets.fromLTRB(
  all,
  all,
  all,
  bottom + MediaQuery.paddingOf(context).bottom,
);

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

/// Where a folder's nerdr is: its server, when the app has several, and
/// the machine the server reaches it on, when it is another; "" for the
/// one server's own machine.
String placeWhere(Hub hub, FolderState f) {
  final server = hub.sessions.length > 1
      ? hub.session(f.server)?.server?.label
      : null;
  return [?server, ?f.machine].join(' › ');
}

/// A folder's name where those of several servers and machines are shown
/// together: its last part, and where it is.
String placeName(Hub hub, FolderState f) {
  final name = f.folder.isEmpty ? '' : baseName(f.folder);
  final where = placeWhere(hub, f);
  if (where.isEmpty) return name;
  return name.isEmpty ? where : '$name · $where';
}

/// How an agent's state is shown: the light nerdr shows for it, in the
/// same xterm colours (internal/app/view.go in nerdr). A filled dot wants
/// a look (working, asks you, done and not seen yet); a hollow one has
/// been seen or has nothing to show.
({String glyph, Color color, String text}) agentLook(
  BuildContext context,
  String state,
) => switch (state) {
  AgentStates.blocked => (glyph: '●', color: NerdrColors.red, text: 'asks you'),
  AgentStates.done => (glyph: '●', color: NerdrColors.green, text: 'done'),
  AgentStates.working => (
    glyph: '●',
    color: NerdrColors.yellow,
    text: 'working',
  ),
  AgentStates.background => (
    glyph: '●',
    color: NerdrColors.cyan,
    text: 'in the background',
  ),
  AgentStates.idle => (glyph: '○', color: NerdrColors.green, text: 'idle'),
  AgentStates.starting => (
    glyph: '○',
    color: NerdrColors.grey,
    text: 'starting',
  ),
  AgentStates.asleep => (glyph: 'z', color: NerdrColors.blue, text: 'asleep'),
  AgentStates.exited => (
    glyph: '◌',
    color: NerdrColors.darkGrey,
    text: 'exited',
  ),
  _ => (glyph: '○', color: NerdrColors.grey, text: state),
};

/// The colours of nerdr's lights: xterm-256 colours 196, 46, 220, 45, 244,
/// 239 and 67.
abstract final class NerdrColors {
  static const red = Color(0xFFFF0000);
  static const green = Color(0xFF00FF00);
  static const yellow = Color(0xFFFFD700);
  static const cyan = Color(0xFF00D7FF);
  static const grey = Color(0xFF808080);
  static const darkGrey = Color(0xFF4E4E4E);
  static const blue = Color(0xFF5F87AF);
}

/// The light of an agent's state, as nerdr draws it.
class AgentStateIcon extends StatelessWidget {
  const AgentStateIcon(this.state, {super.key, this.size = 20, this.tip});

  final String state;
  final double size;

  /// Shown on a long press; the state's text when not given, and none
  /// when empty.
  final String? tip;

  @override
  Widget build(BuildContext context) {
    final l = agentLook(context, state);
    final light = SizedBox(
      width: size,
      height: size,
      child: Center(
        child: Text(
          l.glyph,
          textScaler: TextScaler.noScaling,
          style: TextStyle(
            color: l.color,
            fontSize: size * 0.8,
            height: 1,
            fontWeight: l.glyph == 'z' ? FontWeight.bold : null,
          ),
        ),
      ),
    );
    final message = tip ?? l.text;
    return message.isEmpty ? light : Tooltip(message: message, child: light);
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

/// The state of a connection, or of all together, small, for the app
/// bar.
class LinkChip extends StatelessWidget {
  const LinkChip(this.link, {super.key, this.error});

  /// The connection of session; off when there is none.
  LinkChip.of(Session? session, {Key? key})
    : this(session?.link ?? Link.off, key: key, error: session?.error);

  final Link link;
  final String? error;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final (icon, color, tip) = switch (link) {
      Link.connected => (Icons.cloud_done, Colors.green, 'Connected'),
      Link.connecting => (Icons.cloud_sync, cs.primary, 'Connecting'),
      Link.waiting => (Icons.cloud_off, cs.error, error ?? 'Not connected'),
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

/// Rows grouped in one rounded frame, a little lighter than the page, with
/// a thin line between them from the text on: the inset grouped list.
class GroupCard extends StatelessWidget {
  const GroupCard({super.key, required this.children, this.indent = 56});

  final List<Widget> children;

  /// Where the line between two rows starts; past a ListTile's leading.
  final double indent;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
      child: Material(
        color: cs.surfaceContainer,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final (i, c) in children.indexed) ...[
                if (i > 0)
                  Divider(
                    height: 1,
                    thickness: 0.5,
                    indent: indent,
                    endIndent: 16,
                    color: cs.outlineVariant,
                  ),
                c,
              ],
            ],
          ),
        ),
      ),
    );
  }
}
