import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/src/folder_state.dart';
import 'package:mobile/src/protocol/models.dart';

Agent _agent(String id, String state, {bool reviewer = false}) =>
    Agent.fromJson({
      'id': id,
      'num': 1,
      'kind': 'claude',
      'state': state,
      'reviewer': reviewer,
    });

void main() {
  test('a reviewer that asks needs you too, with those that ask', () {
    final f = FolderState('/f')
      ..state = NerdrState(
        root: '/f',
        tabs: [
          NerdrTab(
            id: 't',
            name: 't',
            agents: [
              _agent('a', 'blocked'),
              _agent('b', 'done'),
              _agent('r', 'blocked', reviewer: true),
            ],
          ),
        ],
        // As nerdr gives it: without the reviewer.
        waiting: ['a', 'b'],
        questions: [],
        agents: [],
      );
    expect([for (final w in f.waiting) w.agent.id], ['a', 'r', 'b']);
  });
}
