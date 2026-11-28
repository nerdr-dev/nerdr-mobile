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
/// One on another machine, reached through `nerdr api --servers`, has
/// [machine], and is named by it.
class FolderInfo {
  FolderInfo({
    required this.folder,
    required this.running,
    this.machine,
    this.nerdr = '',
    this.error = '',
    this.key,
    this.gone = false,
  });

  final String folder;
  final String? machine;
  final bool running;
  final String nerdr;
  final String error;

  /// What notifications name it by; null from an older connector.
  final String? key;

  /// A machine the connector follows no longer: it left `[[servers]]`.
  final bool gone;

  factory FolderInfo.fromJson(Map<String, dynamic> j) => FolderInfo(
    folder: j['folder'] as String? ?? '',
    machine: switch (j['machine']) {
      final String m when m.isNotEmpty && m != 'local' => m,
      _ => null,
    },
    running: j['running'] as bool? ?? false,
    nerdr: j['nerdr'] as String? ?? '',
    error: j['error'] as String? ?? '',
    key: j['key'] as String?,
    gone: j['gone'] as bool? ?? false,
  );
}

/// A folder with saved tabs where nerdr does not run: the app can start
/// it there.
class StoppedFolder {
  StoppedFolder({required this.folder, this.tabs = 0, this.saved});

  final String folder;

  /// How many tabs were saved, and when.
  final int tabs;
  final DateTime? saved;

  factory StoppedFolder.fromJson(Map<String, dynamic> j) => StoppedFolder(
    folder: j['folder'] as String? ?? '',
    tabs: _int(j['tabs']),
    saved: DateTime.tryParse(j['saved'] as String? ?? ''),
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
    this.spinoff,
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

  /// The parts its agent asked to have split off into new tabs, while
  /// the user is yet to go through them; null when none wait, or from a
  /// nerdr that does not say.
  final Spinoff? spinoff;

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
    spinoff: Spinoff.fromJsonOrNull(j['spinoff']),
  );

  /// The repositories of the tab's branches, sorted and joined, as in
  /// `api + web`; empty for a tab with no branch.
  String get repo {
    final names = {
      for (final b in branches)
        if (b.repo.isNotEmpty) b.repo,
    }.toList()..sort(_byName);
    return names.join(' + ');
  }

  /// The tab's light, as nerdr's Tab.Lit: the state of its agents that
  /// counts most within a tab, where working beats done, for the tab's
  /// work is not over while any agent is at it.
  String get lit {
    // From the tab's own agent, as nerdr's Lit: a tab asleep shows so.
    final own = agents.where((a) => !a.reviewer).firstOrNull;
    var best = own?.state ?? AgentStates.exited;
    for (final a in agents) {
      // A reviewer only raises the light, while it is at work or asks
      // (nerdr's AgentLit); its being done is the agent's to show.
      if (a.reviewer &&
          a.state != AgentStates.blocked &&
          a.state != AgentStates.working &&
          a.state != AgentStates.background) {
        continue;
      }
      if (inTabRank(a.state) > inTabRank(best)) best = a.state;
    }
    return best;
  }

  NerdrTab copyWith({String? name, List<Agent>? agents}) =>
      _with(name: name ?? this.name, agents: agents ?? this.agents);

  /// The tab with s as its spinoff, which may be none.
  NerdrTab withSpinoff(Spinoff? s) =>
      _with(spinoff: s, clearSpinoff: s == null);

  NerdrTab _with({
    String? name,
    List<Agent>? agents,
    Spinoff? spinoff,
    bool clearSpinoff = false,
  }) => NerdrTab(
    id: id,
    name: name ?? this.name,
    dir: dir,
    group: group,
    status: status,
    task: task,
    agents: agents ?? this.agents,
    branches: branches,
    terminals: terminals,
    spinoff: clearSpinoff ? null : spinoff ?? this.spinoff,
  );

  /// The tab's own agent: the first that is not a reviewer.
  Agent? get ownAgent => agents.where((a) => !a.reviewer).firstOrNull;
}

int _byName(String a, String b) {
  final c = a.toLowerCase().compareTo(b.toLowerCase());
  return c != 0 ? c : a.compareTo(b);
}

/// How much a state counts within a tab (nerdr's inTabRank).
int inTabRank(String state) => switch (state) {
  AgentStates.blocked => 7,
  AgentStates.working => 6,
  AgentStates.background => 5,
  AgentStates.done => 4,
  AgentStates.idle => 3,
  AgentStates.starting => 2,
  _ => 1,
};

/// How much a state counts between tabs (nerdr's StatusRank): here done
/// beats working, as it waits for you.
int statusRank(String state) => switch (state) {
  AgentStates.blocked => 7,
  AgentStates.done => 6,
  AgentStates.working => 5,
  AgentStates.background => 4,
  AgentStates.idle => 3,
  AgentStates.starting => 2,
  _ => 1,
};

/// The light of a group of tabs (nerdr's GroupStatus).
String groupLit(Iterable<NerdrTab> tabs) {
  // From the first tab: tabs that are all asleep show so, not as exited,
  // the two being of one rank.
  var best = tabs.firstOrNull?.lit ?? AgentStates.exited;
  for (final t in tabs) {
    if (statusRank(t.lit) > statusRank(best)) best = t.lit;
  }
  return best;
}

