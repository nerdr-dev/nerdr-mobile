import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/src/session.dart';
import 'package:mobile/src/tab_close.dart';

import 'client_test.dart' show pumpUntil;
import 'fake_connector.dart';
import 'session_test.dart' show stateOf;

void main() {
  late FakeConnector conn;
  late Session s;
  // What state answers: the tab there, or gone.
  late bool tabThere;
  late Object? Function(Map<String, dynamic>) closeAnswer;
  // A state request held back, to be answered by the test.
  Map<String, dynamic>? held;
  var hold = false;

  Object? answerState(Map<String, dynamic> req) {
    if (hold) {
      hold = false;
      held = req;
      return null;
    }
    return tabThere ? stateOf() : {...stateOf(), 'tabs': []};
  }

  setUp(() async {
    tabThere = true;
    hold = false;
    held = null;
    s = Session(() async {
      conn = FakeConnector()..welcome(['/w']);
      conn.answer(
        (req) => switch (req['op']) {
          'folders' => [
            {'folder': '/w', 'running': true, 'nerdr': 'v0.5.0'},
          ],
          'state' => answerState(req),
          'close_tab' => closeAnswer(req),
          _ => <String, dynamic>{},
        },
      );
      return conn;
    }, retries: const [Duration(milliseconds: 10)]);
    s.start();
    await pumpUntil(() => s.folders['/w']?.tab('t1') != null);
  });

  tearDown(() => s.stop());

  test('closed, with what nerdr says', () async {
    closeAnswer = (_) => {'text': 'closed fix-login'};
    final r = await closeTab(s, '/w', 't1');
    expect(r, (closed: Closed.yes, message: 'closed fix-login'));
  });

  test('an error that comes before tab_closed, the tab gone: closed', () {
    closeAnswer = (_) {
      // nerdr has closed it, and could not delete the worktree; its
      // tab_closed event has not come yet.
      tabThere = false;
      return Exception('could not delete the worktree: busy');
    };
    return closeTab(s, '/w', 't1', remove: true).then((r) {
      expect(r.closed, Closed.yes);
      expect(r.message, contains('could not delete the worktree'));
    });
  });

  test('refused, the tab still there: not closed', () async {
    closeAnswer = (_) => Exception('not closed: commits not pushed in api');
    final r = await closeTab(s, '/w', 't1', remove: true);
    expect(r.closed, Closed.no);
  });

  test('the connection breaking: not known', () async {
    final asked = Completer<void>();
    closeAnswer = (_) {
      asked.complete();
      return null;
    };
    final r = closeTab(s, '/w', 't1');
    await asked.future;
    await conn.end();
    expect((await r).closed, Closed.unknown);
  });

  test('with a fetch already on its way, waits for one after it', () async {
    // An older fetch, asked before the close, still out: its state has the
    // tab, for it was made before nerdr closed it.
    hold = true;
    final older = s.fetch('/w');
    await pumpUntil(() => held != null);
    closeAnswer = (_) {
      tabThere = false;
      return Exception('could not delete the worktree: busy');
    };
    final r = closeTab(s, '/w', 't1', remove: true);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    conn.say({'id': held!['id'], 'result': stateOf()});
    expect(await older, isTrue);
    expect((await r).closed, Closed.yes);
  });
}
