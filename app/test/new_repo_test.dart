import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile/src/protocol/models.dart';
import 'package:mobile/src/ui/new_tab.dart';
import 'package:mobile/src/ui/publish.dart';

void main() {
  Future<NewRepo?> ask(
    WidgetTester tester,
    Future<void> Function() fill,
  ) async {
    NewRepo? got;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async => got = await showDialog<NewRepo>(
              context: context,
              builder: (_) => const NewRepoDialog(),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await fill();
    return got;
  }

  testWidgets('a bad name cannot be made', (tester) async {
    await ask(tester, () async {
      await tester.enterText(find.widgetWithText(TextField, 'Name'), '../x');
      await tester.pump();
      expect(find.textContaining('Letters, digits'), findsOneWidget);
      final make = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, 'Make'),
      );
      expect(make.onPressed, isNull);
    });
  });

  testWidgets('a repository on GitHub, private', (tester) async {
    final got = await ask(tester, () async {
      await tester.enterText(find.widgetWithText(TextField, 'Name'), 'shop');
      await tester.enterText(
        find.widgetWithText(TextField, 'Description (optional)'),
        'A shop.',
      );
      await tester.tap(find.text('Private'));
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Make'));
      await tester.pumpAndSettle();
    });
    expect(got?.toJson(), {
      'name': 'shop',
      'github': 'private',
      'description': 'A shop.',
    });
  });

  test('the request says GitHub only when asked', () {
    expect(const NewRepo(name: 'shop').toJson(), {'name': 'shop'});
    expect(
      const NewRepo(
        name: 'shop',
        github: 'public',
        description: 'A shop.',
      ).toJson(),
      {'name': 'shop', 'github': 'public', 'description': 'A shop.'},
    );
  });

  test('what publish_repo did is said', () {
    expect(
      publishedText({
        'made': true,
        'url': 'https://github.com/you/shop',
        'pushed': ['main', 'start'],
        'pr': 'https://github.com/you/shop/pull/1',
        'uncommitted': 2,
      }),
      'Made https://github.com/you/shop on GitHub, pushed main and start, '
      'opened https://github.com/you/shop/pull/1. 2 files have changes not '
      'committed, and not pushed: ask the agent to commit them, and push '
      'again.',
    );
    expect(
      publishedText({
        'made': false,
        'pushed': ['main', 'start'],
      }),
      'Pushed main and start.',
    );
  });

  test('a branch can be pushed again until its pull request is merged', () {
    Branch b({
      bool pushed = false,
      String url = '',
      String state = '',
      int after = 0,
    }) => Branch(
      repo: 'shop',
      branch: 'start',
      pushed: pushed,
      prUrl: url,
      prState: state,
      commitsAfterPr: after,
    );
    expect(canPublish(b()), isTrue);
    // Pushed, but the pull request failed: it can be opened again.
    expect(canPublish(b(pushed: true)), isTrue);
    expect(canPublish(b(pushed: true, url: 'u', state: 'OPEN')), isFalse);
    expect(
      canPublish(b(pushed: true, url: 'u', state: 'OPEN', after: 2)),
      isTrue,
    );
    expect(canPublish(b(pushed: true, url: 'u', state: 'MERGED')), isFalse);
    expect(
      publishedText({
        'pushed': ['main', 'start'],
        'pr': 'https://github.com/you/shop/pull/1',
        'pr_was_open': true,
      }),
      'Pushed main and start, https://github.com/you/shop/pull/1 was open already.',
    );
  });
}
