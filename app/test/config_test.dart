import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/src/config.dart';

ServerConfig _config(String command, {String via = ''}) =>
    ServerConfig(host: 'box', user: 'me', command: command, via: via);

/// Runs what [ServerConfig.remote] gives as SSH would: through a login
/// shell, here sh, with HOME and PATH as given.
Future<ProcessResult> _run(
  String command,
  String home,
  String path, {
  String via = '',
}) => Process.run(
  '/bin/sh',
  ['-c', _config(command, via: via).remote],
  environment: {'HOME': home, 'PATH': path},
  includeParentEnvironment: false,
);

void main() {
  test('leaves a full path or another command as it is', () {
    expect(
      _config('/opt/x/nerdr-mobile serve').remote,
      '/opt/x/nerdr-mobile serve',
    );
    expect(
      _config('env FOO=1 nerdr-mobile serve').remote,
      'env FOO=1 nerdr-mobile serve',
    );
  });

  test('puts --servers after serve, where flags go', () {
    expect(
      _config('/opt/x/nerdr-mobile serve ~/a', via: '~/develop').remote,
      "/opt/x/nerdr-mobile serve --servers '~/develop' ~/a",
    );
    expect(
      _config('my-wrapper', via: '/srv/it\'s').remote,
      "my-wrapper --servers '/srv/it'\\''s'",
    );
    expect(
      _config('/x/nerdr-mobile serve', via: ' ').remote,
      '/x/nerdr-mobile serve',
    );
  });

  group('finds nerdr-mobile', () {
    late Directory home;
    setUp(() => home = Directory.systemTemp.createTempSync('home'));
    tearDown(() => home.deleteSync(recursive: true));

    void install(String dir) {
      Directory('${home.path}/$dir').createSync(recursive: true);
      final f = File('${home.path}/$dir/nerdr-mobile')
        ..writeAsStringSync('#!/bin/sh\necho "$dir: \$*"\n');
      Process.runSync('chmod', ['+x', f.path]);
    }

    test('in a folder SSH has not in PATH, with its arguments', () async {
      install('go/bin');
      final r = await _run(
        'nerdr-mobile serve ~/develop',
        home.path,
        '/usr/bin:/bin',
      );
      expect(r.exitCode, 0, reason: '${r.stderr}');
      expect(r.stdout, 'go/bin: serve ${home.path}/develop\n');
    });

    test('with --servers, the folder as the connector expands it', () async {
      install('go/bin');
      final r = await _run(
        'nerdr-mobile serve ~/develop',
        home.path,
        '/usr/bin:/bin',
        via: "~/my nerdr's",
      );
      expect(r.exitCode, 0, reason: '${r.stderr}');
      expect(
        r.stdout,
        "go/bin: serve --servers ~/my nerdr's ${home.path}/develop\n",
      );
    });

    test('in PATH first', () async {
      install('.local/bin');
      install('elsewhere');
      final r = await _run(
        'nerdr-mobile serve',
        home.path,
        '${home.path}/elsewhere:/usr/bin:/bin',
      );
      expect(r.stdout, 'elsewhere: serve\n');
    });

    test('and says so when it is nowhere', () async {
      final r = await _run('nerdr-mobile serve', home.path, '/usr/bin:/bin');
      expect(r.exitCode, 127);
      expect(r.stderr, contains('nerdr-mobile was not found'));
      expect(r.stderr, contains('${home.path}/.local/bin'));
    });
  }, skip: Platform.isWindows);
}
