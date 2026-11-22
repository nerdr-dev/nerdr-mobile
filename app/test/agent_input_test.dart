import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile/src/ui/agent_input.dart';
import 'package:mobile/src/voice/dictation.dart';

import 'voice_controller_test.dart' show FakeDictation;

void main() {
  late List<FakeDictation> made;
  late TextEditingController input;
  late List<String> spoken;

  setUp(() {
    made = [];
    input = TextEditingController();
    spoken = [];
  });

  Widget app() => MaterialApp(
    home: Scaffold(
      body: Align(
        alignment: Alignment.bottomCenter,
        child: AgentInput(
          controller: input,
          sending: false,
          canSend: true,
          blocked: false,
          speech: true,
          dictation: () async {
            final d = FakeDictation();
            made.add(d);
            return d;
          },
          onSpoken: (t) async => spoken.add(t),
          onSend: () {},
          onType: () {},
        ),
      ),
    ),
  );

  Finder hint(String s) => find.byWidgetPredicate(
    (w) => w is TextField && w.decoration?.hintText == s,
  );

  testWidgets('tap to start and tap to stop, with nothing else rebuilding', (
    tester,
  ) async {
    input.text = 'Sjå på';
    await tester.pumpWidget(app());
    expect(find.byIcon(Icons.mic_none), findsOneWidget);
    expect(hint('Message'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.mic_none));
    await tester.pump();
    expect(made, hasLength(1));
    expect(made.single.started, isTrue);
    expect(find.byIcon(Icons.mic), findsOneWidget);
    expect(find.byIcon(Icons.mic_none), findsNothing);
    expect(hint('Listening…'), findsOneWidget);

    made.single.partial!('testane');
    await tester.pump();
    expect(input.text, 'Sjå på testane');

    // The second short tap stops; it does not start again.
    await tester.tap(find.byIcon(Icons.mic));
    await tester.pump();
    expect(made, hasLength(1));
    expect(made.single.finished, isTrue);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    made.single.done.complete('testane i CI');
    await tester.pump();
    expect(input.text, 'Sjå på testane i CI');
    expect(spoken, ['testane i CI']);
    expect(find.byIcon(Icons.mic_none), findsOneWidget);
    expect(hint('Message'), findsOneWidget);
  });

  testWidgets('hold to speak, let go to stop', (tester) async {
    await tester.pumpWidget(app());
    final g = await tester.startGesture(
      tester.getCenter(find.byIcon(Icons.mic_none)),
    );
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byIcon(Icons.mic), findsOneWidget);
    // Test gestures carry no clock of their own: say how long it was held.
    await g.up(timeStamp: const Duration(milliseconds: 600));
    await tester.pump();
    expect(made.single.finished, isTrue);
    made.single.done.complete('hei');
    await tester.pump();
    expect(input.text, 'hei');
  });

  testWidgets('leaving while it transcribes, and it then fails, is quiet', (
    tester,
  ) async {
    await tester.pumpWidget(app());
    await tester.tap(find.byIcon(Icons.mic_none));
    await tester.pump();
    await tester.tap(find.byIcon(Icons.mic));
    await tester.pump();
    final d = made.single;
    expect(d.finished, isTrue);

    await tester.pumpWidget(const MaterialApp(home: Text('elsewhere')));
    expect(d.cancelled, isTrue);
    input.dispose();
    d.done.completeError(DictationException('connection closed'));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(spoken, isEmpty);
  });
}
