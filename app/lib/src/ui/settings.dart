import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../app.dart';
import '../config.dart';
import '../hub.dart';
import '../protocol/client.dart';
import '../protocol/models.dart';
import '../session.dart';
import '../transport.dart';
import 'common.dart';
import 'firebase_settings.dart';
import 'home.dart';
import 'voice_settings.dart';

/// The servers the app connects to, the app's SSH key, speech, and the
/// notifications.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final deviceName = TextEditingController();
  late final Hub hub;

  /// The devices each server's connector notifies, by server ID, and why
  /// they could not be had.
  final devices = <String, List<PushDevice>>{};
  final devicesError = <String, String>{};

  /// The connection each server's devices were asked over: a new one,
  /// as after the host changed, is asked again.
  final _askedOver = <String, ProtocolClient?>{};
  StreamSubscription<String>? _registered;

  @override
  void initState() {
    super.initState();
    final scope = AppScope.of(context);
    deviceName.text = scope.settings.deviceName;
    hub = scope.hub..addListener(_changed);
    // This device is registered after the connection is up: the list is
    // asked for again once it is in it.
    _registered = scope.push.registered.listen((id) {
      if (hub.session(id) case final s?) _loadDevices(s);
    });
    _askAnew();
  }

  @override
  void dispose() {
    hub.removeListener(_changed);
    _registered?.cancel();
    deviceName.dispose();
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    _askAnew();
    setState(() {});
  }

  /// A server connected, or connected again, while the screen is open:
  /// its devices are asked for anew.
  void _askAnew() {
    for (final s in hub.sessions) {
      if (_askedOver.containsKey(s.id) && _askedOver[s.id] == s.client) {
        continue;
      }
      _askedOver[s.id] = s.client;
      devices.remove(s.id);
      devicesError.remove(s.id);
      _loadDevices(s);
    }
  }

  /// Asks s's connector for its devices. An answer over a connection that
  /// is no longer s's is of another connector, and is dropped.
  Future<void> _loadDevices(Session s) async {
    final c = s.client;
    if (c == null) return;
    try {
      final res = await c.request('push_devices');
      if (!mounted || s.client != c) return;
      setState(() {
        devices[s.id] = PushDevice.listFromJson(res);
        devicesError.remove(s.id);
      });
    } catch (e) {
      if (!mounted || s.client != c) return;
      setState(() => devicesError[s.id] = '$e');
    }
  }

  Future<void> _edit(ServerConfig? server) => Navigator.of(
    context,
  ).push(MaterialPageRoute<void>(builder: (_) => ServerScreen(server: server)));

  @override
  Widget build(BuildContext context) {
    final scope = AppScope.of(context);
    final text = Theme.of(context).textTheme;
    final servers = scope.settings.servers;
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListView(
        padding: screenPadding(context),
        children: [
          Text('Servers', style: text.titleMedium),
          const Text(
            'The app connects to each at once, and shows the folders of all '
            'of them together.',
          ),
          for (final c in servers)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: LinkChip.of(scope.hub.session(c.id)),
              title: Text(c.label),
              subtitle: Text(
                '${c.user}@${c.address}'
                '${c.via.trim().isEmpty ? '' : ', and its [[servers]]'}',
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => _edit(c),
            ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              icon: const Icon(Icons.add),
              label: const Text('Add a server'),
              onPressed: () => _edit(null),
            ),
          ),
          const SizedBox(height: 16),
          const PublicKeySection(),
          const SizedBox(height: 16),
          Text('Speech', style: text.titleMedium),
          const SizedBox(height: 8),
          VoiceSettings(settings: scope.settings),
          const SizedBox(height: 16),
          Text('Notifications', style: text.titleMedium),
          const SizedBox(height: 8),
          ..._push(context),
        ],
      ),
    );
  }

  List<Widget> _push(BuildContext context) {
    final scope = AppScope.of(context);
    // A project of the user's own, for a relay of their own; iOS needs
    // the APNs key of the app's publisher, so only the app's own.
    final project = [
      if (Platform.isAndroid) ...[
        const SizedBox(height: 16),
        const FirebaseProjectSection(),
      ],
    ];
    if (!scope.push.available) {
      return [
        Text(scope.push.why ?? 'There are no notifications.'),
        ...project,
      ];
    }
    final many = scope.hub.sessions.length > 1;
    return [
      Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: TextField(
          controller: deviceName,
          decoration: const InputDecoration(
            labelText: 'This device\'s name',
            helperText: 'Each server is told it when the app next connects.',
            border: OutlineInputBorder(),
          ),
          onChanged: (v) {
            if (v.trim().isNotEmpty) scope.settings.setDeviceName(v.trim());
          },
        ),
      ),
      const Text(
        'When an agent asks something or is done, and when nerdr asks. Each '
        'server needs nerdr-mobile watch to run on it, with a relay; the '
        'app cannot tell whether it does. The bell on the home screen mutes '
        'them on every server at once.',
      ),
      for (final s in scope.hub.sessions) ...[
        if (many)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(
              s.server?.label ?? '',
              style: Theme.of(context).textTheme.titleSmall,
            ),
          ),
        ..._devices(context, s),
      ],
      ...project,
    ];
  }

  /// The devices s's connector notifies: this one to turn on or off, the
  /// others to forget.
  List<Widget> _devices(BuildContext context, Session s) {
    final scope = AppScope.of(context);
    final list = devices[s.id];
    final mine = scope.settings.pushDevice(s.id);
    final me = list?.where((d) => d.device == mine).firstOrNull;
    if (s.link != Link.connected) {
      return [const Text('Connect to see the devices that are notified.')];
    }
    if (devicesError[s.id] case final e?) return [Text(e)];
    if (list == null) return [const LinearProgressIndicator()];
    return [
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('Notify this device'),
        value: me?.on ?? false,
        onChanged: me == null
            ? null
            : (on) async {
                final c = s.client;
                if (c == null) return;
                if (await attempt(context, () => scope.push.set(s.id, c, on))) {
                  await _loadDevices(s);
                }
              },
      ),
      for (final d in list)
        if (d.device != mine)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(
              d.platform == 'ios' ? Icons.phone_iphone : Icons.phone_android,
            ),
            title: Text(d.name.isEmpty ? d.device : d.name),
            subtitle: Text(d.on ? 'notified' : 'off'),
            trailing: IconButton(
              icon: const Icon(Icons.delete_outline),
              tooltip: 'Forget this device',
              onPressed: () async {
                final c = s.client;
                if (c == null) return;
                if (await attempt(
                  context,
                  () => c.request('push_unregister', {'device': d.device}),
                )) {
                  await _loadDevices(s);
                }
              },
            ),
          ),
    ];
  }
}

