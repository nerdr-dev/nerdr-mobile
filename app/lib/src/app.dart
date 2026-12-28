import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'config.dart';
import 'hub.dart';
import 'push.dart';
import 'session.dart';
import 'transport.dart';
import 'ui/home.dart';
import 'ui/publish.dart';
import 'ui/settings.dart';

/// What the screens share.
class AppScope extends InheritedWidget {
  const AppScope({
    super.key,
    required this.settings,
    required this.hub,
    required this.push,
    required super.child,
  });

  final Settings settings;

  /// The connections to every server.
  final Hub hub;
  final Push push;

  static AppScope of(BuildContext context) =>
      context.getInheritedWidgetOfExactType<AppScope>()!;

  @override
  bool updateShouldNotify(AppScope old) => false;
}

/// Opens the connection to server's connector.
Dialer sshDialer(Settings settings, ServerConfig server) => () async {
  return dialSsh(
    server,
    await settings.sshKey(),
    HostKeyPolicy(known: settings.hostKey(server.address)),
  );
};

class NerdrApp extends StatefulWidget {
  const NerdrApp({super.key, required this.settings, required this.push});

  final Settings settings;
  final Push push;

  @override
  State<NerdrApp> createState() => _NerdrAppState();
}

class _NerdrAppState extends State<NerdrApp> with WidgetsBindingObserver {
  late final Hub hub;
  final navigator = GlobalKey<NavigatorState>();
  final messenger = GlobalKey<ScaffoldMessengerState>();
  StreamSubscription<Notice>? _notices;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    hub = Hub(
      () => widget.settings.servers,
      (server) => sshDialer(widget.settings, server),
      onConnected: (s, c) => widget.push.register(s.id, c),
    );
    widget.push.onToken = () {
      for (final s in hub.sessions) {
        if (s.client case final c?) widget.push.register(s.id, c);
      }
    };
    _notices = hub.notices.listen((n) {
      // A tab that could not be made for want of the base branch on
      // GitHub: it is pushed from here. Only the connector's own machine
      // pushes.
      final f = hub.folders[n.place];
      final missing = f != null && f.machine == null
          ? unpushedBase(n.text)
          : null;
      messenger.currentState?.showSnackBar(
        SnackBar(
          content: Text(n.text),
          duration: Duration(
            seconds: missing != null
                ? 20
                : n.important
                ? 10
                : 4,
          ),
          persist: false,
          action: missing == null
              ? null
              : SnackBarAction(
                  label: 'Push',
                  onPressed: () {
                    final context = navigator.currentContext;
                    if (context != null) {
                      pushBase(context, n.place, missing.repo, missing.base);
                    }
                  },
                ),
        ),
      );
    });
    hub.start();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) hub.resume();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _notices?.cancel();
    hub.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AppScope(
      settings: widget.settings,
      hub: hub,
      push: widget.push,
      child: MaterialApp(
        title: 'nerdr',
        navigatorKey: navigator,
        scaffoldMessengerKey: messenger,
        theme: ThemeData(
          colorScheme: ColorScheme.fromSeed(seedColor: Colors.teal),
        ),
        darkTheme: ThemeData(
          colorScheme: ColorScheme.fromSeed(
            seedColor: Colors.teal,
            brightness: Brightness.dark,
          ),
        ),
        home: widget.settings.servers.isEmpty
            ? const ServerScreen(firstRun: true)
            : const HomeScreen(),
      ),
    );
  }
}
