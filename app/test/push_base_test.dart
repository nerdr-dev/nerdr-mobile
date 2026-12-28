import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile/src/app.dart';
import 'package:mobile/src/config.dart';
import 'package:mobile/src/hub.dart';
import 'package:mobile/src/push.dart';
import 'package:mobile/src/ui/new_tab.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_connector.dart';
import 'hub_test.dart' show stateOf;

/// A new repository made on GitHub but not pushed is pushed from the
/// phone: nerdr makes no tab in it until then.
void main() {
  late Hub hub;
  late Settings settings;
  late List<Map<String, dynamic>> sent;
  late Map<String, dynamic> made;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    settings = Settings(
      await SharedPreferences.getInstance(),
      const FlutterSecureStorage(),
    );
    sent = [];
    hub = Hub(
      () => const [ServerConfig(id: 'h', host: 'home', user: 'me')],
      (_) => () async {
        final conn = FakeConnector()..welcome(['/w']);
        conn.requests.listen(sent.add);
        conn.answer(
          (req) => switch (req['op']) {
            'folders' => [
              {'folder': '/w', 'running': true, 'nerdr': 'v1', 'key': 'k'},
            ],
            'stopped' => <dynamic>[],
            'state' => stateOf('/w', 't1'),
            'repos' => [
              {'name': 'shop', 'path': '/w/shop'},
            ],
            'new_repo' => made,
            'publish_where' => {'repo': 'you/shop', 'base': 'main'},
            'publish_repo' => {
              'made': false,
              'pushed': ['main'],
            },
            _ => <String, dynamic>{},
          },
        );
        return conn;
      },
    );
  });

  tearDown(() => hub.dispose());

  Future<void> wait(WidgetTester tester) async {
    for (var i = 0; i < 3; i++) {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
    }
    await tester.pump();
  }

  Future<void> makeRepo(WidgetTester tester) async {
    await tester.runAsync(() async {
      hub.start();
      for (
        var i = 0;
        i < 100 &&
            (hub.folders.isEmpty ||
                hub.folders.values.every((f) => f.state == null));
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
        child: MaterialApp(home: NewTabScreen(place: hub.folders.keys.single)),
      ),
    );
    await wait(tester);
    await tester.tap(find.text('New repository'));
    await wait(tester);
    await tester.enterText(find.widgetWithText(TextField, 'Name'), 'shop');
    await tester.pump();
    await tester.tap(find.text('Private'));
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Make'));
    await wait(tester);
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
  }

  testWidgets('made on GitHub, not pushed: it is pushed from there', (
    tester,
  ) async {
    made = {
      'name': 'shop',
      'path': '/w/shop',
      'url': 'https://github.com/you/shop',
      // The words in a repository's name are not that refusal.
      'github_error': 'git push: GH007-demo: Repository not found.',
    };
    await makeRepo(tester);
    expect(find.textContaining('Repository not found'), findsOneWidget);
    expect(find.text('you/shop'), findsOneWidget);
    expect(find.text('Open a pull request'), findsNothing);
    expect(sent.where((r) => r['op'] == 'publish_repo'), isEmpty);
    await tester.tap(find.widgetWithText(FilledButton, 'Push'));
    await wait(tester);
    final push = sent.singleWhere((r) => r['op'] == 'publish_repo');
    expect(push['repo'], 'shop');
    expect(push['to'], 'you/shop');
    expect(push['base'], 'main');
    expect(push['pr'], false);
    expect(push.containsKey('branch'), isFalse);
    await close(tester);
  });

  testWidgets('a private email address: said, and no push offered', (
    tester,
  ) async {
    made = {
      'name': 'shop',
      'path': '/w/shop',
      'url': 'https://github.com/you/shop',
      'github_error': 'git push: GitHub refused the commits (GH007).',
      'github_error_code': 'private_email',
    };
    await makeRepo(tester);
    expect(find.text('Not pushed to GitHub'), findsOneWidget);
    expect(find.textContaining('GH007'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, 'Push'), findsNothing);
    await tester.tap(find.text('OK'));
    await wait(tester);
    await close(tester);
  });

  testWidgets('pushed with the noreply address: which one is said', (
    tester,
  ) async {
    made = {
      'name': 'shop',
      'path': '/w/shop',
      'url': 'https://github.com/you/shop',
      'email': '12+you@users.noreply.github.com',
    };
    await makeRepo(tester);
    expect(
      find.textContaining('commits as 12+you@users.noreply.github.com'),
      findsOneWidget,
    );
    await close(tester);
  });

  testWidgets('the address set is said when the push failed too', (
    tester,
  ) async {
    for (final (extra, said) in [
      ({'email': '12+you@users.noreply.github.com'}, 'commits as 12+you@'),
      ({'email_error': 'It could not be set.'}, 'It could not be set.'),
      (
        {
          'email': '12+you@users.noreply.github.com',
          'github_error_code': 'private_email',
        },
        'commits as 12+you@',
      ),
    ]) {
      made = {
        'name': 'shop',
        'path': '/w/shop',
        'url': 'https://github.com/you/shop',
        'github_error': 'git push: Could not resolve host: github.com',
        ...extra,
      };
      await makeRepo(tester);
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.textContaining(said),
        ),
        findsOneWidget,
      );
      await close(tester);
    }
  });

  testWidgets('not made on GitHub: only said', (tester) async {
    made = {
      'name': 'shop',
      'path': '/w/shop',
      'github_error': 'gh auth login',
      'email': '12+you@users.noreply.github.com',
    };
    await makeRepo(tester);
    expect(find.text('Push to GitHub'), findsNothing);
    expect(find.textContaining('but not on GitHub'), findsOneWidget);
    expect(find.textContaining('commits as 12+you@'), findsOneWidget);
    await close(tester);
  });
}
