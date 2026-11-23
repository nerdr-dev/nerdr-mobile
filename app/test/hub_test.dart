import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/src/config.dart';
import 'package:mobile/src/hub.dart';
import 'package:mobile/src/protocol/client.dart';
import 'package:mobile/src/push.dart';
import 'package:mobile/src/session.dart';
import 'package:mobile/src/transport.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'client_test.dart' show pumpUntil;
import 'fake_connector.dart';

Map<String, dynamic> stateOf(String root, String tab) => {
  'root': root,
  'tabs': [
    {
      'id': tab,
      'name': tab,
      'dir': '$root/$tab',
      'agents': [
        {'id': 'a1', 'num': 1, 'kind': 'claude', 'state': 'working'},
      ],
    },
  ],
  'waiting': <String>[],
  'questions': <dynamic>[],
  'agents': ['claude'],
};

void main() {
  group('Hub', () {
    // home has /w, and gpu behind it through nerdr api --servers; box has
    // a /w of its own.
    const home = ServerConfig(id: 'h', host: 'home', user: 'me');
    const box = ServerConfig(id: 'b', host: 'box', user: 'me', name: 'Box');
    late List<ServerConfig> servers;
    late Map<String, List<FakeConnector>> conns;
    late Hub hub;

    FakeConnector connect(ServerConfig c) {
      final conn = FakeConnector();
      (conns[c.id] ??= []).add(conn);
      conn.welcome(['/w']);
      conn.answer(
        (req) => switch ((req['op'], req['machine'])) {
          ('folders', _) => [
            {
              'folder': '/w',
              'running': true,
              'nerdr': 'v1',
              'key': '${c.id}-w',
            },
            if (c.id == 'h')
              {
                'machine': 'gpu',
                'folder': '/src',
                'running': true,
                'nerdr': 'v1',
                'key': 'h-gpu',
              },
          ],
          ('stopped', _) => <dynamic>[],
          ('state', 'gpu') => stateOf('/src', 'gpu-tab'),
          ('state', _) => stateOf('/w', '${c.id}-tab'),
          _ => <String, dynamic>{},
        },
      );
      return conn;
    }

    setUp(() {
      servers = [home, box];
      conns = {};
      hub = Hub(
        () => servers,
        (c) =>
            () async => connect(c),
      );
    });

    tearDown(() => hub.dispose());

    test('connects to each server, and has the folders of all', () async {
      hub.start();
      await pumpUntil(
        () =>
            hub.folders.length == 3 &&
            hub.folders.values.every((f) => f.state != null),
      );
      expect(hub.link, Link.connected);
      final f = hub.folders.values.toList();
      expect(
        [for (final x in f) (x.server, x.machine, x.folder)],
        [('h', null, '/w'), ('h', 'gpu', '/src'), ('b', null, '/w')],
      );
      // The same folder on two servers is two, and a machine is named by
      // itself.
      expect(f.map((x) => x.id).toSet(), hasLength(3));
      expect(f[1].tabs.single.name, 'gpu-tab');
      expect(f[2].tabs.single.name, 'b-tab');

      // Notifications find their folder by the key its connector says.
      expect(hub.byKey('b-w'), same(f[2]));
      expect(hub.byKey('h-gpu'), same(f[1]));

      // A request goes to the folder's server, naming its machine.
      final home0 = <Map<String, dynamic>>[], box0 = <Map<String, dynamic>>[];
      conns['h']!.last.requests.listen(home0.add);
      conns['b']!.last.requests.listen(box0.add);
      await hub.request(f[1].id, 'seen', {'agent': 'a1'});
      await hub.request(f[2].id, 'seen', {'agent': 'a1'});
      expect(home0.single, containsPair('machine', 'gpu'));
      expect(home0.single, containsPair('folder', '/src'));
      expect(box0.single, isNot(contains('machine')));
      expect(box0.single, containsPair('folder', '/w'));

      // Only the connector's own machine can be previewed.
      expect(hub.canPreview(f[0].id), isTrue);
      expect(hub.canPreview(f[1].id), isFalse);
    });

    test('an event of a machine is applied to that machine', () async {
      hub.start();
      await pumpUntil(
        () =>
            hub.folders.values.every((f) => f.state != null) &&
            hub.folders.length == 3,
      );
      conns['h']!.last.say({
        'event': 'waiting',
        'machine': 'gpu',
        'folder': '/src',
        'waiting': ['a1'],
      });
      await pumpUntil(() => hub.needsYou == 1);
      final gpu = hub.folders.values.firstWhere((f) => f.machine == 'gpu');
      expect(gpu.waiting.single.agent.id, 'a1');
      expect(
        hub.folders.values
            .where((f) => f.machine == null)
            .every((f) => f.waiting.isEmpty),
        isTrue,
      );
    });

    test('takes servers added, changed and removed', () async {
      servers = [home];
      hub.start();
      await pumpUntil(() => hub.link == Link.connected);
      expect(hub.sessions.map((s) => s.id), ['h']);

      servers = [home, box];
      hub.sync();
      await pumpUntil(
        () => hub.sessions.length == 2 && hub.link == Link.connected,
      );

      // A new name needs no new connection; a new host does.
      servers = [
        home,
        const ServerConfig(id: 'b', host: 'box', user: 'me', name: 'Big box'),
      ];
      hub.sync();
      expect(hub.session('b')!.server!.label, 'Big box');
      expect(conns['b'], hasLength(1));
      servers = [
        home,
        const ServerConfig(id: 'b', host: 'box2', user: 'me', name: 'Big box'),
      ];
      hub.sync();
      await pumpUntil(
        () => conns['b']!.length == 2 && hub.link == Link.connected,
      );
      expect(conns['b']!.first.closed, isTrue);

      servers = [box];
      hub.sync();
      expect(hub.sessions.map((s) => s.id), ['b']);
      await pumpUntil(() => conns['h']!.last.closed);
      await pumpUntil(() => hub.folders.values.every((f) => f.server == 'b'));
    });
  });

  group('Settings', () {
    test(
      'take the one server of before into the list, with its device',
      () async {
        SharedPreferences.setMockInitialValues({
          'server': '{"host":"box","port":22,"user":"me","command":"nerdr-mobile serve"}',
          'push_device': 'dev-1',
        });
        final prefs = await SharedPreferences.getInstance();
        final settings = Settings(prefs, const FlutterSecureStorage());
        // As Settings.load does.
        await settings.migrate();
        final list = settings.servers;
        expect(list.single.host, 'box');
        expect(list.single.id, isNotEmpty);
        expect(settings.pushDevice(list.single.id), 'dev-1');
        expect(prefs.containsKey('server'), isFalse);

        // Again, nothing changes.
        await settings.migrate();
        expect(settings.servers.single.id, list.single.id);

        await settings.putServer(
          const ServerConfig(id: 'x', host: 'other', user: 'me'),
        );
        expect(settings.servers.map((s) => s.host), ['box', 'other']);
        await settings.removeServer(list.single.id);
        expect(settings.servers.map((s) => s.id), ['x']);
        expect(settings.pushDevice(list.single.id), isNull);
      },
    );
  });

  group('Settings, more', () {
    test('the first server is added to none', () async {
      SharedPreferences.setMockInitialValues({});
      final settings = Settings(
        await SharedPreferences.getInstance(),
        const FlutterSecureStorage(),
      );
      await settings.migrate();
      await settings.putServer(
        const ServerConfig(id: 'x', host: 'box', user: 'me'),
      );
      expect(settings.servers.single.host, 'box');
    });

    test('a migration stopped halfway goes on, keeping the device', () async {
      // The list was written, the device not yet.
      SharedPreferences.setMockInitialValues({
        'server': '{"host":"box","user":"me"}',
        'push_device': 'dev-1',
        'servers': '[{"id":"s1","host":"box","user":"me"}]',
      });
      final prefs = await SharedPreferences.getInstance();
      final settings = Settings(prefs, const FlutterSecureStorage());
      await settings.migrate();
      expect(settings.servers.single.id, 's1');
      expect(settings.pushDevice('s1'), 'dev-1');
      expect(prefs.containsKey('push_device'), isFalse);
      expect(prefs.containsKey('server'), isFalse);
    });
  });

  group('Session, after a change', () {
    test('a connection that gets through late is not taken', () async {
      final slow = FakeConnector(), quick = FakeConnector();
      final dials = [slow, quick];
      final s = Session(() async => dials.removeAt(0));
      addTearDown(s.stop);
      quick
        ..welcome(['/new'])
        ..answer((req) => req['op'] == 'folders' ? <dynamic>[] : <dynamic>[]);
      s.start();
      await pumpUntil(() => s.link == Link.connecting && dials.length == 1);
      // The server was changed while the old one had not welcomed yet.
      await s.restart();
      await pumpUntil(() => s.link == Link.connected);
      slow.welcome(['/old']);
      await pumpUntil(() => slow.closed);
      expect(s.welcome!.folders, ['/new']);
      expect(s.folders.keys, ['/new']);
    });

    test('a machine gone from [[servers]] is forgotten', () async {
      final c = FakeConnector();
      final s = Session(() async => c);
      addTearDown(s.stop);
      c
        ..welcome([])
        ..answer(
          (req) => switch (req['op']) {
            'folders' => [
              {'machine': 'gpu', 'folder': '/src', 'running': false},
            ],
            _ => <dynamic>[],
          },
        );
      s.start();
      await pumpUntil(() => s.folders.isNotEmpty);
      c.say({
        'event': 'folder',
        'machine': 'gpu',
        'folder': '/src',
        'running': false,
        'gone': true,
      });
      await pumpUntil(() => s.folders.isEmpty);
    });
  });

  group('Session, reconnecting', () {
    test('a connector started anew: what it no longer lists is gone, '
        'and the rest is fetched afresh', () async {
      final conns = <FakeConnector>[];
      final s = Session(() async {
        final c = FakeConnector();
        final first = conns.isEmpty;
        conns.add(c);
        c
          ..welcome(['/w'])
          ..answer(
            (req) => switch ((req['op'], req['machine'])) {
              ('folders', _) => [
                {'folder': '/w', 'running': true},
                if (first)
                  {'machine': 'gpu', 'folder': '/src', 'running': true},
              ],
              ('state', 'gpu') => stateOf('/src', 'gpu-tab'),
              ('state', _) => stateOf('/w', first ? 'before' : 'after'),
              _ => <dynamic>[],
            },
          );
        return c;
      }, retries: const [Duration(milliseconds: 10)]);
      addTearDown(s.stop);
      s.start();
      await pumpUntil(
        () =>
            s.folders.length == 2 &&
            s.folders.values.every((f) => f.state != null),
      );
      await conns.first.end();
      await pumpUntil(() => conns.length == 2 && s.link == Link.connected);
      await pumpUntil(() => s.folders['/w']?.tabs.single.name == 'after');
      expect(s.folders.keys, ['/w']);
    });

    test('a gone machine answers those waiting for its state', () async {
      final c = FakeConnector();
      final s = Session(() async => c);
      addTearDown(s.stop);
      c
        ..welcome([])
        ..answer(
          (req) => switch (req['op']) {
            'folders' => [
              {'machine': 'gpu', 'folder': '/src', 'running': true},
            ],
            'state' => null, // never answered
            _ => <dynamic>[],
          },
        );
      s.start();
      await pumpUntil(() => s.folders.isNotEmpty);
      final place = s.folders.keys.single;
      final waiting = s.fetch(place); // behind the one on its way
      c.say({
        'event': 'folder',
        'machine': 'gpu',
        'folder': '/src',
        'gone': true,
      });
      expect(await waiting.timeout(const Duration(seconds: 5)), isFalse);
    });

    test('a restart is called off by dispose while it closes', () async {
      final closing = SlowClose();
      var dials = 0;
      final s = Session(() async {
        dials++;
        return dials == 1 ? closing : (FakeConnector()..welcome([]));
      });
      closing
        ..welcome([])
        ..answer((req) => <dynamic>[]);
      s.start();
      await pumpUntil(() => s.link == Link.connected);
      final restart = s.restart();
      s.dispose();
      closing.done.complete();
      await restart;
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(dials, 1);
    });
  });

  group('Session, while listing', () {
    test('a folder event while folders is asked wins over the list', () async {
      final c = FakeConnector();
      final s = Session(() async => c);
      addTearDown(s.stop);
      c
        ..welcome([])
        ..answer(
          (req) => switch (req['op']) {
            // The list, taken before gpu came, says nothing of it; gpu's
            // event is written before the answer.
            'folders' => () {
              c.say({
                'event': 'folder',
                'machine': 'gpu',
                'folder': '/src',
                'running': false,
                'error': 'connecting',
              });
              return <dynamic>[];
            }(),
            _ => <dynamic>[],
          },
        );
      s.start();
      await pumpUntil(() => s.link == Link.connected);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(s.folders.values.map((f) => f.machine), ['gpu']);
    });

    test('a running event while the list comes, after a break, fetches '
        'the state afresh', () async {
      final conns = <FakeConnector>[];
      final s = Session(() async {
        final c = FakeConnector();
        final first = conns.isEmpty;
        conns.add(c);
        c
          ..welcome([])
          ..answer(
            (req) => switch (req['op']) {
              'folders' => () {
                if (!first) {
                  // /w's event comes before the list, which says it too.
                  c.say({'event': 'folder', 'folder': '/w', 'running': true});
                }
                return [
                  {'folder': '/w', 'running': true},
                ];
              }(),
              'state' => stateOf('/w', first ? 'before' : 'after'),
              _ => <dynamic>[],
            },
          );
        return c;
      }, retries: const [Duration(milliseconds: 10)]);
      addTearDown(s.stop);
      s.start();
      await pumpUntil(() => s.folders['/w']?.state != null);
      await conns.first.end();
      await pumpUntil(() => s.folders['/w']?.tabs.single.name == 'after');
    });

    test('a new host has none of the old one\'s folders to start', () async {
      var host = 'old';
      Future<Transport> dial() async {
        final c = FakeConnector()..welcome([]);
        final from = host;
        c.answer(
          (req) => switch (req['op']) {
            'stopped' when from == 'old' => [
              {'folder': '/old-host', 'tabs': 1},
            ],
            'stopped' => null, // the new host is slow to say
            _ => <dynamic>[],
          },
        );
        return c;
      }

      final hub = Hub(
        () => [ServerConfig(id: 'x', host: host, user: 'me')],
        (c) => dial,
      );
      addTearDown(hub.dispose);
      hub.start();
      final session = hub.session('x')!;
      await pumpUntil(() => session.stopped.isNotEmpty);
      host = 'new';
      hub.sync();
      expect(session.stopped, isEmpty);
      await pumpUntil(() => session.link == Link.connected);
      expect(session.stopped, isEmpty);
    });
  });

  group('Push', () {
    test(
      'hold waits for a registration on its way, and stops new ones',
      () async {
        SharedPreferences.setMockInitialValues({});
        final settings = Settings(
          await SharedPreferences.getInstance(),
          const FlutterSecureStorage(),
        );
        final push = Push(settings)
          ..available = true
          ..token = 'tok';
        final c = FakeConnector()..welcome([]);
        final answer = Completer<void>();
        final regs = <Map<String, dynamic>>[];
        c.requests.listen((req) async {
          regs.add(req);
          await answer.future;
          c.say({
            'id': req['id'],
            'result': {'device': 'dev-${regs.length}'},
          });
        });
        final client = ProtocolClient(c.input, c.output);
        unawaited(push.register('s1', client));
        await pumpUntil(() => regs.length == 1);
        final held = push.hold('s1');
        answer.complete();
        await held;
        expect(settings.pushDevice('s1'), 'dev-1');
        await push.register('s1', client);
        expect(regs, hasLength(1));
        push.release('s1');
        await push.register('s1', client);
        expect(regs, hasLength(2));
        expect(regs.last['device'], 'dev-1');
      },
    );
  });
}

/// A connector whose connection takes until [done] to close.
class SlowClose extends FakeConnector {
  final done = Completer<void>();

  @override
  Future<void> close() async {
    await done.future;
    await super.close();
  }
}
