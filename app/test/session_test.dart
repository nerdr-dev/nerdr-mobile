import 'dart:async';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/src/config.dart';
import 'package:mobile/src/folder_state.dart';
import 'package:mobile/src/protocol/client.dart';
import 'package:mobile/src/protocol/models.dart';
import 'package:mobile/src/session.dart';
import 'package:mobile/src/transport.dart';
import 'package:mobile/src/ui/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'client_test.dart' show pumpUntil;
import 'fake_connector.dart';

Map<String, dynamic> agent(String id, int num, String state) => {
  'id': id,
  'num': num,
  'kind': 'claude',
  'state': state,
};

Map<String, dynamic> stateOf({
  List<String> waiting = const [],
  List<Map<String, dynamic>>? agents,
}) => {
  'root': '/w',
  'tabs': [
    {
      'id': 't1',
      'name': 'fix-login',
      'dir': '/w/fix-login',
      'agents': agents ?? [agent('t1', 1, 'working')],
      'branches': [
        {
          'repo': 'api',
          'branch': 'fix-login',
          'ahead': 2,
          'behind': 0,
          'lines_added': 10,
          'lines_deleted': 1,
          'files_changed': 1,
          'pushed': true,
          'pr': 7,
          'pr_state': 'OPEN',
          'ci': 'pass',
        },
      ],
    },
  ],
  'waiting': waiting,
  'questions': [],
  'agents': ['claude', 'codex'],
};

