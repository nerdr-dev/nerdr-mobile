import 'package:material_ui/material_ui.dart';

import '../folder_state.dart';
import '../protocol/models.dart';
import '../hub.dart';
import 'agent.dart';
import 'common.dart';
import 'tab.dart';

/// The agent of a tab to open when switching to it: the one that needs
/// you most, as the tab's light is made; reviewers only when there is no
/// other.
Agent? agentToOpen(NerdrTab t) {
  Agent? best;
  for (final a in t.agents) {
    if (best == null ||
        (best.reviewer && !a.reviewer) ||
        (best.reviewer == a.reviewer &&
            inTabRank(a.state) > inTabRank(best.state))) {
      best = a;
    }
  }
  return best;
}

/// Switches to screen in place, without an animation or a step to go
/// back.
void switchTo(BuildContext context, Widget screen) =>
    Navigator.of(context).pushReplacement(
      PageRouteBuilder<void>(
        pageBuilder: (_, _, _) => screen,
        transitionDuration: Duration.zero,
        reverseTransitionDuration: Duration.zero,
      ),
    );

/// Switches to a tab: to the agent of it that needs you most, or to the
/// tab itself when it has none.
void switchToTab(BuildContext context, String place, NerdrTab t) {
  final a = agentToOpen(t);
  switchTo(
    context,
    a == null
        ? TabScreen(place: place, tabId: t.id)
        : AgentScreen(place: place, agentId: a.id, tabId: t.id),
  );
}

/// A row of the panes of one tab, its agents and terminals, each with its
/// light, to switch between them from one of their screens. Shown only
/// when the tab has more than one: see [PaneStrip.shows].
class PaneStrip extends StatefulWidget implements PreferredSizeWidget {
  const PaneStrip({
    super.key,
    required this.place,
    required this.tab,
    this.agentId,
    this.terminalId,
  });

  final String place;
  final NerdrTab tab;

  /// The pane shown now.
  final String? agentId, terminalId;

  static const rowHeight = 44.0;

  /// Whether tab has other panes than the one shown, to switch to.
  static bool shows(NerdrTab? tab) =>
      tab != null && tab.agents.length + tab.terminals.length > 1;

  @override
  Size get preferredSize => const Size.fromHeight(rowHeight);

  @override
  State<PaneStrip> createState() => _PaneStripState();
}

