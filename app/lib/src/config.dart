import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:pinenacl/ed25519.dart' as ed25519;
import 'package:shared_preferences/shared_preferences.dart';

import 'firebase_project.dart';
import 'voice/voice_config.dart';

/// Where a connector is, and how to start it. The app connects to each
/// of its servers at once.
class ServerConfig {
  const ServerConfig({
    this.id = '',
    this.name = '',
    required this.host,
    this.port = 22,
    required this.user,
    this.command = defaultCommand,
    this.via = '',
  });

  static const defaultCommand = 'nerdr-mobile serve';

  /// Names the server among the app's own, for good: it stays when the
  /// host or name is changed.
  final String id;

  /// What the app calls it; the host when left empty.
  final String name;

  final String host;
  final int port;
  final String user;

  /// The command run over SSH. SSH runs it without the login shell's
  /// PATH, so it can be a full path.
  final String command;

  /// A folder nerdr runs in on the machine, to reach through it the
  /// machines in [[servers]] of nerdr's config there too
  /// (`nerdr-mobile serve --servers FOLDER`); empty for none.
  final String via;

  /// How the app shows it.
  String get label => name.trim().isNotEmpty ? name.trim() : host;

  /// A new ID, for a server added.
  static String newId() {
    final r = Random.secure();
    return [
      for (var i = 0; i < 8; i++)
        r.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ].join();
  }

  ServerConfig copyWith({String? id}) => ServerConfig(
    id: id ?? this.id,
    name: name,
    host: host,
    port: port,
    user: user,
    command: command,
    via: via,
  );

  /// [command] with `--servers` [via] put after its `serve`, where flags
  /// go, or at its end when it has none.
  String get _command {
    final c = command.trim();
    if (via.trim().isEmpty) return c;
    final flag = "--servers '${via.trim().replaceAll("'", r"'\''")}'";
    final m = RegExp(r'(^|\s)serve(\s|$)').firstMatch(c);
    if (m == null) return '$c $flag';
    final at = m.end - (m.group(2)!.isEmpty ? 0 : 1);
    return '${c.substring(0, at)} $flag${c.substring(at)}';
  }

  /// Where nerdr-mobile is looked for when [command] names it bare and it
  /// is not in SSH's PATH.
  static const searched = [
    r'$HOME/.local/bin',
    r'$HOME/bin',
    r'$HOME/go/bin',
    '/usr/local/bin',
    '/opt/homebrew/bin',
  ];

  /// What is run over SSH: [command], but when it starts with a bare
  /// `nerdr-mobile`, that is looked for in [searched] too, and if it is
  /// nowhere, said so. It goes through sh, as the login shell may be fish
  /// or another that is not sh; the rest of the command is left to the
  /// login shell, as it would be without this, so `~` still works.
  String get remote {
    final command = _command;
    final words = command.split(RegExp(r'\s+'));
    if (words.first != 'nerdr-mobile') return command;
    final dirs = searched.map((d) => '"$d"').join(' ');
    final script =
        'p=\$(command -v nerdr-mobile) || '
        'for d in $dirs; do '
        'if [ -x "\$d/nerdr-mobile" ]; then p="\$d/nerdr-mobile"; break; fi; '
        'done; '
        'if [ -z "\$p" ]; then '
        'echo "nerdr-mobile was not found on the machine: not in PATH, nor in '
        '${searched.join(', ')}. Put it in one of those, or give its full '
        'path as the command in the settings." >&2; exit 127; fi; '
        'exec "\$p" "\$@"';
    final rest = command.substring('nerdr-mobile'.length);
    return "sh -c '$script' nerdr-mobile$rest";
  }

  /// How the host is named for its key: host, or host:port.
  String get address => port == 22 ? host : '$host:$port';

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'host': host,
    'port': port,
    'user': user,
    'command': command,
    'via': via,
  };

  factory ServerConfig.fromJson(Map<String, dynamic> j) => ServerConfig(
    id: j['id'] as String? ?? '',
    name: j['name'] as String? ?? '',
    host: j['host'] as String? ?? '',
    port: (j['port'] as num?)?.toInt() ?? 22,
    user: j['user'] as String? ?? '',
    command: j['command'] as String? ?? defaultCommand,
    via: j['via'] as String? ?? '',
  );
}