/// One server: where its connector is and how it is reached. With no
/// server, adds one.
class ServerScreen extends StatefulWidget {
  const ServerScreen({super.key, this.server, this.firstRun = false});

  /// The server to change; null to add one.
  final ServerConfig? server;

  /// The first time, there is no server yet, and saving goes on to the
  /// tabs.
  final bool firstRun;

  @override
  State<ServerScreen> createState() => _ServerScreenState();
}

class _ServerScreenState extends State<ServerScreen> {
  final name = TextEditingController();
  final host = TextEditingController();
  final user = TextEditingController();
  final port = TextEditingController(text: '22');
  final command = TextEditingController(text: ServerConfig.defaultCommand);
  final via = TextEditingController();

  @override
  void initState() {
    super.initState();
    if (widget.server case final c?) {
      name.text = c.name;
      host.text = c.host;
      user.text = c.user;
      port.text = '${c.port}';
      command.text = c.command;
      via.text = c.via;
    }
  }

  @override
  void dispose() {
    for (final c in [name, host, user, port, command, via]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    final scope = AppScope.of(context);
    final p = int.tryParse(port.text.trim());
    if (host.text.trim().isEmpty || user.text.trim().isEmpty || p == null) {
      showError(context, 'Say the host, the user and the port.');
      return;
    }
    final next = ServerConfig(
      id: widget.server?.id ?? ServerConfig.newId(),
      name: name.text.trim(),
      host: host.text.trim(),
      port: p,
      user: user.text.trim(),
      command: command.text.trim().isEmpty
          ? ServerConfig.defaultCommand
          : command.text.trim(),
      via: via.text.trim(),
    );
    // Another machine or user is another connector, with devices of its
    // own: the one before is told to stop notifying this device first.
    final changed = switch (widget.server) {
      final old? => old.address != next.address || old.user != next.user,
      null => false,
    };
    if (changed) {
      await scope.push.hold(next.id);
      if (!mounted || !await _stopNotifying(widget.server!, 'Save anyway')) {
        scope.push.release(next.id);
        return;
      }
    }
    await scope.settings.putServer(next);
    // The new connector registers this device anew when it connects.
    scope.push.release(next.id);
    scope.hub.sync();
    if (!mounted) return;
    if (widget.firstRun) {
      await Navigator.of(context).pushReplacement(
        MaterialPageRoute<void>(builder: (_) => const HomeScreen()),
      );
    } else {
      Navigator.of(context).pop();
    }
  }

  /// Tells server's connector to stop notifying this device, and forgets
  /// the device's ID there; true to go on. When it cannot be told, the
  /// user is asked whether to go on anyway, as [goOn] says. The caller
  /// holds registrations with it first (Push.hold), so that one on its
  /// way has given its ID, and none begins meanwhile.
  Future<bool> _stopNotifying(ServerConfig server, String goOn) async {
    final scope = AppScope.of(context);
    final device = scope.settings.pushDevice(server.id);
    if (device == null) return true;
    final client = scope.hub.session(server.id)?.client;
    Object? why;
    if (client == null) {
      why = 'the app is not connected to it';
    } else {
      try {
        await client.request('push_unregister', {'device': device});
      } catch (e) {
        why = e;
      }
    }
    if (why != null &&
        (!mounted ||
            !await confirm(
              context,
              'Notifications not stopped',
              '${server.label} (${server.user}@${server.address}) could not '
                  'be told to stop notifying this device: $why.\n\n'
                  '$goOn? It may go on notifying this device until you '
                  'forget the device on it from another phone, or remove '
                  'it from devices.json in ~/.config/nerdr-mobile there.',
              action: goOn,
            ))) {
      return false;
    }
    await scope.settings.setPushDevice(server.id, null);
    return true;
  }

  /// Removes the server, telling its connector first to stop notifying
  /// this device, if it has it.
  Future<void> _remove() async {
    final scope = AppScope.of(context);
    final server = widget.server!;
    if (!await confirm(
      context,
      'Remove ${server.label}?',
      'The app no longer connects to it. nerdr and its agents there go on '
          'as they are.',
    )) {
      return;
    }
    await scope.push.hold(server.id);
    if (!mounted || !await _stopNotifying(server, 'Remove it anyway')) {
      scope.push.release(server.id);
      return;
    }
    await scope.settings.removeServer(server.id);
    scope.hub.sync();
    scope.push.release(server.id);
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final scope = AppScope.of(context);
    final text = Theme.of(context).textTheme;
    final server = widget.server;
    final known = server == null
        ? null
        : scope.settings.hostKey(server.address);
    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.firstRun
              ? 'Set up nerdr'
              : server == null
              ? 'Add a server'
              : server.label,
        ),
        actions: [TextButton(onPressed: _save, child: const Text('Save'))],
      ),
      body: ListView(
        padding: screenPadding(context),
        children: [
          if (widget.firstRun || server == null)
            const Padding(
              padding: EdgeInsets.only(bottom: 16),
              child: Text(
                'The app reaches nerdr over SSH, on the machine nerdr runs '
                'on, by running nerdr-mobile serve there. Put the phone and '
                'the machine on the same private network, as with '
                'Tailscale, and add the app\'s key below to '
                '~/.ssh/authorized_keys on the machine.',
              ),
            ),
          _field(host, 'Host', hint: 'box, or box.tailnet.ts.net'),
          _field(user, 'User'),
          _field(port, 'Port', number: true),
          _field(
            name,
            'Name',
            hint: 'What the app calls it; the host if empty',
          ),
          ExpansionTile(
            title: const Text('Advanced'),
            tilePadding: EdgeInsets.zero,
            childrenPadding: EdgeInsets.zero,
            initiallyExpanded:
                via.text.trim().isNotEmpty ||
                command.text.trim().isNotEmpty &&
                    command.text.trim() != ServerConfig.defaultCommand,
            children: [
              const Padding(
                padding: EdgeInsets.only(bottom: 12),
                child: Text(
                  'The machines in [[servers]] of nerdr\'s config on this '
                  'one can be reached through it, as nerdr\'s window there '
                  'shows them, with no SSH from the phone to each: say the '
                  'folder nerdr runs in here. Each must take this machine\'s '
                  'SSH key without a password.',
                ),
              ),
              _field(
                via,
                'Through nerdr in',
                hint: 'empty for this machine only, or ~/develop',
              ),
              const Padding(
                padding: EdgeInsets.only(bottom: 12),
                child: Text(
                  'What the app runs over SSH. The app finds nerdr-mobile '
                  'itself, in PATH or in ~/.local/bin, ~/bin, ~/go/bin, '
                  '/usr/local/bin and /opt/homebrew/bin; give its full path '
                  'if it is somewhere else. Add folders to serve only '
                  'those, as in nerdr-mobile serve ~/develop.',
                ),
              ),
              _field(command, 'Command', hint: ServerConfig.defaultCommand),
            ],
          ),
          if (widget.firstRun || server == null) ...[
            const SizedBox(height: 16),
            const PublicKeySection(),
          ],
          if (server != null) ...[
            const SizedBox(height: 16),
            Text('Host key of ${server.address}', style: text.titleMedium),
            const SizedBox(height: 8),
            Text(
              known == null
                  ? 'Not trusted yet: the app shows it for you to check when it first '
                        'connects.'
                  : '$known',
              style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
            ),
            if (known != null)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  onPressed: () => _forgetHostKey(context, server),
                  child: const Text('Forget it…'),
                ),
              ),
            const SizedBox(height: 16),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                style: TextButton.styleFrom(
                  foregroundColor: Theme.of(context).colorScheme.error,
                ),
                icon: const Icon(Icons.delete_outline),
                label: const Text('Remove this server…'),
                onPressed: _remove,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _field(
    TextEditingController c,
    String label, {
    String? hint,
    bool number = false,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: TextField(
      controller: c,
      autocorrect: false,
      keyboardType: number ? TextInputType.number : TextInputType.text,
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        border: const OutlineInputBorder(),
      ),
    ),
  );

  Future<void> _forgetHostKey(BuildContext context, ServerConfig server) async {
    final settings = AppScope.of(context).settings;
    if (!await confirm(
      context,
      'Forget the host key?',
      'The next key the server shows is taken and remembered. Do this only '
          'if you know why the key changed.',
    )) {
      return;
    }
    await settings.setHostKey(server.address, null);
    if (mounted) setState(() {});
  }
}

/// The app's public SSH key, one for every server, to copy into
/// authorized_keys; and making a new one.
class PublicKeySection extends StatefulWidget {
  const PublicKeySection({super.key});

