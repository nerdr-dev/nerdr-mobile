import 'protocol/client.dart';
import 'session.dart';

/// What became of closing a tab.
enum Closed {
  /// It is closed; [CloseOutcome.message] may say what was left behind.
  yes,

  /// nerdr refused, and the tab is open: as when removing its worktree
  /// would lose work.
  no,

  /// Not known: the connection broke, or the state could not be had.
  unknown,
}

typedef CloseOutcome = ({Closed closed, String message});

/// Closes tab in folder with nerdr's `close_tab`, and says what came of
/// it. nerdr can answer with an error after the tab is gone, as when its
/// worktree could not be deleted, and the answer and the `tab_closed`
/// event come by different ways; so after an error the state is fetched
/// afresh before the tab is taken for open.
Future<CloseOutcome> closeTab(
  Session session,
  String folder,
  String tab, {
  bool remove = false,
  String name = 'the tab',
}) async {
  try {
    final res = await session.request(folder, 'close_tab', {
      'tab': tab,
      if (remove) 'remove': true,
    });
    final text = (res as Map?)?['text'] as String?;
    return (closed: Closed.yes, message: text ?? 'Closed $name.');
  } on ConnectionClosed {
    return (
      closed: Closed.unknown,
      message:
          'The connection broke: whether $name was closed is not known. '
          'The tabs show it once the app is connected again.',
    );
  } catch (e) {
    // A state asked for after the answer: it holds the close, if any.
    if (!await session.fetch(folder)) {
      return (
        closed: Closed.unknown,
        message: '$e\nWhether $name is still open could not be seen.',
      );
    }
    final open = session.folders[folder]?.tab(tab) != null;
    return (closed: open ? Closed.no : Closed.yes, message: '$e');
  }
}
