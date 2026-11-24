// The app's side end to end: SSH with its own key, the real connector,
// and nerdr as tool/fake_nerdr.py plays it. It needs an sshd that takes
// the keys in E2E_AUTHORIZED_KEYS, so it runs only when that is set:
//
//   E2E_SSH_PORT=2222 E2E_AUTHORIZED_KEYS=/path/authorized_keys \
//   E2E_COMMAND='/path/nerdr-mobile serve --nerdr /path/fake_nerdr.py' \
//   flutter test test/ssh_e2e_test.dart
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/src/config.dart';
import 'package:mobile/src/protocol/client.dart';
import 'package:mobile/src/session.dart';
import 'package:mobile/src/transport.dart';

import 'client_test.dart' show pumpUntil;

void main() {
  final env = Platform.environment;
  final keys = env['E2E_AUTHORIZED_KEYS'];
  final skip = keys == null ? 'set E2E_AUTHORIZED_KEYS to run it' : null;

  late ServerConfig server;
  late SshKey key;
  HostKey? known;

  setUpAll(() {
    if (skip != null) return;
    key = SshKey.generate();
    File(keys!).writeAsStringSync('${key.authorizedKey}\n');
    server = ServerConfig(
      host: env['E2E_SSH_HOST'] ?? '127.0.0.1',
      port: int.parse(env['E2E_SSH_PORT'] ?? '22'),
      user: env['E2E_SSH_USER'] ?? env['USER']!,
      command: env['E2E_COMMAND'] ?? ServerConfig.defaultCommand,
    );
  });

  /// Trusts the key the server first shows, as the user would after
  /// checking it.
  Future<Transport> dial() async {
    try {
      return await dialSsh(server, key, HostKeyPolicy(known: known));
    } on HostKeyUnknown catch (e) {
      known = e.key;
      return dialSsh(server, key, HostKeyPolicy(known: known));
    }
  }

  test('follows nerdr over SSH, and answers', () async {
    final s = Session(dial);
    addTearDown(s.stop);
    s.start();
    await pumpUntil2(() => s.folders.values.any((f) => f.state != null));
    expect(known, isNotNull, reason: 'the host key was shown, to trust');
    final f = s.folders.values.single;
    expect(f.tabs.map((t) => t.name), containsAll(['fix-login', 'ci-cache']));
    expect(f.waiting.first.agent.label, '2:claude', reason: 'asking first');
    expect(f.questions.single.kind, 'plugin_run');

    final screen = await s.request(f.folder, 'read', {'target': 'a3'});
    expect((screen as Map)['text'], contains('Do you want to proceed?'));

    await s.request(f.folder, 'type', {
      'target': 'a3',
      'keys': ['1', 'enter'],
    });
    await pumpUntil2(() => f.find('a3')!.agent.state == 'working');
    expect(f.waiting.map((w) => w.agent.id), ['t2']);

    await s.request(f.folder, 'seen', {'agent': 't2'});
    await pumpUntil2(() => f.waiting.isEmpty);

    await s.request(f.folder, 'answer', {'question': 1, 'yes': true});
    await pumpUntil2(() => f.questions.isEmpty);

    await expectLater(
      s.request(f.folder, 'new_tab', {
        'repos': ['web'],
        'branch': 'bad name',
      }),
      throwsA(isA<RequestError>()),
    );
    await s.request(f.folder, 'new_tab', {
      'repos': ['web'],
      'branch': 'from-the-phone',
      'task': 'Say hello.',
    });
    await pumpUntil2(() => f.tabs.any((t) => t.name == 'from-the-phone'));
  }, skip: skip);

  test('takes no host key unseen', () async {
    await expectLater(
      dialSsh(server, key, HostKeyPolicy(known: null)),
      throwsA(isA<HostKeyUnknown>()),
    );
  }, skip: skip);

  test('refuses a host key that changed', () async {
    known = const HostKey('ssh-ed25519', 'SHA256:not-the-one');
    await expectLater(dial(), throwsA(isA<HostKeyChanged>()));
  }, skip: skip);

  test('says why when the command is not there', () async {
    known = null;
    final s = Session(() async {
      final saved = server;
      server = ServerConfig(
        host: saved.host,
        port: saved.port,
        user: saved.user,
        command: 'no-such-nerdr-mobile serve',
      );
      try {
        return await dial();
      } finally {
        server = saved;
      }
    });
    addTearDown(s.stop);
    s.start();
    await pumpUntil2(() => s.error != null);
    expect(s.error, contains('not found'));
  }, skip: skip);
}

/// pumpUntil, with time for SSH.
Future<void> pumpUntil2(bool Function() cond) async {
  for (var i = 0; i < 100 && !cond(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  await pumpUntil(cond);
}
