import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile/src/folder_state.dart';
import 'package:mobile/src/protocol/models.dart';
import 'package:mobile/src/ui/tab_strip.dart';

Agent _agent(String id, int n, String state) =>
    Agent.fromJson({'id': id, 'num': n, 'kind': 'claude', 'state': state});

void main() {
  testWidgets('shows the tabs with their lights, and this tab\'s agents', (
    tester,
  ) async {
    final f = FolderState('/home/me/develop')
      ..state = NerdrState(
        root: '/home/me/develop',
        tabs: [
          NerdrTab(
            id: 'a',
            name: 'fix-login',
            agents: [_agent('a1', 1, 'working'), _agent('a2', 2, 'blocked')],
            branches: [Branch(repo: 'web', branch: 'fix-login')],
          ),
          NerdrTab(
            id: 'b',
            name: 'ci-cache',
            agents: [_agent('b1', 1, 'done')],
            branches: [Branch(repo: 'api', branch: 'ci-cache')],
          ),
        ],
        waiting: [],
        questions: [],
        agents: [],
      );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          appBar: AppBar(
            title: const Text('x'),
            bottom: TabStrip(folder: f, tabId: 'a', agentId: 'a1', many: true),
          ),
        ),
      ),
    );
    expect(find.text('fix-login'), findsOneWidget);
    expect(find.text('ci-cache'), findsOneWidget);
    expect(find.text('1:claude'), findsOneWidget);
    expect(find.text('2:claude'), findsOneWidget);
    // api sorts before web.
    expect(
      tester.getTopLeft(find.text('ci-cache')).dx,
      lessThan(tester.getTopLeft(find.text('fix-login')).dx),
    );
  });
}
