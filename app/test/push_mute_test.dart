import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/src/config.dart';
import 'package:mobile/src/protocol/client.dart';
import 'package:mobile/src/push.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_connector.dart';

void main() {
  late Settings settings;
  late Push push;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    settings = Settings(
      await SharedPreferences.getInstance(),
      const FlutterSecureStorage(),
    );
    push = Push(settings)
      ..available = true
      ..token = 'tok';
  });

  /// A connection to a connector that answers with answer.
  (FakeConnector, ProtocolClient) connect(
    Object? Function(Map<String, dynamic> req) answer,
  ) {
    final fake = FakeConnector()..answer(answer);
    final c = ProtocolClient(fake.input, fake.output);
    fake.welcome();
    return (fake, c);
  }

  test('a server new while muted is muted after a lost connection', () async {
    await settings.setMuted(true);
    final sets = <bool>[];
    // The first connection ends before push_set is answered.
    var (fake, c) = connect((req) {
      if (req['op'] == 'push_register') return {'device': 'd1'};
      return null;
    });
    final first = push.register('s', c);
    await pumpUntil(() => settings.pushDevice('s') != null);
    await fake.end();
    await first.catchError((_) {});
    expect(settings.pushOwed('s'), false);

    (fake, c) = connect((req) {
      if (req['op'] == 'push_register') return {'device': 'd1'};
      sets.add(req['on'] as bool);
      return <String, dynamic>{};
    });
    await push.register('s', c);
    expect(sets, [false]);
    expect(settings.pushOwed('s'), isNull);
  });

  test('while muted, a server that forgot the device is muted again', () async {
    await settings.setPushDevice('s', 'd1');
    await settings.setMuted(true);
    final sets = <bool>[];
    // The device is known, but the connector made it anew, and on.
    final (_, c) = connect((req) {
      if (req['op'] == 'push_register') return {'device': 'd1'};
      sets.add(req['on'] as bool);
      return <String, dynamic>{};
    });
    await push.register('s', c);
    expect(sets, [false]);
    expect(settings.pushOwed('s'), isNull);
  });

  test('a server that fails to turn on leaves the bell muted', () async {
    await settings.setPushDevice('s', 'd1');
    await settings.setMuted(true);
    final (_, c) = connect((req) => Exception('down'));
    await expectLater(push.set('s', c, true), throwsA(anything));
    expect(settings.muted, true);
  });

  test('an older answer does not take away a newer choice', () async {
    await settings.setPushDevice('s', 'd1');
    final sets = <bool>[];
    final (_, c) = connect((req) {
      final on = req['on'] as bool;
      sets.add(on);
      return on ? Exception('down') : <String, dynamic>{};
    });
    final mute = push.mute(true, {'s': c});
    final unmute = push.mute(false, {'s': c});
    expect(await mute, 0);
    expect(await unmute, 1);
    expect(sets, [false, true]);
    expect(settings.muted, false);
    expect(settings.pushOwed('s'), true);
  });

  test('a server turned on alone unmutes the bell', () async {
    await settings.setPushDevice('s', 'd1');
    await settings.setPushDevice('t', 'd2');
    final (_, c) = connect((req) => <String, dynamic>{});
    await push.mute(true, {'s': c, 't': null});
    expect(settings.pushOwed('t'), false);
    await push.set('s', c, true);
    expect(settings.muted, false);
    // What the bell owed the other server stands.
    expect(settings.pushOwed('t'), false);
  });
}

Future<void> pumpUntil(bool Function() done) async {
  for (var i = 0; i < 100 && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}
