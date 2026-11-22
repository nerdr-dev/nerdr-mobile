import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'config.dart';
import 'push.dart';
import 'session.dart';
import 'transport.dart';
import 'ui/home.dart';
import 'ui/settings.dart';

/// What the screens share.
class AppScope extends InheritedWidget {
  const AppScope({
    super.key,
    required this.settings,
    required this.session,
    required this.push,
    required super.child,
  });

  final Settings settings;
  final Session session;
  final Push push;

  static AppScope of(BuildContext context) =>
      context.getInheritedWidgetOfExactType<AppScope>()!;

  @override
  bool updateShouldNotify(AppScope old) => false;
}

/// Opens the connection to the connector as the settings say.
Dialer sshDialer(Settings settings) => () async {
  final server = settings.server;
  if (server == null) throw StateError('No server is set up.');
  return dialSsh(
    server,
    await settings.sshKey(),
    HostKeyPolicy(
      known: settings.hostKey(server.address),
      remember: (k) => settings.setHostKey(server.address, k),
    ),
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
  late final Session session;
  final navigator = GlobalKey<NavigatorState>();
  final messenger = GlobalKey<ScaffoldMessengerState>();
  StreamSubscription<Notice>? _notices;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    session = Session(
      sshDialer(widget.settings),
      onConnected: widget.push.register,
    );
    widget.push.onToken = () {
      if (session.client case final c?) widget.push.register(c);
    };
    _notices = session.notices.listen((n) {
      messenger.currentState?.showSnackBar(
        SnackBar(
          content: Text(n.text),
          duration: Duration(seconds: n.important ? 10 : 4),
        ),
      );
    });
    if (widget.settings.server != null) session.start();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) session.resume();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _notices?.cancel();
    session.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AppScope(
      settings: widget.settings,
      session: session,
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
        home: widget.settings.server == null
            ? const SettingsScreen(firstRun: true)
            : const HomeScreen(),
      ),
    );
  }
}