  @override
  State<PublicKeySection> createState() => _PublicKeySectionState();
}

class _PublicKeySectionState extends State<PublicKeySection> {
  SshKey? key;

  @override
  void initState() {
    super.initState();
    AppScope.of(context).settings.sshKey().then((k) {
      if (mounted) setState(() => key = k);
    });
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('The app\'s public SSH key', style: text.titleMedium),
        const SizedBox(height: 4),
        const Text(
          'Add this line to ~/.ssh/authorized_keys on each server. It is the '
          'public half, safe to share; the private half stays in the '
          'phone\'s secure storage and is never shown.',
        ),
        const SizedBox(height: 8),
        if (key == null)
          const LinearProgressIndicator()
        else ...[
          SelectableText(
            key!.authorizedKey,
            style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
          ),
          Row(
            children: [
              TextButton.icon(
                icon: const Icon(Icons.copy),
                label: const Text('Copy'),
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: key!.authorizedKey));
                  showError(context, 'Copied the public key.');
                },
              ),
              TextButton(
                onPressed: _newKey,
                child: const Text('Make a new key…'),
              ),
            ],
          ),
        ],
      ],
    );
  }

  Future<void> _newKey() async {
    final settings = AppScope.of(context).settings;
    if (!await confirm(
      context,
      'Make a new key?',
      'The old key no longer works on any server, and the new one must be '
          'added to authorized_keys on each.',
    )) {
      return;
    }
    await settings.resetSshKey();
    final k = await settings.sshKey();
    if (mounted) setState(() => key = k);
  }
}