/// A host key, as SSH prints it: its type and SHA-256 fingerprint.
class HostKey {
  const HostKey(this.type, this.fingerprint);

  final String type;
  final String fingerprint;

  @override
  bool operator ==(Object other) =>
      other is HostKey &&
      other.type == type &&
      other.fingerprint == fingerprint;

  @override
  int get hashCode => Object.hash(type, fingerprint);

  @override
  String toString() => '$type $fingerprint';
}

/// What the app keeps: the servers, their host keys, the SSH key, the
/// device each connector notifies, and how it listens.
class Settings {
  Settings(this._prefs, this._secure);

  static Future<Settings> load() async {
    final s = Settings(
      await SharedPreferences.getInstance(),
      const FlutterSecureStorage(),
    );
    await s.migrate();
    return s;
  }

  final SharedPreferences _prefs;
  final FlutterSecureStorage _secure;

  /// Before there were several: the one server, and its device.
  static const _serverKey = 'server';
  static const _deviceKey = 'push_device';

  static const _serversKey = 'servers';
  static const _hostKeysKey = 'host_keys';
  static const _devicesKey = 'push_devices';
  static const _nameKey = 'device_name';
  static const _mutedKey = 'push_muted';
  static const _owedKey = 'push_owed';
  static const _sshKey = 'ssh_ed25519';
  static const _voiceKey = 'voice';
  static String _voiceApiKey(String provider) => 'voice_api_key_$provider';

  /// Takes the one server of an app from before there were several into
  /// the list, with its device.
  ///
  /// Each step can be done again: an app stopped halfway goes on from
  /// where it was the next time. The old keys go last.
  Future<void> migrate() async {
    final old = _prefs.getString(_serverKey);
    final device = _prefs.getString(_deviceKey);
    if (old == null && device == null) return;
    if (old != null && !_prefs.containsKey(_serversKey)) {
      await setServers([
        ServerConfig.fromJson(jsonDecode(old) as Map<String, dynamic>)
            .copyWith(id: ServerConfig.newId()),
      ]);
    }
    final first = servers.firstOrNull;
    if (device != null && first != null && pushDevice(first.id) == null) {
      await setPushDevice(first.id, device);
    }
    await _prefs.remove(_serverKey);
    await _prefs.remove(_deviceKey);
  }

  /// The servers, in the order they were added.
  List<ServerConfig> get servers {
    final s = _prefs.getString(_serversKey);
    if (s == null) return [];
    return [
      for (final j in jsonDecode(s) as List)
        if (j is Map<String, dynamic>) ServerConfig.fromJson(j),
    ];
  }

  Future<void> setServers(List<ServerConfig> list) => _prefs.setString(
    _serversKey,
    jsonEncode([for (final c in list) c.toJson()]),
  );

  /// Adds c, or puts it in place of the server with its ID.
  Future<void> putServer(ServerConfig c) {
    final list = servers;
    final i = list.indexWhere((s) => s.id == c.id);
    if (i < 0) {
      list.add(c);
    } else {
      list[i] = c;
    }
    return setServers(list);
  }

  /// Forgets the server with id, and its device.
  Future<void> removeServer(String id) async {
    await setServers([
      for (final s in servers)
        if (s.id != id) s,
    ]);
    await setPushDevice(id, null);
    await setPushOwed(id, null);
  }

  Map<String, String> get _hostKeys {
    final s = _prefs.getString(_hostKeysKey);
    if (s == null) return {};
    return (jsonDecode(s) as Map<String, dynamic>).cast<String, String>();
  }

  /// The host key remembered for address, from the first connection.
  HostKey? hostKey(String address) {
    final s = _hostKeys[address];
    if (s == null) return null;
    final (type, fp) = switch (s.split(' ')) {
      [final t, final f] => (t, f),
      _ => ('', s),
    };
    return HostKey(type, fp);
  }

  Future<void> setHostKey(String address, HostKey? key) {
    final keys = _hostKeys;
    if (key == null) {
      keys.remove(address);
    } else {
      keys[address] = key.toString();
    }
    return _prefs.setString(_hostKeysKey, jsonEncode(keys));
  }

  Map<String, String> get _devices {
    final s = _prefs.getString(_devicesKey);
    if (s == null) return {};
    return (jsonDecode(s) as Map<String, dynamic>).cast<String, String>();
  }