/// Tabs grouped by [NerdrTab.repo]: the repositories in alphabetical order,
/// and the tabs of each by name. Tabs with no repository come last, under
/// an empty name.
List<({String repo, List<NerdrTab> tabs})> tabsByRepo(Iterable<NerdrTab> tabs) {
  final groups = <String, List<NerdrTab>>{};
  for (final t in tabs) {
    groups.putIfAbsent(t.repo, () => []).add(t);
  }
  final repos = groups.keys.toList()
    ..sort((a, b) {
      if (a.isEmpty != b.isEmpty) return a.isEmpty ? 1 : -1;
      return _byName(a, b);
    });
  return [
    for (final r in repos)
      (repo: r, tabs: groups[r]!..sort((a, b) => _byName(a.name, b.name))),
  ];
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

/// A part of its work an agent asks to have split off into a tab of its
/// own: the user names the branch, picks the agent, or skips it.
class SpinoffPart {
  SpinoffPart({
    required this.id,
    required this.branch,
    this.summary = '',
    this.commits = const [],
    this.repos = const [],
    this.inRepos = const [],
    this.sandboxed = false,
    this.promptReady = false,
    this.kinds,
    this.kind = '',
  });

  final String id;

  /// The branch the agent proposes.
  final String branch;
  final String summary;

  /// The commits the new branch can start with.
  final List<String> commits;
  final List<String> repos;

  /// With no repos named, those of the tab's its commits are in.
  final List<String> inRepos;

  /// Sent from an agent in a sandbox: only an agent in one may take it.
  final bool sandboxed;

  /// Whether the agent has sent the part's prompt yet: its tab cannot be
  /// made before.
  final bool promptReady;

  /// The agents that may run in its tab, null from a nerdr that does not
  /// say; and the one nerdr picks, "" when there is none.
  final List<String>? kinds;
  final String kind;

  factory SpinoffPart.fromJson(Map<String, dynamic> j) => SpinoffPart(
    id: j['id'] as String? ?? '',
    branch: j['branch'] as String? ?? '',
    summary: j['summary'] as String? ?? '',
    commits: _strings(j['commits']),
    repos: _strings(j['repos']),
    inRepos: _strings(j['in_repos']),
    sandboxed: j['sandboxed'] as bool? ?? false,
    promptReady: j['prompt_ready'] as bool? ?? false,
    kinds: j['kinds'] is List ? _strings(j['kinds']) : null,
    kind: j['kind'] as String? ?? '',
  );

  /// The agents its tab can be made with, of those there are.
  List<String> kindsOf(List<String> available) => kinds ?? available;
}

/// The parts of a tab's work waiting for the user to go through, one at
/// a time, the first first.
class Spinoff {
  Spinoff({required this.parts, this.done = 0, this.busy = '', this.failed});

  final List<SpinoffPart> parts;

  /// How many of the plan's parts were gone through already.
  final int done;

  /// What nerdr is doing about the first, as "making fix-a…"; "" when
  /// nothing.
  final String busy;

  /// Why the first one's tab could not be made, to put right.
  final ({String branch, String err})? failed;

  SpinoffPart? get first => parts.firstOrNull;

  static Spinoff? fromJsonOrNull(Object? v) {
    if (v is! Map<String, dynamic>) return null;
    final f = v['failed'];
    final s = Spinoff(
      parts: _list(v['parts'], SpinoffPart.fromJson),
      done: _int(v['done']),
      busy: v['busy'] as String? ?? '',
      failed: f is Map<String, dynamic>
          ? (
              branch: f['branch'] as String? ?? '',
              err: f['err'] as String? ?? '',
            )
          : null,
    );
    return s.parts.isEmpty ? null : s;
  }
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

/// A TCP port a program listens on, on the machine (the connector's
/// `ports`).
class ListeningPort {
  ListeningPort({
    required this.port,
    this.host = '127.0.0.1',
    this.process = '',
    this.command = '',
    this.dir = '',
    this.http = false,
  });

  final int port;
  final String host;
  final String process;
  final String command;
  final String dir;
  final bool http;

  factory ListeningPort.fromJson(Map<String, dynamic> j) => ListeningPort(
    port: _int(j['port']),
    host: j['host'] as String? ?? '127.0.0.1',
    process: j['process'] as String? ?? '',
    command: j['command'] as String? ?? '',
    dir: j['dir'] as String? ?? '',
    http: j['http'] as bool? ?? false,
  );

  static List<ListeningPort> listFromJson(Object? v) =>
      _list(v, ListeningPort.fromJson);

  /// Programs that serve HTTP of their own, not something being built:
  /// the agents, and nerdr.
  static const agents = {
    'claude',
    'codex',
    'agy',
    'gemini',
    'opencode',
    'cursor-agent',
    'nerdr',
    'nerdr-mobile',
  };

  /// Whether it is likely a preview: HTTP, and not an agent's own.
  bool get preview => http && !agents.contains(process);

  /// Whether it runs in dir or under it.
  bool inDir(String d) =>
      d.isNotEmpty && dir.isNotEmpty && (dir == d || dir.startsWith('$d/'));
}

/// The ports to offer for a preview from tab dir: those in the tab first,
/// then the rest that look like previews; each by port.
({List<ListeningPort> here, List<ListeningPort> elsewhere}) previewPorts(
  List<ListeningPort> ports,
  String dir,
) {
  final likely = ports.where((p) => p.preview).toList()
    ..sort((a, b) => a.port.compareTo(b.port));
  return (
    here: [
      for (final p in likely)
        if (p.inDir(dir)) p,
    ],
    elsewhere: [
      for (final p in likely)
        if (!p.inDir(dir)) p,
    ],
  );
}
