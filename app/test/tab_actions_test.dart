import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/src/ui/tab_actions.dart';

void main() {
  test('an older nerdr\'s "no op" is said plainly', () {
    expect(
      TabActions.explain(Exception('no op "close_tab"; the ops are state')),
      contains('Update nerdr'),
    );
    expect(TabActions.explain('there is no tab "x"'), 'there is no tab "x"');
  });
}
