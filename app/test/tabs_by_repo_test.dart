import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/src/protocol/models.dart';
import 'package:mobile/src/ui/tab_strip.dart';

NerdrTab _tab(String name, List<String> repos) => NerdrTab(
  id: name,
  name: name,
  branches: [for (final r in repos) Branch(repo: r, branch: name)],
);

void main() {
  lights();
  test('a tab is named by its repositories, sorted', () {
    expect(_tab('x', ['web', 'api']).repo, 'api + web');
    expect(_tab('x', []).repo, '');
  });

  test('groups tabs by repository, both in alphabetical order', () {
    final groups = tabsByRepo([
      _tab('zeta', ['web']),
      _tab('Beta', ['nerdr']),
      _tab('both', ['web', 'api']),
      _tab('loose', []),
      _tab('alpha', ['web']),
      _tab('gamma', ['API']),
    ]);
    expect(
      [for (final g in groups) g.repo],
      ['API', 'api + web', 'nerdr', 'web', ''],
    );
    expect([for (final t in groups[3].tabs) t.name], ['alpha', 'zeta']);
  });
}

NerdrTab _with(List<String> states) => NerdrTab(
  id: 't',
  name: 't',
  agents: [
    for (final (i, s) in states.indexed)
      Agent.fromJson({
        'id': '$i',
        'num': i + 1,
        'kind': 'claude',
        'state': s.replaceFirst('r:', ''),
        'reviewer': s.startsWith('r:'),
      }),
  ],
);

void lights() {
  test('a tab is lit as in nerdr: working beats done within it', () {
    expect(_with(['done', 'working']).lit, 'working');
    expect(_with(['working', 'blocked']).lit, 'blocked');
    expect(_with(['idle', 'background']).lit, 'background');
    expect(_with([]).lit, 'exited');
    expect(_with(['idle', 'r:working']).lit, 'working');
    expect(_with(['idle', 'r:done']).lit, 'idle');
    expect(_with(['asleep']).lit, 'asleep');
    expect(_with(['asleep', 'exited']).lit, 'asleep');
  });

  test('switching to a tab opens the agent that needs you most', () {
    expect(agentToOpen(_with(['idle', 'blocked']))?.id, '1');
    expect(agentToOpen(_with(['idle', 'r:working']))?.id, '0');
    expect(agentToOpen(_with(['r:done']))?.id, '0');
    expect(agentToOpen(_with([])), isNull);
  });

  test('between tabs, done beats working', () {
    expect(
      groupLit([
        _with(['working']),
        _with(['done']),
      ]),
      'done',
    );
    expect(
      groupLit([
        _with(['done']),
        _with(['blocked']),
      ]),
      'blocked',
    );
  });
}
