import 'package:material_ui/material_ui.dart';

import 'src/app.dart';
import 'src/config.dart';
import 'src/push.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final settings = await Settings.load();
  final push = Push(settings);
  await push.init();
  runApp(NerdrApp(settings: settings, push: push));
}
