import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile/src/protocol/client.dart';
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

  test('the notice of a tab not made for want of the base branch', () {
    const why = 'could not fetch main from origin';
    const git = "git fetch: fatal: couldn't find remote ref refs/heads/main";
    const shop = (repo: 'shop', base: 'main');
    expect(unpushedBase('tab start: shop: $why: $git'), shop);
    expect(unpushedBase('shop: $why: $git'), shop);
    expect(unpushedBase('tab start: a.b-c_d: $why:\n$git')?.repo, 'a.b-c_d');
    // nerdr with a git before 2.41 asks with ls-remote, and says it so.
    expect(
      unpushedBase('tab start: shop: $why: origin has no branch main'),
      shop,
    );
    expect(
      unpushedBase(
        'tab start: shop: could not fetch master from origin: '
        "fatal: couldn't find remote ref refs/heads/master",
      ),
      (repo: 'shop', base: 'master'),
    );
    expect(unpushedBase('tab start: shop: $why: no route to host'), isNull);
    expect(unpushedBase(git), isNull);
    expect(unpushedBase('tab start is made'), isNull);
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

  group('the push dialog says where it goes', () {
    final branch = Branch(repo: 'shop', branch: 'start');

    Future<PublishChoice? Function()> open(
      WidgetTester tester,
      Future<PublishTarget> target,
    ) async {
      PublishChoice? got;
      target.ignore(); // as publishBranch: the dialog hears how it went
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () async => got = await showDialog<PublishChoice>(
                context: context,
                builder: (_) => PublishDialog(branch: branch, target: target),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pump();
      await tester.pump();
      return () => got;
    }

    FilledButton push(WidgetTester tester) =>
        tester.widget(find.widgetWithText(FilledButton, 'Push'));

    testWidgets('origin on GitHub: shown, and sent with the push', (
      tester,
    ) async {
      final got = await open(
        tester,
        publishTarget((op, p) async {
          expect(op, 'publish_where');
          expect(p, {'repo': 'shop'});
          return {'repo': 'you/shop', 'url': 'https://github.com/you/shop'};
        }, branch),
      );
      expect(find.text('you/shop'), findsOneWidget);
      expect(find.text('Private'), findsNothing);
      await tester.tap(find.text('Push'));
      await tester.pumpAndSettle();
      expect(got()!.to, 'you/shop');
    });

    testWidgets('not on GitHub yet: private or public is asked', (
      tester,
    ) async {
      final got = await open(tester, publishTarget((_, _) async => {}, branch));
      expect(find.byKey(const Key('publish-target')), findsNothing);
      await tester.tap(find.text('Public'));
      await tester.pump();
      await tester.tap(find.text('Push'));
      await tester.pumpAndSettle();
      expect(got()!.to, '');
      expect(got()!.github, 'public');
    });

    testWidgets('only the base branch asked for can be pushed', (tester) async {
      for (final (said, ok) in [
        ('main', false),
        ('', false),
        ('master', true),
      ]) {
        await tester.pumpWidget(
          MaterialApp(
            home: PublishDialog(
              key: ValueKey(said),
              branch: Branch(repo: 'shop', branch: ''),
              base: 'master',
              target: Future.value(PublishTarget(repo: 'you/shop', base: said)),
            ),
          ),
        );
        await tester.pump();
        expect(find.textContaining('Pushes master of shop'), findsOneWidget);
        expect(push(tester).onPressed, ok ? isNotNull : isNull, reason: said);
        expect(
          find.textContaining('push master from the machine'),
          ok ? findsNothing : findsOneWidget,
        );
      }
    });

    testWidgets('not told: nothing can be pushed', (tester) async {
      await open(
        tester,
        publishTarget(
          (_, _) async => throw StateError('origin is not on github.com'),
          branch,
        ),
      );
      expect(
        find.textContaining('origin is not on github.com'),
        findsOneWidget,
      );
      expect(push(tester).onPressed, isNull);
    });

    testWidgets('a failure that only has the words of an older connector\'s: '
        'nothing can be pushed', (tester) async {
      for (final said in [
        'nerdr knows no repository "no op" here',
        '/home/you/piano opus is not a repository\'s main checkout',
        'no op "publish_repo"',
      ]) {
        await tester.pumpWidget(const SizedBox());
        await open(
          tester,
          publishTarget((_, _) async => throw StateError(said), branch),
        );
        expect(find.textContaining(said), findsOneWidget);
        expect(push(tester).onPressed, isNull, reason: said);
      }
    });

    testWidgets('an older connector: pushed as before, unchecked', (
      tester,
    ) async {
      final got = await open(
        tester,
        publishTarget(
          (_, _) async => throw RequestError(
            'publish_where',
            'no op "publish_where"; the ops are state',
          ),
          branch,
        ),
      );
      expect(find.text('Private'), findsOneWidget);
      await tester.tap(find.text('Push'));
      await tester.pumpAndSettle();
      expect(got()!.to, isNull);
    });
  });
}
