import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile/src/folder_state.dart';
import 'package:mobile/src/protocol/models.dart';
import 'package:mobile/src/ui/tab_strip.dart';

Agent _agent(String id, int n, String state) =>
    Agent.fromJson({'id': id, 'num': n, 'kind': 'claude', 'state': state});

NerdrTab _login({List<Terminal> terminals = const []}) => NerdrTab(
  id: 'a',
  name: 'fix-login',
  agents: [_agent('a1', 1, 'working'), _agent('a2', 2, 'blocked')],
  terminals: terminals,
  branches: [Branch(repo: 'web', branch: 'fix-login')],
);

FolderState _folder({List<String> waiting = const [], String? id}) =>
    FolderState('/home/me/develop', id: id)
      ..state = NerdrState(
        root: '/home/me/develop',
        tabs: [
          _login(),
          NerdrTab(
            id: 'b',
            name: 'ci-cache',
            agents: [_agent('b1', 1, 'done')],
            branches: [Branch(repo: 'api', branch: 'ci-cache')],
          ),
        ],
        waiting: waiting,
        questions: [],
        agents: [],
      );

void main() {
  testWidgets('shows the tab\'s own agents and terminals, not other tabs', (
    tester,
  ) async {
    final tab = _login(
      terminals: [Terminal(id: 'x', name: 'dev server', running: true)],
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          appBar: AppBar(
            title: const Text('x'),
            bottom: PaneStrip(place: '/w', tab: tab, agentId: 'a1'),
          ),
        ),
      ),
    );
    expect(find.text('1:claude'), findsOneWidget);
    expect(find.text('2:claude'), findsOneWidget);
    expect(find.text('dev server'), findsOneWidget);
    expect(find.text('ci-cache'), findsNothing);
    expect(find.text('fix-login'), findsNothing);
  });

  test('the strip shows only when there is another pane', () {
    expect(PaneStrip.shows(null), isFalse);
    final one = NerdrTab(id: 'a', name: 'a', agents: [_agent('a1', 1, 'idle')]);
    expect(PaneStrip.shows(one), isFalse);
    expect(PaneStrip.shows(_login()), isTrue);
    final withTerminal = NerdrTab(
      id: 'a',
      name: 'a',
      agents: [_agent('a1', 1, 'idle')],
      terminals: [Terminal(id: 'x', name: 't')],
    );
    expect(PaneStrip.shows(withTerminal), isTrue);
  });

  test('what needs you elsewhere: asking outranks done, here left out', () {
    expect(needsYouElsewhere([FolderState('/empty')]).light, AgentStates.idle);
    // An agent that asks needs you, listed as waiting or not.
    expect(needsYouElsewhere([_folder()]).light, AgentStates.blocked);
    final f = _folder(waiting: ['a2', 'b1']);
    expect(needsYouElsewhere([f]), (light: AgentStates.blocked, count: 2));
    expect(needsYouElsewhere([f], except: 'a2'), (
      light: AgentStates.done,
      count: 1,
    ));
    // The same agent ID in another folder, as on another server, is
    // another agent, and needs you.
    final there = _folder(waiting: ['a2'], id: 'there');
    expect(needsYouElsewhere([f, there], place: f.id, except: 'a2').count, 2);
  });
}
