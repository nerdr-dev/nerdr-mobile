import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/src/protocol/models.dart';

void main() {
  test('offers web servers, the tab\'s first, and not the agents\' own', () {
    final ports = ListeningPort.listFromJson([
      {
        'port': 5173,
        'process': 'node',
        'dir': '/w/fix-login/web',
        'http': true,
      },
      {'port': 3000, 'process': 'node', 'dir': '/w/other', 'http': true},
      {'port': 33713, 'process': 'claude', 'dir': '/w/fix-login', 'http': true},
      {
        'port': 5432,
        'process': 'postgres',
        'dir': '/w/fix-login',
        'http': false,
      },
      {
        'port': 8080,
        'process': 'python3',
        'dir': '/w/fix-login-2',
        'http': true,
      },
    ]);
    final p = previewPorts(ports, '/w/fix-login');
    expect([for (final x in p.here) x.port], [5173]);
    expect([for (final x in p.elsewhere) x.port], [3000, 8080]);
  });
}