  /// The ID the connector of the server with [server]'s ID gave this
  /// device for its notifications.
  String? pushDevice(String server) => _devices[server];

  Future<void> setPushDevice(String server, String? device) {
    final all = _devices;
    if (device == null) {
      all.remove(server);
    } else {
      all[server] = device;
    }
    return _prefs.setString(_devicesKey, jsonEncode(all));
  }

  /// Whether the user muted this device's notifications on every server,
  /// with the button on the home screen.
  bool get muted => _prefs.getBool(_mutedKey) ?? false;

  Future<void> setMuted(bool muted) => _prefs.setBool(_mutedKey, muted);

  Map<String, bool> get _owed {
    final s = _prefs.getString(_owedKey);
    if (s == null) return {};
    return (jsonDecode(s) as Map<String, dynamic>).cast<String, bool>();
  }

  /// Whether server's connector is still to be told to turn this device's
  /// notifications on or off, because it was not reached when the user
  /// muted or unmuted them; null when there is nothing to tell it.
  bool? pushOwed(String server) => _owed[server];

  Future<void> setPushOwed(String server, bool? on) {
    final all = _owed;
    if (on == null) {
      all.remove(server);
    } else {
      all[server] = on;
    }
    return _prefs.setString(_owedKey, jsonEncode(all));
  }

  /// The Firebase project of the user's own, if one is chosen; null for
  /// the one the app was built with. Android only.
  FirebaseProject? get firebaseProject => FirebaseProject.read(_prefs);

  Future<void> setFirebaseProject(FirebaseProject? p) =>
      FirebaseProject.write(_prefs, p);

  /// The name the connector shows for this device.
  String get deviceName =>
      _prefs.getString(_nameKey) ?? (Platform.isIOS ? 'iPhone' : 'Android');

  Future<void> setDeviceName(String name) => _prefs.setString(_nameKey, name);

  /// The app's SSH key, made the first time.
  Future<SshKey> sshKey() async {
    final stored = await _secure.read(key: _sshKey);
    if (stored != null) return SshKey.fromPrivate(base64Decode(stored));
    final key = SshKey.generate();
    await _secure.write(key: _sshKey, value: base64Encode(key.private));
    return key;
  }

  /// Forgets the SSH key; a new one is made when next asked for.
  Future<void> resetSshKey() => _secure.delete(key: _sshKey);

  /// How the app listens. Off until set.
  VoiceConfig get voice {
    final s = _prefs.getString(_voiceKey);
    if (s == null) return const VoiceConfig();
    try {
      return VoiceConfig.fromJson(jsonDecode(s) as Map<String, dynamic>);
    } on FormatException {
      return const VoiceConfig();
    }
  }

  Future<void> setVoice(VoiceConfig v) =>
      _prefs.setString(_voiceKey, jsonEncode(v.toJson()));

  /// The API key for a transcription provider, by its ID. It is kept in
  /// secure storage only, never in the preferences.
  Future<String?> voiceApiKey(String provider) =>
      _secure.read(key: _voiceApiKey(provider));

  Future<void> setVoiceApiKey(String provider, String? key) =>
      key == null || key.trim().isEmpty
      ? _secure.delete(key: _voiceApiKey(provider))
      : _secure.write(key: _voiceApiKey(provider), value: key.trim());
}

/// An Ed25519 key for SSH.
class SshKey {
  SshKey._(this.private, this.public);

  /// 64 bytes: the seed, then the public key.
  final Uint8List private;
  final Uint8List public;

  factory SshKey.generate() {
    final k = ed25519.SigningKey.generate();
    return SshKey._(
      Uint8List.fromList(k.asTypedList),
      Uint8List.fromList(k.verifyKey.asTypedList),
    );
  }

  factory SshKey.fromPrivate(Uint8List private) =>
      SshKey._(private, Uint8List.fromList(private.sublist(32)));

  static const comment = 'nerdr-mobile';

  OpenSSHEd25519KeyPair get pair =>
      OpenSSHEd25519KeyPair(public, private, comment);

  /// The line for authorized_keys.
  String get authorizedKey =>
      'ssh-ed25519 ${base64Encode(pair.toPublicKey().encode())} $comment';
}
