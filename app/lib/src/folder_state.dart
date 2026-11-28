import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'protocol/client.dart';
import 'protocol/models.dart';

/// How a notification names a folder: the first 16 hex digits of the
/// SHA-256 of its path, as a connector from before it said each folder's
/// key made it.
String folderKey(String folder) =>
    sha256.convert(utf8.encode(folder)).toString().substring(0, 16);

/// Names a nerdr among those of every server: the server's ID, and the
/// folder there or, on a machine the connector reaches through
/// `nerdr api --servers`, that machine. With no server ID, as with one
/// session alone, a folder is named by its path.
String placeId(String server, String? machine, String folder) {
  if (server.isEmpty && machine == null) return folder;
  return machine == null
      ? '$server\u0000\u0000$folder'
      : '$server\u0000$machine';
}

/// An agent with its tab.
typedef TabAgent = ({NerdrTab tab, Agent agent});

/// What is known of the nerdr of one folder: its state, kept up to date
/// with its events.
class FolderState {
  FolderState(this.folder, {String? id, this.machine, this.server = ''})
    : id = id ?? placeId(server, machine, folder);

  /// Where nerdr runs. On another machine, "" until it was first reached.
  String folder;

  /// The machine, when the connector reaches it through
  /// `nerdr api --servers`; null for the connector's own.
  final String? machine;

  /// The ID of the server whose connector serves it.
  final String server;

  /// Names it among the nerdrs of every server: see [placeId].
  final String id;

  /// What the connector's notifications name it by; as the connector
  /// says, or else as an older connector made it.
  String? connectorKey;
  String get key => connectorKey ?? folderKey(folder);

  /// The fields that name it in a request to the connector.
  Map<String, dynamic> get params => {'folder': folder, 'machine': ?machine};

  /// Whether nerdr is reached there, its version, or why not.
  bool running = false;
  String nerdr = '';
  String error = '';

  /// Null until the first `state` came.
  NerdrState? state;

  /// The tabs, as nerdr has them.
  List<NerdrTab> get tabs => state?.tabs ?? const [];

  List<Question> get questions => state?.questions ?? const [];

  /// The agents that need the user, neediest first: those that ask, then
  /// those that are done. nerdr's list leaves out reviewers, but one that
  /// asks lights its tab red, so it is put with the others that ask.
  List<TabAgent> get waiting {
    final listed = [
      for (final id in state?.waiting ?? const <String>[]) ?find(id),
    ];
    final ids = {for (final w in listed) w.agent.id};
    final asking = [
      for (final t in tabs)
        for (final a in t.agents)
          if (a.state == AgentStates.blocked && !ids.contains(a.id))
            (tab: t, agent: a),
    ];
    if (asking.isEmpty) return listed;
    final at = listed.indexWhere((w) => w.agent.state != AgentStates.blocked);
    return at < 0
        ? [...listed, ...asking]
        : [...listed.sublist(0, at), ...asking, ...listed.sublist(at)];
  }

  /// The tabs whose agent waits for the user to go through the parts it
  /// split off.
  List<NerdrTab> get spinoffs => [
    for (final t in tabs)
      if (t.spinoff != null) t,
  ];

  /// Whether w waits only for its tab's spinoff, which is shown for it.
  bool waitsForSpinoff(TabAgent w) =>
      w.tab.spinoff != null && w.tab.ownAgent?.id == w.agent.id;

  TabAgent? find(String agentId) {
    for (final t in tabs) {
      for (final a in t.agents) {
        if (a.id == agentId) return (tab: t, agent: a);
      }
    }
    return null;
  }

  NerdrTab? tab(String tabId) {
    for (final t in tabs) {
      if (t.id == tabId) return t;
    }
    return null;
  }

  /// Applies one of nerdr's events. It says false when the state cannot
  /// be followed from it, and must be asked for afresh.
  bool apply(Event ev) {
    final s = state;
    if (s == null) return ev.name != 'lost';
    final j = ev.json;
    switch (ev.name) {
      case 'agent':
        final tabId = j['tab_id'] as String? ?? '';
        final a = j['agent'];
        if (a is! Map<String, dynamic>) return true;
        final agent = Agent.fromJson(a);
        final i = s.tabs.indexWhere((t) => t.id == tabId);
        if (i < 0) return agent.state == AgentStates.gone;
        final t = s.tabs[i];
        final agents = [...t.agents];
        final k = agents.indexWhere((x) => x.id == agent.id);
        if (agent.state == AgentStates.gone) {
          if (k >= 0) agents.removeAt(k);
        } else if (k >= 0) {
          agents[k] = agent;
        } else {
          agents.add(agent);
          agents.sort((x, y) => x.number.compareTo(y.number));
        }
        s.tabs[i] = t.copyWith(name: j['name'] as String?, agents: agents);
      case 'waiting':
        s.waiting
          ..clear()
          ..addAll(NerdrState.strings(j['waiting']));
      case 'tab_opened' || 'tab':
        final t = j['tab'];
        if (t is! Map<String, dynamic>) return true;
        final tab = NerdrTab.fromJson(t);
        final i = s.tabs.indexWhere((x) => x.id == tab.id);
        if (i >= 0) {
          s.tabs[i] = tab;
        } else {
          s.tabs.add(tab);
        }
      case 'tab_closed':
        s.tabs.removeWhere((t) => t.id == j['tab_id']);
      case 'spinoff':
        final i = s.tabs.indexWhere((t) => t.id == j['tab_id']);
        if (i < 0) return true;
        s.tabs[i] = s.tabs[i].withSpinoff(Spinoff.fromJsonOrNull(j['spinoff']));
      case 'question':
        final q = j['question'];
        if (q is! Map<String, dynamic>) return true;
        final question = Question.fromJson(q);
        s.questions
          ..removeWhere((x) => x.id == question.id)
          ..add(question);
      case 'answered':
        s.questions.removeWhere((q) => q.id == (j['question_id'] as int?));
      case 'lost':
        return false;
    }
    return true;
  }
}