/// Shows the host key session's server showed, which is not trusted yet,
/// and how to check it on the machine. If the user trusts it, it is kept,
/// and the session connects; from then on no other key is taken.
Future<void> checkHostKey(BuildContext context, Session session) async {
  final u = session.untrusted;
  if (u == null) return;
  final settings = AppScope.of(context).settings;
  const mono = TextStyle(fontFamily: 'monospace', fontSize: 12);
  final trust =
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text('Is this ${u.address}?'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('The server shows this host key:'),
                const SizedBox(height: 8),
                SelectableText(
                  '${u.key}',
                  key: const Key('host-key'),
                  style: mono,
                ),
                const SizedBox(height: 16),
                const Text('On the machine, this prints the keys it has:'),
                const SizedBox(height: 8),
                const SelectableText(
                  'for f in /etc/ssh/ssh_host_*_key.pub; do '
                  'ssh-keygen -lf "\$f"; done',
                  style: mono,
                ),
                const SizedBox(height: 16),
                const Text(
                  'Trust it only if one of them is the same. If none is, '
                  'something between the phone and the machine answers in '
                  'its place.',
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('Trust it'),
            ),
          ],
        ),
      ) ??
      false;
  // Only the key that was shown: another shown since is asked about anew.
  if (!trust || !identical(session.untrusted, u)) return;
  await trustHostKey(settings, session, u);
}

/// Keeps u's key as the one trusted for its address, and connects session
/// anew. A key trusted for the address meanwhile, as for another server
/// of the same address, is never put aside here: the session connects
/// against that one, and a key that differs is refused as changed.
Future<void> trustHostKey(
  Settings settings,
  Session session,
  HostKeyUnknown u,
) async {
  if (settings.hostKey(u.address) == null) {
    await settings.setHostKey(u.address, u.key);
  }
  await session.restart();
}

/// Asks whether to go on; true when the user says so.
Future<bool> confirm(
  BuildContext context,
  String title,
  String body, {
  String action = 'Go on',
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(action),
          ),
        ],
      ),
    ) ??
    false;
