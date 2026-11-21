// The types of nerdr's API as the protocol passes them on, written from
// its JSON Schema (`nerdr api --schema`, https://nerdr.app/api/schema.json).
// Each one takes what it does not know, and fields left out.

List<T> _list<T>(Object? v, T Function(Map<String, dynamic>) f) => [
  for (final e in v as List? ?? const [])
    if (e is Map<String, dynamic>) f(e),
];

List<String> _strings(Object? v) => [
  for (final e in v as List? ?? const [])
    if (e is String) e,
];

int _int(Object? v) => (v as num?)?.toInt() ?? 0;

/// A folder the connector serves, and whether nerdr is reached there.
class FolderInfo {
  FolderInfo({
    required this.folder,
    required this.running,
    this.nerdr = '',
    this.error = '',
  });

  final String folder;
  final bool running;
  final String nerdr;
  final String error;

  factory FolderInfo.fromJson(Map<String, dynamic> j) => FolderInfo(
    folder: j['folder'] as String? ?? '',
    running: j['running'] as bool? ?? false,
    nerdr: j['nerdr'] as String? ?? '',
    error: j['error'] as String? ?? '',
  );
}

/// The states of an agent, as nerdr's API says them.
abstract final class AgentStates {
  static const starting = 'starting';
  static const working = 'working';
  static const background = 'background';
  static const blocked = 'blocked'; // asks you something, on its screen
  static const done = 'done'; // finished, and not looked at yet
  static const idle = 'idle';
  static const asleep = 'asleep';
  static const exited = 'exited';
  static const gone = 'gone'; // in events only
}

/// An agent of a tab, "2:codex".
class Agent {
  Agent({
    required this.id,
    required this.number,
    required this.kind,
    required this.state,
    this.model = '',
    this.contextPercent,
    this.reviewer = false,
    this.messagesWaiting = 0,
  });

  final String id;

  /// Its number in the tab, as the user sees it.
  final int number;
  final String kind;
  final String state;
  final String model;
  final double? contextPercent;
  final bool reviewer;
  final int messagesWaiting;

  String get label => "$number:$kind";

  factory Agent.fromJson(Map<String, dynamic> j) => Agent(
    id: j['id'] as String? ?? '',
    number: _int(j["num"]),
    kind: j['kind'] as String? ?? '',
    state: j['state'] as String? ?? '',
    model: j['model'] as String? ?? '',
    contextPercent: (j['context_percent'] as num?)?.toDouble(),
    reviewer: j['reviewer'] as bool? ?? false,
    messagesWaiting: _int(j['messages_waiting']),
  );
}

/// A branch of a tab, with its pull request and CI once nerdr has looked
/// them up.
class Branch {
  Branch({
    required this.repo,
    required this.branch,
    this.ahead = 0,
    this.behind = 0,
    this.linesAdded = 0,
    this.linesDeleted = 0,
    this.filesChanged = 0,
    this.pushed = false,
    this.pr,
    this.prState = '',
    this.prUrl = '',
    this.ci = '',
    this.commitsAfterPr = 0,
  });

  final String repo;
  final String branch;
  final int ahead, behind, linesAdded, linesDeleted, filesChanged;
  final bool pushed;
  final int? pr;
  final String prState; // OPEN, CLOSED, MERGED
  final String prUrl;
  final String ci; // pass, fail, pending
  final int commitsAfterPr;

  factory Branch.fromJson(Map<String, dynamic> j) => Branch(
    repo: j['repo'] as String? ?? '',
    branch: j['branch'] as String? ?? '',
    ahead: _int(j['ahead']),
    behind: _int(j['behind']),
    linesAdded: _int(j['lines_added']),
    linesDeleted: _int(j['lines_deleted']),
    filesChanged: _int(j['files_changed']),
    pushed: j['pushed'] as bool? ?? false,
    pr: (j['pr'] as num?)?.toInt(),
    prState: j['pr_state'] as String? ?? '',
    prUrl: j['pr_url'] as String? ?? '',
    ci: j['ci'] as String? ?? '',
    commitsAfterPr: _int(j['commits_after_pr']),
  );
}

/// A terminal pane of a tab.
class Terminal {
  Terminal({
    required this.id,
    required this.name,
    this.command = '',
    this.running = false,
  });

  final String id;
  final String name;
  final String command;
  final bool running;

