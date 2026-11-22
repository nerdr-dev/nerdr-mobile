import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:pinenacl/ed25519.dart' as ed25519;
import 'package:shared_preferences/shared_preferences.dart';

import 'voice/voice_config.dart';

/// Where the connector is, and how to start it.
class ServerConfig {
  const ServerConfig({
    required this.host,
    this.port = 22,
    required this.user,
    this.command = defaultCommand,
  });

  static const defaultCommand = 'nerdr-mobile serve';

  final String host;
  final int port;
  final String user;

  /// The command run over SSH. SSH runs it without the login shell's
  /// PATH, so it can be a full path.
  final String command;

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
    final words = command.trim().split(RegExp(r'\s+'));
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
    final rest = command.trim().substring('nerdr-mobile'.length);
    return "sh -c '$script' nerdr-mobile$rest";
  }

  /// How the host is named for its key: host, or host:port.
  String get address => port == 22 ? host : '$host:$port';

  Map<String, dynamic> toJson() => {
    'host': host,
    'port': port,
    'user': user,
    'command': command,
  };

  factory ServerConfig.fromJson(Map<String, dynamic> j) => ServerConfig(
    host: j['host'] as String? ?? '',
    port: (j['port'] as num?)?.toInt() ?? 22,
    user: j['user'] as String? ?? '',
    command: j['command'] as String? ?? defaultCommand,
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

/// What the app keeps: the server, its host key, the SSH key, the
/// device the connector notifies, and how it listens.
class Settings {
  Settings(this._prefs, this._secure);

  static Future<Settings> load() async => Settings(
    await SharedPreferences.getInstance(),
    const FlutterSecureStorage(),
  );

  final SharedPreferences _prefs;
  final FlutterSecureStorage _secure;

  static const _serverKey = 'server';
  static const _hostKeysKey = 'host_keys';
  static const _deviceKey = 'push_device';
  static const _nameKey = 'device_name';
  static const _sshKey = 'ssh_ed25519';
  static const _voiceKey = 'voice';
  static String _voiceApiKey(String provider) => 'voice_api_key_$provider';

  ServerConfig? get server {
    final s = _prefs.getString(_serverKey);
    if (s == null) return null;
    return ServerConfig.fromJson(jsonDecode(s) as Map<String, dynamic>);
  }

  Future<void> setServer(ServerConfig c) =>
      _prefs.setString(_serverKey, jsonEncode(c.toJson()));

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

  /// The ID the connector gave this device for its notifications.
  String? get pushDevice => _prefs.getString(_deviceKey);

  Future<void> setPushDevice(String? id) =>
      id == null ? _prefs.remove(_deviceKey) : _prefs.setString(_deviceKey, id);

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
