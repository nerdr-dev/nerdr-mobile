import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/src/protocol/models.dart';
import 'package:mobile/src/ui/tab_actions.dart';

void main() {
  test('an older nerdr\'s "no op" is said plainly', () {
    expect(
      TabActions.explain(Exception('no op "close_tab"; the ops are state')),
      contains('Update nerdr'),
    );
    expect(TabActions.explain('there is no tab "x"'), 'there is no tab "x"');
  });

  test('every pane but the tab\'s first agent can be closed', () {
    final tab = NerdrTab(
      id: 't1',
      name: 'fix',
      agents: [
        Agent(id: 't1', number: 1, kind: 'claude', state: 'idle'),
        Agent(id: 't1-a2', number: 2, kind: 'codex', state: 'idle'),
      ],
      terminals: [Terminal(id: 't1-p3', name: 'terminal')],
    );
    expect(TabActions.canClosePane(tab, 't1'), isFalse);
    expect(TabActions.canClosePane(tab, 't1-a2'), isTrue);
    expect(TabActions.canClosePane(tab, 't1-p3'), isTrue);
    expect(TabActions.canClosePane(tab, 'other'), isFalse);
  });
}