class _PaneStripState extends State<PaneStrip> {
  final _current = GlobalKey();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_current.currentContext case final c?) {
        Scrollable.ensureVisible(c, alignment: 0.5);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.tab;
    return SizedBox(
      height: PaneStrip.rowHeight,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        children: [
          for (final a in t.agents)
            _Chip(
              key: a.id == widget.agentId ? _current : null,
              lead: AgentStateIcon(a.state, size: 16, tip: ''),
              label: a.reviewer ? '${a.label} review' : a.label,
              selected: a.id == widget.agentId,
              tip: '${a.label} ${agentLook(context, a.state).text}',
              onTap: a.id == widget.agentId
                  ? null
                  : () => switchTo(
                      context,
                      AgentScreen(
                        place: widget.place,
                        agentId: a.id,
                        tabId: t.id,
                      ),
                    ),
            ),
          for (final term in t.terminals)
            _Chip(
              key: term.id == widget.terminalId ? _current : null,
              lead: Icon(
                term.running ? Icons.terminal : Icons.stop_circle_outlined,
                size: 16,
              ),
              label: term.name.isEmpty ? 'terminal' : term.name,
              selected: term.id == widget.terminalId,
              tip: term.command.isEmpty ? term.name : term.command,
              onTap: term.id == widget.terminalId
                  ? null
                  : () => switchTo(
                      context,
                      AgentScreen(
                        place: widget.place,
                        terminal: term,
                        tabId: t.id,
                      ),
                    ),
            ),
        ],
      ),
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip({
    super.key,
    required this.lead,
    required this.label,
    required this.selected,
    required this.tip,
    required this.onTap,
  });

  final Widget lead;
  final String label, tip;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: Tooltip(
        message: tip,
        child: Material(
          color: selected ? cs.secondaryContainer : cs.surfaceContainerHigh,
          shape: StadiumBorder(
            side: selected ? BorderSide(color: cs.primary) : BorderSide.none,
          ),
          child: InkWell(
            customBorder: const StadiumBorder(),
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(8, 0, 12, 0),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  lead,
                  const SizedBox(width: 4),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 160),
                    child: Text(
                      label,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontWeight: selected ? FontWeight.bold : null,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// What needs the user elsewhere, as one light: red when an agent asks or
/// nerdr does, green when one is done, hollow when nothing waits. The
/// agent shown now, [except] in the folder [place], is left out: it is
/// in sight. IDs are a folder's own: another folder can have the same.
({String light, int count}) needsYouElsewhere(
  Iterable<FolderState> folders, {
  String? place,
  String? except,
}) {
  var asks = 0, done = 0;
  for (final f in folders) {
    asks += f.questions.length;
    for (final w in f.waiting) {
      if (w.agent.id == except && (place == null || f.id == place)) continue;
      if (w.agent.state == AgentStates.blocked) {
        asks++;
      } else {
        done++;
      }
    }
  }
  final light = asks > 0
      ? AgentStates.blocked
      : done > 0
      ? AgentStates.done
      : AgentStates.idle;
  return (light: light, count: asks + done);
}

/// The light of what needs the user elsewhere; tapped, the list of every
/// worktree, by repository, to switch to one.
class NeedsYouButton extends StatelessWidget {
  const NeedsYouButton({
    super.key,
    required this.hub,
    required this.place,
    this.tabId,
    this.agentId,
  });

  final Hub hub;

  /// Where the user is now: the folder, and its tab and agent.
  final String place;
  final String? tabId, agentId;

  @override
  Widget build(BuildContext context) {
    final n = needsYouElsewhere(
      hub.folders.values,
      place: place,
      except: agentId,
    );
    final tip = switch (n.light) {
      AgentStates.blocked => 'Something asks you',
      AgentStates.done => 'Something is done',
      _ => 'Nothing waits for you',
    };
    return IconButton(
      tooltip: '$tip: every worktree',
      onPressed: () => showWorktrees(context, hub, place: place, tabId: tabId),
      icon: Badge(
        isLabelVisible: n.count > 0,
        label: Text('${n.count}'),
        backgroundColor: agentLook(context, n.light).color,
        textColor: Colors.black,
        child: AgentStateIcon(n.light, size: 24, tip: ''),
      ),
    );
  }
}

/// Every worktree of every folder, of every server, by repository, to
/// switch to one.
///
/// The tab shown now is [tabId] of the folder [place]: tab IDs are a
/// folder's own, and two servers' can be the same.
Future<void> showWorktrees(
  BuildContext context,
  Hub hub, {
  String? place,
  String? tabId,
}) => showModalBottomSheet<void>(
  context: context,
  isScrollControlled: true,
  showDragHandle: true,
  builder: (sheet) => DraggableScrollableSheet(
    expand: false,
    initialChildSize: 0.6,
    maxChildSize: 0.95,
    builder: (sheet, scroll) => ListenableBuilder(
      listenable: hub,
      builder: (sheet, _) {
        final folders = [
          for (final f in hub.folders.values)
            if (f.running && f.state != null) f,
        ];
        final small = Theme.of(sheet).textTheme.labelLarge;
        return ListView(
          controller: scroll,
          children: [
            for (final f in folders) ...[
              if (folders.length > 1)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                  child: Text(
                    placeName(hub, f),
                    style: Theme.of(sheet).textTheme.titleSmall,
                  ),
                ),
              for (final g in tabsByRepo(f.tabs)) ...[
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                  child: Row(
                    children: [
                      AgentStateIcon(groupLit(g.tabs), size: 16, tip: ''),
                      const SizedBox(width: 6),
                      Text(
                        g.repo.isEmpty ? 'No repository' : g.repo,
                        style: small,
                      ),
                    ],
                  ),
                ),
                for (final t in g.tabs)
                  ListTile(
                    dense: true,
                    selected: f.id == place && t.id == tabId,
                    leading: AgentStateIcon(t.lit),
                    title: Text(t.name, overflow: TextOverflow.ellipsis),
                    subtitle: t.status.isEmpty
                        ? null
                        : Text(
                            t.status,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                    onTap: () {
                      Navigator.of(sheet).pop();
                      if (f.id != place || t.id != tabId) {
                        switchToTab(context, f.id, t);
                      }
                    },
                  ),
              ],
            ],
            const SizedBox(height: 16),
          ],
        );
      },
    ),
  ),
);
