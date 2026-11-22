import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../app.dart';
import '../config.dart';
import '../protocol/models.dart';
import '../session.dart';
import 'common.dart';
import 'home.dart';
import 'voice_settings.dart';

/// Where the connector is, the app's SSH key, speech, and the
/// notifications.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, this.firstRun = false});

  /// The first time, there is no server yet, and saving goes on to the
  /// tabs.
  final bool firstRun;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final host = TextEditingController();
  final user = TextEditingController();
  final port = TextEditingController(text: '22');
  final command = TextEditingController(text: ServerConfig.defaultCommand);
  final deviceName = TextEditingController();
  SshKey? key;
  List<PushDevice>? devices;
  String? devicesError;

  @override
  void initState() {
    super.initState();
    final s = AppScope.of(context).settings;
    if (s.server case final c?) {
      host.text = c.host;
      user.text = c.user;
      port.text = '${c.port}';
      command.text = c.command;
    }
    deviceName.text = s.deviceName;
    s.sshKey().then((k) {
      if (mounted) setState(() => key = k);
    });
    _loadDevices();
  }

  @override
  void dispose() {
    for (final c in [host, user, port, command, deviceName]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _loadDevices() async {
    final c = AppScope.of(context).session.client;
    if (c == null) return;
    try {
      final res = await c.request('push_devices');
      if (mounted) setState(() => devices = PushDevice.listFromJson(res));
    } catch (e) {
      if (mounted) setState(() => devicesError = '$e');
    }
  }

  Future<void> _save() async {
    final scope = AppScope.of(context);
    final p = int.tryParse(port.text.trim());
    if (host.text.trim().isEmpty || user.text.trim().isEmpty || p == null) {
      showError(context, 'Say the host, the user and the port.');
      return;
    }
    await scope.settings.setServer(
      ServerConfig(
        host: host.text.trim(),
        port: p,
        user: user.text.trim(),
        command: command.text.trim().isEmpty
            ? ServerConfig.defaultCommand
            : command.text.trim(),
      ),
    );
    if (deviceName.text.trim().isNotEmpty) {
      await scope.settings.setDeviceName(deviceName.text.trim());
    }
    await scope.session.restart();
    if (!mounted) return;
    if (widget.firstRun) {
      await Navigator.of(context).pushReplacement(
        MaterialPageRoute<void>(builder: (_) => const HomeScreen()),
      );
    } else {
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final scope = AppScope.of(context);
    final text = Theme.of(context).textTheme;
    final server = scope.settings.server;
    final known = server == null
        ? null
        : scope.settings.hostKey(server.address);
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.firstRun ? 'Set up nerdr' : 'Settings'),
        actions: [TextButton(onPressed: _save, child: const Text('Save'))],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (widget.firstRun)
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
          Text('Server', style: text.titleMedium),
          const SizedBox(height: 8),
          _field(host, 'Host', hint: 'box, or box.tailnet.ts.net'),
          _field(user, 'User'),
          _field(port, 'Port', number: true),
          ExpansionTile(
            title: const Text('Advanced'),
            tilePadding: EdgeInsets.zero,
            childrenPadding: EdgeInsets.zero,
            initiallyExpanded:
                command.text.trim().isNotEmpty &&
                command.text.trim() != ServerConfig.defaultCommand,
            children: [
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
          const SizedBox(height: 16),
          Text('The app\'s public SSH key', style: text.titleMedium),
          const SizedBox(height: 4),
          const Text(
            'Add this line to ~/.ssh/authorized_keys on the machine. It is '
            'the public half, safe to share; the private half stays in the '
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
                  onPressed: () => _newKey(context),
                  child: const Text('Make a new key…'),
                ),
              ],
            ),
          ],
          if (server != null) ...[
            const SizedBox(height: 16),
            Text('Host key of ${server.address}', style: text.titleMedium),
            const SizedBox(height: 8),
            Text(
              known == null
                  ? 'Not known yet: it is remembered when the app first connects.'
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
          ],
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
    if (!scope.push.available) {
      return [Text(scope.push.why ?? 'There are no notifications.')];
    }
    final mine = scope.settings.pushDevice;
    final me = devices?.where((d) => d.device == mine).firstOrNull;
    return [
      _field(deviceName, 'This device\'s name'),
      if (scope.session.link != Link.connected)
        const Text('Connect to see the devices that are notified.')
      else if (devicesError != null)
        Text(devicesError!)
      else if (devices == null)
        const LinearProgressIndicator()
      else ...[
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Notify this device'),
          subtitle: const Text(
            'When an agent asks something or is done, and when nerdr asks. '
            'It needs nerdr-mobile watch to run on the machine, with a '
            'relay; the app cannot tell whether it does.',
          ),
          value: me?.on ?? false,
          onChanged: me == null
              ? null
              : (on) async {
                  final c = scope.session.client;
                  if (c == null) return;
                  if (await attempt(context, () => scope.push.set(c, on))) {
                    await _loadDevices();
                  }
                },
        ),
        for (final d in devices!)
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
                  final c = scope.session.client;
                  if (c == null) return;
                  if (await attempt(
                    context,
                    () => c.request('push_unregister', {'device': d.device}),
                  )) {
                    await _loadDevices();
                  }
                },
              ),
            ),
      ],
    ];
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

  Future<bool> _confirm(
    BuildContext context,
    String title,
    String body,
  ) async =>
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
              child: const Text('Go on'),
            ),
          ],
        ),
      ) ??
      false;

  Future<void> _newKey(BuildContext context) async {
    final settings = AppScope.of(context).settings;
    if (!await _confirm(
      context,
      'Make a new key?',
      'The old key no longer works, and the new one must be added to '
          'authorized_keys on the machine.',
    )) {
      return;
    }
    await settings.resetSshKey();
    final k = await settings.sshKey();
    if (mounted) setState(() => key = k);
  }

  Future<void> _forgetHostKey(BuildContext context, ServerConfig server) async {
    final settings = AppScope.of(context).settings;
    if (!await _confirm(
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