  factory Terminal.fromJson(Map<String, dynamic> j) => Terminal(
    id: j['id'] as String? ?? '',
    name: j['name'] as String? ?? '',
    command: j['command'] as String? ?? '',
    running: j['running'] as bool? ?? false,
  );
}

/// A tab: a branch in a worktree, and the agents working in it.
class NerdrTab {
  NerdrTab({
    required this.id,
    required this.name,
    this.dir = '',
    this.group = '',
    this.status = '',
    this.task = '',
    this.agents = const [],
    this.branches = const [],
    this.terminals = const [],
  });

  final String id;
  final String name;
  final String dir;
  final String group;
  final String status;
  final String task;
  final List<Agent> agents;
  final List<Branch> branches;
  final List<Terminal> terminals;

  factory NerdrTab.fromJson(Map<String, dynamic> j) => NerdrTab(
    id: j['id'] as String? ?? '',
    name: j['name'] as String? ?? '',
    dir: j['dir'] as String? ?? '',
    group: j['group'] as String? ?? '',
    status: j['status'] as String? ?? '',
    task: j['task'] as String? ?? '',
    agents: _list(j['agents'], Agent.fromJson),
    branches: _list(j['branches'], Branch.fromJson),
    terminals: _list(j['terminals'], Terminal.fromJson),
  );

  NerdrTab copyWith({String? name, List<Agent>? agents}) => NerdrTab(
    id: id,
    name: name ?? this.name,
    dir: dir,
    group: group,
    status: status,
    task: task,
    agents: agents ?? this.agents,
    branches: branches,
    terminals: terminals,
  );
}

/// Something nerdr asks the user, to answer yes or no.
class Question {
  Question({
    required this.id,
    required this.kind,
    required this.text,
    this.agent = '',
    this.plugin = '',
    this.dir = '',
    this.repos = const [],
    this.until,
  });

  final int id;
  final String kind; // repo_setup, plugin_run
  final String text;
  final String agent;
  final String plugin;
  final String dir;
  final List<String> repos;
  final DateTime? until;

  factory Question.fromJson(Map<String, dynamic> j) => Question(
    id: _int(j['id']),
    kind: j['kind'] as String? ?? '',
    text: j['text'] as String? ?? '',
    agent: j['agent'] as String? ?? '',
    plugin: j['plugin'] as String? ?? '',
    dir: j['dir'] as String? ?? '',
    repos: _strings(j['repos']),
    until: DateTime.tryParse(j['until'] as String? ?? ''),
  );
}

/// A repository a tab can be made in.
class Repo {
  Repo({required this.name, required this.path});

  final String name;
  final String path;

  factory Repo.fromJson(Map<String, dynamic> j) =>
      Repo(name: j['name'] as String? ?? '', path: j['path'] as String? ?? '');
}

/// What `state` gives.
class NerdrState {
  NerdrState({
    required this.root,
    required this.tabs,
    required this.waiting,
    required this.questions,
    required this.agents,
  });

  final String root;
  final List<NerdrTab> tabs;

  /// The IDs of the agents that need the user, neediest first.
  final List<String> waiting;
  final List<Question> questions;

  /// The kinds of agent there are to start, as in "claude".
  final List<String> agents;

  factory NerdrState.fromJson(Map<String, dynamic> j) => NerdrState(
    root: j['root'] as String? ?? '',
    tabs: _list(j['tabs'], NerdrTab.fromJson),
    waiting: _strings(j['waiting']),
    questions: _list(j['questions'], Question.fromJson),
    agents: _strings(j['agents']),
  );

  static List<Repo> reposFromJson(Object? v) => _list(v, Repo.fromJson);
  static List<String> strings(Object? v) => _strings(v);
}

/// A device that is notified, as `push_devices` lists it.
class PushDevice {
  PushDevice({
    required this.device,
    required this.name,
    required this.platform,
    required this.on,
  });

  final String device;
  final String name;
  final String platform;
  final bool on;

  factory PushDevice.fromJson(Map<String, dynamic> j) => PushDevice(
    device: j['device'] as String? ?? '',
    name: j['name'] as String? ?? '',
    platform: j['platform'] as String? ?? '',
    on: j['on'] as bool? ?? false,
  );

  static List<PushDevice> listFromJson(Object? v) =>
      _list(v, PushDevice.fromJson);
}
