import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile/src/app.dart';
import 'package:mobile/src/config.dart';
import 'package:mobile/src/hub.dart';
import 'package:mobile/src/push.dart';
import 'package:mobile/src/ui/agent.dart';
import 'package:mobile/src/ui/spinoff.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_connector.dart';
import 'hub_test.dart' show stateOf;

void main() {
  late Hub hub;
  late Settings settings;
  late List<Map<String, dynamic>> sent;
  late Map<String, dynamic> part;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    settings = Settings(
      await SharedPreferences.getInstance(),
      const FlutterSecureStorage(),
    );
    sent = [];
    part = {
      'id': 'p1',
      'branch': 'fix/a',
      'summary': List.filled(80, 'A long plan, line on line.').join('\n'),
      'commits': ['abc1234'],
      'prompt_ready': true,
      'sandboxed': true,
      'kinds': ['codex'],
      'kind': 'codex',
    };
    hub = Hub(
      () => const [ServerConfig(id: 'h', host: 'home', user: 'me')],
      (_) => () async {
        final conn = FakeConnector()..welcome(['/w']);
        conn.requests.listen(sent.add);
        conn.answer((req) {
          switch (req['op']) {
            case 'folders':
              return [
                {'folder': '/w', 'running': true, 'nerdr': 'v1', 'key': 'k'},
              ];
            case 'stopped':
              return <dynamic>[];
            case 'state':
              final s = stateOf('/w', 't1');
              s['agents'] = ['claude', 'codex'];
              final tab = (s['tabs'] as List).single as Map<String, dynamic>;
              ((tab['agents'] as List).single as Map)['state'] = 'blocked';
              tab['spinoff'] = {
                'parts': [part],
              };
              return s;
            case 'read':
              return {'text': 'screen'};
            case 'view':
              return {'cols': req['cols'], 'rows': req['rows']};
          }
          return <String, dynamic>{};
        });
        return conn;
      },
    );
  });

  tearDown(() => hub.dispose());

  Future<void> wait(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();
  }

  Future<void> open(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      hub.start();
      for (
        var i = 0;
        i < 100 && hub.folders.values.every((f) => f.state == null);
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    await tester.pumpWidget(
      AppScope(
        settings: settings,
        hub: hub,
        push: Push(settings),
        child: MaterialApp(
          home: AgentScreen(
            place: hub.folders.keys.single,
            agentId: 'a1',
            tabId: 't1',
          ),
        ),
      ),
    );
    await wait(tester);
    await wait(tester);
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
  }

  testWidgets('a long plan on a small screen leaves the keys their room', (
    tester,
  ) async {
    await open(tester, const Size(400, 420));
    expect(tester.takeException(), isNull);
    final banner = tester.getSize(find.byType(SpinoffBanner));
    expect(banner.height, lessThanOrEqualTo(420 / 3));
    // The keys to answer with are still on the screen.
    final esc = find.text('Esc');
    expect(esc, findsOneWidget);
    expect(tester.getRect(esc).bottom, lessThanOrEqualTo(420));
    await close(tester);
  });

  testWidgets('only the agents that may take the part are offered', (
    tester,
  ) async {
    await open(tester, const Size(400, 900));
    await tester.ensureVisible(find.text('Make tab…'));
    await tester.tap(find.text('Make tab…'));
    await tester.pumpAndSettle();
    // codex, as nerdr picks; claude is not set sandboxed.
    expect(find.text('codex'), findsOneWidget);
    expect(find.text('claude'), findsNothing);
    await tester.tap(find.text('Make tab'));
    await wait(tester);
    final made = sent.where((r) => r['op'] == 'spinoff_create').single;
    expect(made, containsPair('kind', 'codex'));
    expect(made, containsPair('part', 'p1'));
    expect(made, containsPair('branch', 'fix/a'));
    expect(made, containsPair('reuse', true));
    await close(tester);
  });

  testWidgets('with no agent that may take it, no tab can be made', (
    tester,
  ) async {
    part['kinds'] = <String>[];
    part.remove('kind');
    await open(tester, const Size(400, 900));
    await tester.ensureVisible(find.text('Make tab…'));
    await tester.tap(find.text('Make tab…'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('no agent here is set sandboxed'),
      findsOneWidget,
    );
    final make = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'Make tab'),
    );
    expect(make.onPressed, isNull);
    await close(tester);
  });
}