void main() {
  test('the folder key is the hash the connector makes', () {
    // As push.FolderKey in the connector:
    //   printf %s /home/you/develop | sha256sum | cut -c1-16
    expect(folderKey('/home/you/develop'), 'a76be302b710171f');
  });

  group('FolderState', () {
    late FolderState f;
    setUp(() {
      f = FolderState('/w');
      f.state = null;
    });

    void load([Map<String, dynamic>? s]) {
      f.state = null;
      final ok = f.apply(Event({'event': 'agent'})); // before state: ignored
      expect(ok, isTrue);
      f.state = NerdrState.fromJson(s ?? stateOf());
    }

    test('an agent changes, comes and goes', () {
      load();
      expect(
        f.apply(
          Event({
            'event': 'agent',
            'tab_id': 't1',
            'name': 'fix-login',
            'agent': agent('t1', 1, 'blocked'),
          }),
        ),
        isTrue,
      );
      expect(f.find('t1')!.agent.state, 'blocked');
      f.apply(
        Event({
          'event': 'agent',
          'tab_id': 't1',
          'name': 'renamed',
          'agent': agent('a2', 2, 'starting'),
        }),
      );
      expect(f.tab('t1')!.name, 'renamed');
      expect(f.tab('t1')!.agents.map((a) => a.label), ['1:claude', '2:claude']);
      f.apply(
        Event({
          'event': 'agent',
          'tab_id': 't1',
          'name': 'renamed',
          'agent': agent('a2', 2, 'gone'),
        }),
      );
      expect(f.tab('t1')!.agents, hasLength(1));
      // The branches stay with the tab.
      expect(f.tab('t1')!.branches.single.ci, 'pass');
    });

    test('an agent of a tab it does not know asks for the state', () {
      load();
      expect(
        f.apply(
          Event({
            'event': 'agent',
            'tab_id': 'nope',
            'name': 'x',
            'agent': agent('z', 1, 'working'),
          }),
        ),
        isFalse,
      );
    });

    test('waiting, in nerdr\'s order', () {
      load(
        stateOf(agents: [agent('t1', 1, 'done'), agent('a2', 2, 'blocked')]),
      );
      f.apply(
        Event({
          'event': 'waiting',
          'waiting': ['a2', 't1', 'unknown'],
        }),
      );
      expect(f.waiting.map((w) => w.agent.id), ['a2', 't1']);
    });

    test('tabs open, change and close', () {
      load();
      f.apply(
        Event({
          'event': 'tab_opened',
          'tab': {'id': 't2', 'name': 'new', 'dir': '/w/new', 'agents': []},
        }),
      );
      expect(f.tabs.map((t) => t.id), ['t1', 't2']);
      f.apply(
        Event({
          'event': 'tab',
          'tab': {
            'id': 't2',
            'name': 'new',
            'dir': '/w/new',
            'status': 'tests pass',
            'agents': [agent('t2', 1, 'working')],
          },
        }),
      );
      expect(f.tab('t2')!.status, 'tests pass');
      f.apply(Event({'event': 'tab_closed', 'tab_id': 't1', 'name': 'x'}));
      expect(f.tabs.map((t) => t.id), ['t2']);
    });

    test('questions come and are answered', () {
      load();
      f.apply(
        Event({
          'event': 'question',
          'question': {'id': 3, 'kind': 'plugin_run', 'text': 'Run deploy?'},
        }),
      );
      expect(f.questions.single.text, 'Run deploy?');
      f.apply(Event({'event': 'answered', 'question_id': 3}));
      expect(f.questions, isEmpty);
    });

    test('lost asks for the state', () {
      load();
      expect(f.apply(Event({'event': 'lost'})), isFalse);
    });
  });

  group('Session', () {
    late List<FakeConnector> conns;
    late Session s;
    late int connected;

    setUp(() {
      conns = [];
      connected = 0;
      s = Session(
        () async {
          final c = FakeConnector();
          conns.add(c);
          c.welcome([]);
          c.answer(
            (req) => switch (req['op']) {
              'folders' => [
                {'folder': '/w', 'running': true, 'nerdr': 'v0.5.0'},
              ],
              'state' => stateOf(),
              _ => <String, dynamic>{},
            },
          );
          return c;
        },
        onConnected: (_) async => connected++,
        retries: const [Duration(milliseconds: 10)],
      );
    });

    tearDown(() => s.stop());

    test('follows a folder from the welcome on', () async {
      s.start();
      await pumpUntil(() => s.folders['/w']?.state != null);
      expect(s.link, Link.connected);
      expect(s.folders['/w']!.nerdr, 'v0.5.0');
      expect(s.folders['/w']!.tabs.single.name, 'fix-login');
      expect(connected, 1);
    });

    test('takes the events, and the state anew after lost', () async {
      s.start();
      await pumpUntil(() => s.folders['/w']?.state != null);
      final reqs = <String>[];
      conns.last.requests.listen((r) => reqs.add(r['op'] as String));
      conns.last.say({
        'event': 'waiting',
        'waiting': ['t1'],
        'folder': '/w',
      });
      await pumpUntil(() => s.folders['/w']!.waiting.length == 1);
      expect(s.needsYou, 1);
      conns.last.say({'event': 'lost', 'folder': '/w'});
      await pumpUntil(() => reqs.contains('state'));
      await pumpUntil(() => s.folders['/w']!.waiting.isEmpty);
    });

    test('a folder found later, and one that comes back', () async {
      s.start();
      await pumpUntil(() => s.folders['/w']?.state != null);
      final reqs = <Map<String, dynamic>>[];
      conns.last.requests.listen(reqs.add);
      conns.last.say({
        'event': 'folder',
        'folder': '/w',
        'running': false,
        'error': 'the connection to nerdr ended',
      });
      await pumpUntil(() => !s.folders['/w']!.running);
      conns.last.say({
        'event': 'folder',
        'folder': '/w',
        'running': true,
        'nerdr': 'v0.5.0',
      });
      await pumpUntil(
        () => reqs.any((r) => r['op'] == 'state' && r['folder'] == '/w'),
      );
      conns.last.say({
        'event': 'folder',
        'folder': '/other',
        'running': true,
        'nerdr': 'v0.5.0',
      });
      await pumpUntil(() => s.folders['/other']?.state != null);
      expect(s.folders.keys, ['/w', '/other']);
    });

    test('starts nerdr in a folder with saved tabs', () async {
      s.dial = () async {
        final c = FakeConnector();
        conns.add(c);
        c.welcome([]);
        c.answer(
          (req) => switch (req['op']) {
            'folders' => <dynamic>[],
            'stopped' => [
              {'folder': '/old', 'tabs': 2, 'saved': '2026-11-22T22:52:11Z'},
            ],
            'start' => () {
              // As the connector: answered once nerdr runs, and the
              // folder followed from then on.
              Timer.run(
                () => c.say({
                  'event': 'folder',
                  'folder': '/old',
                  'running': true,
                  'nerdr': 'v0.6.0',
                }),
              );
              return <String, dynamic>{};
            }(),
            'state' => stateOf(),
            _ => <String, dynamic>{},
          },
        );
        return c;
      };
      s.start();
      await pumpUntil(() => s.stopped.isNotEmpty);
      expect(s.stopped.single.tabs, 2);
      final reqs = <Map<String, dynamic>>[];
      conns.last.requests.listen(reqs.add);
      final start = s.startNerdr('/old');
      expect(s.starting, contains('/old'));
      await start;
      expect(reqs.first, containsPair('op', 'start'));
      expect(reqs.first, containsPair('folder', '/old'));
      expect(s.starting, isEmpty);
      expect(s.stopped, isEmpty);
      await pumpUntil(() => s.folders['/old']?.state != null);
    });

    test('connects again when the connection drops', () async {
      s.start();
      await pumpUntil(() => s.link == Link.connected);
      await conns.last.end();
      await pumpUntil(() => conns.length == 2 && s.link == Link.connected);
      expect(connected, 2);
      expect(conns.first.closed, isTrue);
    });

    test('says why it cannot connect, and tries again', () async {
      var tries = 0;
      s.dial = () async {
        tries++;
        final c = FakeConnector()..errors = 'bash: nerdr-mobile: not found';
        unawaited(c.end());
        return c;
      };
      s.start();
      await pumpUntil(() => tries >= 2);
      expect(s.error, 'bash: nerdr-mobile: not found');
      expect(s.link, isNot(Link.connected));
    });

    test('a host key not trusted yet: waits for it, and does not try '
        'again', () async {
      var tries = 0;
      HostKey? known;
      final dial = s.dial;
      s.dial = () async {
        tries++;
        const shown = HostKey('ssh-ed25519', 'SHA256:abc');
        if (known != shown) throw HostKeyUnknown('box', shown);
        return dial();
      };
      s.start();
      await pumpUntil(() => s.untrusted != null);
      expect(s.link, Link.waiting);
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(tries, 1, reason: 'the same key would be shown again');
      expect(conns, isEmpty);
      // Back from checking the key on the machine, the dialog still open:
      // what it asks about is still what the session waits for.
      final asked = s.untrusted;
      s.resume();
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(tries, 1);
      expect(identical(s.untrusted, asked), isTrue);
      // Trusted, as the dialog does.
      known = s.untrusted!.key;
      await s.restart();
      await pumpUntil(() => s.link == Link.connected);
      expect(s.untrusted, isNull);
    });

    test('two servers of one address: the key trusted first is never put '
        'aside by the other', () async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final settings = Settings(
        await SharedPreferences.getInstance(),
        const FlutterSecureStorage(),
      );
      const first = HostKey('ssh-ed25519', 'SHA256:first');
      const other = HostKey('ssh-ed25519', 'SHA256:other');
      // Each shows its own key, and is refused one that is not trusted.
      Session waiting(HostKey shows) {
        final s = Session(() async {
          final known = settings.hostKey('box');
          if (known == null) throw HostKeyUnknown('box', shows);
          throw HostKeyChanged('box', known, shows);
        }, retries: const [Duration(seconds: 30)]);
        addTearDown(s.stop);
        return s..start();
      }

      final a = waiting(first), b = waiting(other);
      await pumpUntil(() => a.untrusted != null && b.untrusted != null);
      final askedB = b.untrusted!;
      await trustHostKey(settings, a, a.untrusted!);
      expect(settings.hostKey('box'), first);
      // The other dialog was open all along, and is answered now.
      await trustHostKey(settings, b, askedB);
      expect(settings.hostKey('box'), first);
      await pumpUntil(() => b.error != null && b.untrusted == null);
      expect(b.error, contains('has changed'));
    });

    test('sends a request to a folder', () async {
      s.start();
      await pumpUntil(() => s.link == Link.connected);
      final reqs = <Map<String, dynamic>>[];
      conns.last.requests.listen(reqs.add);
      await s.request('/w', 'seen', {'agent': 't1'});
      expect(reqs.last, {
        'id': isA<int>(),
        'op': 'seen',
        'agent': 't1',
        'folder': '/w',
      });
    });
  });
}
