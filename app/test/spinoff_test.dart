import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/src/folder_state.dart';
import 'package:mobile/src/protocol/client.dart';
import 'package:mobile/src/protocol/models.dart';

Map<String, dynamic> _spinoff({bool ready = true}) => {
  'parts': [
    {
      'id': 'p1',
      'branch': 'fix/a',
      'summary': 'Fixes a.',
      'commits': ['abc1234'],
      'prompt_ready': ready,
    },
    {'id': 'p2', 'branch': 'docs/b'},
  ],
  'busy': '',
};

FolderState _folder({Object? spinoff}) =>
    FolderState('/f')
      ..state = NerdrState.fromJson({
        'root': '/f',
        'tabs': [
          {
            'id': 't',
            'name': 'main-work',
            'agents': [
              {'id': 'a', 'num': 1, 'kind': 'claude', 'state': 'blocked'},
              {
                'id': 'r',
                'num': 2,
                'kind': 'codex',
                'state': 'blocked',
                'reviewer': true,
              },
            ],
            'spinoff': ?spinoff,
          },
        ],
        'waiting': ['a'],
        'questions': <dynamic>[],
        'agents': ['claude', 'codex'],
      });

void main() {
  test('a tab says the parts waiting to be split off', () {
    final f = _folder(spinoff: _spinoff(ready: false));
    final s = f.tabs.single.spinoff!;
    expect([for (final p in s.parts) p.branch], ['fix/a', 'docs/b']);
    expect(s.first!.commits, ['abc1234']);
    expect(s.first!.promptReady, isFalse);
    expect(s.failed, isNull);
    expect(f.spinoffs.single.id, 't');
  });

  test('the agent waiting for its parts is shown by them, not as asking', () {
    final f = _folder(spinoff: _spinoff());
    final own = f.waiting.firstWhere((w) => w.agent.id == 'a');
    final reviewer = f.waiting.firstWhere((w) => w.agent.id == 'r');
    expect(f.waitsForSpinoff(own), isTrue);
    // A reviewer that asks, asks on its own screen.
    expect(f.waitsForSpinoff(reviewer), isFalse);
  });

  test('a nerdr that does not say has no spinoff', () {
    final f = _folder();
    expect(f.tabs.single.spinoff, isNull);
    expect(f.spinoffs, isEmpty);
    expect(f.waitsForSpinoff(f.waiting.first), isFalse);
  });

  test('the spinoff event sets the parts, and takes them away', () {
    final f = _folder();
    expect(
      f.apply(
        Event({'event': 'spinoff', 'tab_id': 't', 'spinoff': _spinoff()}),
      ),
      isTrue,
    );
    expect(f.tabs.single.spinoff!.parts, hasLength(2));
    // An agent event keeps them.
    f.apply(
      Event({
        'event': 'agent',
        'tab_id': 't',
        'agent': {'id': 'a', 'num': 1, 'kind': 'claude', 'state': 'blocked'},
      }),
    );
    expect(f.tabs.single.spinoff, isNotNull);

    f.apply(
      Event({
        'event': 'spinoff',
        'tab_id': 't',
        'spinoff': {
          'parts': [
            {'id': 'p2', 'branch': 'docs/b', 'prompt_ready': true},
          ],
          'busy': 'making docs/b…',
          'failed': {'branch': 'docs/b', 'err': 'the branch is taken'},
        },
      }),
    );
    final s = f.tabs.single.spinoff!;
    expect(s.first!.id, 'p2');
    expect(s.busy, 'making docs/b…');
    expect(s.failed, (branch: 'docs/b', err: 'the branch is taken'));

    f.apply(Event({'event': 'spinoff', 'tab_id': 't', 'spinoff': null}));
    expect(f.tabs.single.spinoff, isNull);
  });

  test('a spinoff of no parts is none', () {
    final f = _folder(spinoff: {'parts': <dynamic>[]});
    expect(f.tabs.single.spinoff, isNull);
  });

  test('a part says the agents that may take it, and how far the plan is', () {
    final f = _folder(
      spinoff: {
        'done': 2,
        'parts': [
          {
            'id': 'p3',
            'branch': 'c',
            'sandboxed': true,
            'kinds': ['codex'],
            'kind': 'codex',
            'in_repos': ['api'],
          },
        ],
      },
    );
    final s = f.tabs.single.spinoff!;
    expect(s.done, 2);
    final p = s.first!;
    expect(p.kindsOf(['claude', 'codex']), ['codex']);
    expect(p.kind, 'codex');
    expect(p.inRepos, ['api']);
    // From a nerdr that does not say, every agent there is.
    expect(SpinoffPart.fromJson({'id': 'x'}).kindsOf(['claude', 'codex']), [
      'claude',
      'codex',
    ]);
    expect(
      SpinoffPart.fromJson({'id': 'x', 'kinds': []}).kindsOf(['claude']),
      isEmpty,
    );
  });
}
