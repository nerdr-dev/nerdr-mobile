import 'package:material_ui/material_ui.dart';

import '../folder_state.dart';
import '../protocol/models.dart';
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

/// A row of the folder's tabs, each with its light, to switch between
/// them from an agent's screen; and, under it, the agents of this tab
/// when it has more than one, so one that is started shows at once.
class TabStrip extends StatefulWidget implements PreferredSizeWidget {
  const TabStrip({
    super.key,
    required this.folder,
    required this.tabId,
    required this.agentId,
    required this.many,
  });

  final FolderState folder;
  final String? tabId;
  final String? agentId;

  /// Whether the row of the tab's agents is shown, for the height.
  final bool many;

  static const rowHeight = 44.0;

  @override
  Size get preferredSize => Size.fromHeight(rowHeight * (many ? 2 : 1));

  @override
  State<TabStrip> createState() => _TabStripState();
}

class _TabStripState extends State<TabStrip> {
  final _current = GlobalKey();
  final _currentAgent = GlobalKey();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      for (final k in [_current, _currentAgent]) {
        if (k.currentContext case final c?) {
          Scrollable.ensureVisible(c, alignment: 0.5);
        }
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final tabs = [for (final g in tabsByRepo(widget.folder.tabs)) ...g.tabs];
    final here = widget.folder.tab(widget.tabId ?? '');
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _row([
          for (final t in tabs)
            _Chip(
              key: t.id == widget.tabId ? _current : null,
              light: t.lit,
              label: t.name,
              selected: t.id == widget.tabId,
              tip: t.repo.isEmpty ? t.name : '${t.repo} · ${t.name}',
              onTap: t.id == widget.tabId ? null : () => _openTab(context, t),
            ),
        ]),
        if (widget.many && here != null)
          _row([
            for (final a in here.agents)
              _Chip(
                key: a.id == widget.agentId ? _currentAgent : null,
                light: a.state,
                label: a.label,
                selected: a.id == widget.agentId,
                tip: '${a.label} ${agentLook(context, a.state).text}',
                onTap: a.id == widget.agentId
                    ? null
                    : () => _openAgent(context, a.id, here.id),
              ),
          ]),
      ],
    );
  }

  Widget _row(List<Widget> chips) => SizedBox(
    height: TabStrip.rowHeight,
    child: ListView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      children: chips,
    ),
  );

  void _openTab(BuildContext context, NerdrTab t) {
    final a = agentToOpen(t);
    if (a == null) {
      _replace(context, TabScreen(folder: widget.folder.folder, tabId: t.id));
    } else {
      _openAgent(context, a.id, t.id);
    }
  }

  void _openAgent(BuildContext context, String agentId, String tabId) =>
      _replace(
        context,
        AgentScreen(
          folder: widget.folder.folder,
          agentId: agentId,
          tabId: tabId,
        ),
      );

  /// Switches in place, without an animation or a step to go back.
  void _replace(BuildContext context, Widget screen) =>
      Navigator.of(context).pushReplacement(
        PageRouteBuilder<void>(
          pageBuilder: (_, _, _) => screen,
          transitionDuration: Duration.zero,
          reverseTransitionDuration: Duration.zero,
        ),
      );
}

class _Chip extends StatelessWidget {
  const _Chip({
    super.key,
    required this.light,
    required this.label,
    required this.selected,
    required this.tip,
    required this.onTap,
  });

  final String light, label, tip;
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
                  AgentStateIcon(light, size: 16, tip: ''),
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
