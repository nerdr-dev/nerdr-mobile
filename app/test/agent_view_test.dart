import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile/src/app.dart';
import 'package:mobile/src/config.dart';
import 'package:mobile/src/hub.dart';
import 'package:mobile/src/push.dart';
import 'package:mobile/src/ui/agent.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_connector.dart';
import 'hub_test.dart' show stateOf;

/// What the screen shows: ten cells, to measure them by.
const _shown = 'MMMMMMMMMM';

void main() {
  late Hub hub;
  late Settings settings;
  late FakeConnector conn;
  late List<Map<String, dynamic>> sent;
  // How nerdr answers a view: null holds the answer back.
  late Object? Function(Map<String, dynamic> req) answerView;
  // How nerdr answers a read and a scroll.
  late Map<String, dynamic> readAnswer;
  late Object? Function(Map<String, dynamic> req) answerScroll;
  final nav = GlobalKey<NavigatorState>();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    settings = Settings(
      await SharedPreferences.getInstance(),
      const FlutterSecureStorage(),
    );
    sent = [];
    answerView = (req) => {'cols': req['cols'], 'rows': req['rows']};
    readAnswer = {'text': _shown};
    answerScroll = (_) => <String, dynamic>{};
    hub = Hub(
      () => const [ServerConfig(id: 'h', host: 'home', user: 'me')],
      (_) => () async {
        conn = FakeConnector()..welcome(['/w']);
        conn.requests.listen(sent.add);
        conn.answer(
          (req) => switch (req['op']) {
            'folders' => [
              {'folder': '/w', 'running': true, 'nerdr': 'v1', 'key': 'k'},
            ],
            'stopped' => <dynamic>[],
            'state' => stateOf('/w', 't1'),
            'read' => readAnswer,
            'view' => answerView(req),
            'scroll' => answerScroll(req),
            _ => <String, dynamic>{},
          },
        );
        return conn;
      },
    );
  });

  tearDown(() => hub.dispose());

  Iterable<Map<String, dynamic>> ops(String op) =>
      sent.where((r) => r['op'] == op);

  // Lets time pass, and what was sent be answered.
  Future<void> wait(WidgetTester tester, Duration d) async {
    // The first frame starts what animates; the next has it at d.
    await tester.pump();
    await tester.pump(d);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();
  }

  // The size is told once it has settled.
  Future<void> settle(WidgetTester tester) =>
      wait(tester, const Duration(milliseconds: 400));

  Future<void> open(
    WidgetTester tester, {
    ThemeData? theme,
    double textScale = 1,
  }) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      hub.start();
      for (var i = 0; i < 100 && hub.folders.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    final place = hub.folders.keys.single;
    await tester.pumpWidget(
      AppScope(
        settings: settings,
        hub: hub,
        push: Push(settings),
        child: MaterialApp(
          navigatorKey: nav,
          theme: theme,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
          home: AgentScreen(place: place, agentId: 'a1', tabId: 't1'),
        ),
      ),
    );
    await settle(tester);
    await wait(tester, const Duration(seconds: 1)); // the screen read
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
  }

  testWidgets('tells nerdr its size in cells, and lets go when left', (
    tester,
  ) async {
    await open(tester);
    final phone = ops('view').single;
    expect(phone['target'], 'a1');
    expect(phone['folder'], '/w');
    expect(phone['cols'] as int, inInclusiveRange(20, 80));
    expect(phone['rows'] as int, inInclusiveRange(10, 80));

    await close(tester);
    expect(ops('unview').single['target'], 'a1');
  });

  testWidgets('turned to a wider screen, tells nerdr the new size', (
    tester,
  ) async {
    await open(tester);
    final narrow = ops('view').single;
    tester.view.physicalSize = const Size(1200, 800);
    await tester.pump();
    await settle(tester);
    expect(ops('view'), hasLength(2));
    expect(ops('view').last['cols'] as int, greaterThan(narrow['cols'] as int));
    await close(tester);
  });

  testWidgets('the keyboard opening does not shrink the pane', (tester) async {
    // A phone with a margin at the bottom for its home indicator, which
    // the keyboard takes the place of.
    tester.view.viewPadding = const FakeViewPadding(bottom: 34);
    tester.view.padding = const FakeViewPadding(bottom: 34);
    await open(tester);
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    tester.view.padding = FakeViewPadding.zero;
    await tester.pump();
    await settle(tester);
    expect(ops('view'), hasLength(1));
    await close(tester);
  });

  for (final (name, theme, scale) in [
    ('the theme\'s letter spacing', _spaced, 1.0),
    ('larger text', null, 1.6),
  ]) {
    testWidgets('as many columns as the text shown fits, with $name', (
      tester,
    ) async {
      await open(tester, theme: theme, textScale: scale);
      final cell =
          tester.getSize(find.byType(SelectableText)).width / _shown.length;
      final fits = ((400 - 2 * 8) / cell).floor();
      expect(ops('view').single['cols'] as int, closeTo(fits, 1));
      await close(tester);
    });
  }

  testWidgets('a view that failed is tried again', (tester) async {
    var first = true;
    answerView = (req) {
      if (!first) return {'cols': req['cols'], 'rows': req['rows']};
      first = false;
      return Exception('connection lost');
    };
    await open(tester);
    expect(ops('view'), hasLength(1));
    await wait(tester, const Duration(seconds: 20));
    expect(ops('view'), hasLength(2));
    await close(tester);
    expect(ops('unview'), hasLength(1));
  });

  testWidgets('left before nerdr answered the view: let go all the same', (
    tester,
  ) async {
    answerView = (_) => null;
    await open(tester);
    final view = ops('view').single;
    await close(tester);
    expect(ops('unview'), hasLength(1));
    // The answer that comes late changes nothing.
    conn.say({'id': view['id'], 'result': <String, dynamic>{}});
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    expect(ops('view'), hasLength(1));
    expect(ops('unview'), hasLength(1));
  });

  testWidgets('a page over it lets go, and coming back claims again', (
    tester,
  ) async {
    await open(tester);
    expect(ops('view'), hasLength(1));
    nav.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => const Scaffold()),
    );
    await wait(tester, const Duration(seconds: 1));
    expect(ops('unview'), hasLength(1));
    // Not renewed while it is under the other page.
    await wait(tester, const Duration(seconds: 20));
    expect(ops('view'), hasLength(1));

    nav.currentState!.pop();
    await wait(tester, const Duration(seconds: 1));
    expect(ops('view'), hasLength(2));
    await close(tester);
  });

  testWidgets('an older nerdr without view: asked once, never let go', (
    tester,
  ) async {
    answerView = (_) => Exception('no op "view"; the ops are …');
    await open(tester);
    expect(ops('view'), hasLength(1));
    await wait(tester, const Duration(seconds: 20));
    expect(ops('view'), hasLength(1));
    await close(tester);
    expect(ops('unview'), isEmpty);
  });

  testWidgets('connected again, perhaps to a newer nerdr: asks again', (
    tester,
  ) async {
    answerView = (_) => Exception('no op "view"; the ops are …');
    await open(tester);
    expect(ops('view'), hasLength(1));
    answerView = (req) => {'cols': req['cols'], 'rows': req['rows']};
    await tester.runAsync(() async {
      await conn.end();
      for (
        var i = 0;
        i < 300 && sent.where((r) => r['op'] == 'state').length < 2;
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    await wait(tester, const Duration(seconds: 1));
    expect(ops('view'), hasLength(2));
    await close(tester);
    expect(ops('unview'), hasLength(1));
  });

  // Swipes over the screen: down is towards older text.
  Future<void> swipe(WidgetTester tester, double dy) async {
    await tester.drag(find.byType(SelectableText), Offset(0, dy));
    await wait(tester, const Duration(milliseconds: 100));
  }

  int scrolled() => ops('scroll').fold(0, (n, r) => n + (r['lines'] as int));

  testWidgets('a program with its own history is scrolled by a swipe', (
    tester,
  ) async {
    readAnswer = {'text': _shown, 'alt': true, 'wheel': true};
    await open(tester);
    await swipe(tester, 200);
    await swipe(tester, 200);
    expect(ops('scroll').first['target'], 'a1');
    final up = scrolled();
    expect(up, greaterThan(0));
    expect(find.text('Scrolling the agent'), findsOneWidget);
    await swipe(tester, -200);
    expect(scrolled(), lessThan(up));
    await wait(tester, const Duration(seconds: 1));
    expect(find.text('Scrolling the agent'), findsNothing);
    await close(tester);
  });

  testWidgets('a swipe let go of fast goes on scrolling the program', (
    tester,
  ) async {
    readAnswer = {'text': _shown, 'alt': true, 'wheel': true};
    await open(tester);
    await swipe(tester, 100);
    final dragged = scrolled();
    sent.clear();
    await tester.fling(find.byType(SelectableText), const Offset(0, 100), 3000);
    await wait(tester, const Duration(seconds: 3));
    expect(scrolled(), greaterThan(dragged));
    await close(tester);
  });

  for (final (name, answer) in [
    ('a nerdr that does not say', {'text': _shown}),
    ('a program on the main screen', {'text': _shown, 'alt': false}),
    ('one that takes no wheel', {'text': _shown, 'alt': true, 'wheel': false}),
  ]) {
    testWidgets('with $name, a swipe scrolls only the text', (tester) async {
      readAnswer = answer;
      await open(tester);
      await swipe(tester, 200);
      expect(ops('scroll'), isEmpty);
      await close(tester);
    });
  }

  testWidgets('a nerdr without scroll is not asked again', (tester) async {
    readAnswer = {'text': _shown, 'alt': true, 'wheel': true};
    answerScroll = (_) => Exception('no op "scroll"; the ops are …');
    await open(tester);
    await swipe(tester, 200);
    expect(ops('scroll'), hasLength(1));
    await wait(tester, const Duration(seconds: 1)); // read again
    await swipe(tester, 200);
    expect(ops('scroll'), hasLength(1));
    await close(tester);
  });
}

final _spaced = ThemeData(
  textTheme: const TextTheme(bodyMedium: TextStyle(letterSpacing: 3)),
);
