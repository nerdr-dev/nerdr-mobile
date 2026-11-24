import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../app.dart';
import '../firebase_project.dart';
import 'common.dart';

/// Which Firebase project the app's notifications come through: the one
/// it was built with, or one of the user's own, from its
/// google-services.json, for a relay of their own. Android only.
class FirebaseProjectSection extends StatefulWidget {
  const FirebaseProjectSection({super.key});

  @override
  State<FirebaseProjectSection> createState() => _FirebaseProjectSectionState();
}

class _FirebaseProjectSectionState extends State<FirebaseProjectSection> {
  Future<void> _choose(FirebaseProject? p) async {
    await AppScope.of(context).settings.setFirebaseProject(p);
    if (mounted) setState(() {});
  }

  /// Takes the project from text, a google-services.json, or says why not.
  Future<void> _take(String text) async {
    final FirebaseProject p;
    try {
      p = FirebaseProject.fromGoogleServices(text);
    } on FormatException catch (e) {
      showError(context, e.message);
      return;
    }
    await _choose(p);
  }

  Future<void> _pick() async {
    final PlatformFile? f;
    try {
      f = await FilePicker.pickFile();
    } catch (e) {
      if (mounted) showError(context, 'The file could not be had: $e');
      return;
    }
    if (f == null) return;
    final String text;
    try {
      text = utf8.decode(await f.readAsBytes());
    } catch (e) {
      if (mounted) showError(context, 'The file could not be read: $e');
      return;
    }
    if (mounted) await _take(text);
  }

  Future<void> _paste() async {
    final c = TextEditingController();
    final text = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Paste google-services.json'),
        content: TextField(
          controller: c,
          autofocus: true,
          maxLines: 10,
          autocorrect: false,
          style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
          decoration: const InputDecoration(border: OutlineInputBorder()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(c.text),
            child: const Text('Use it'),
          ),
        ],
      ),
    );
    c.dispose();
    if (text != null && text.trim().isNotEmpty && mounted) await _take(text);
  }

  @override
  Widget build(BuildContext context) {
    final scope = AppScope.of(context);
    final text = Theme.of(context).textTheme;
    final push = scope.push;
    final chosen = scope.settings.firebaseProject;
    final inUse = push.project;
    String name(FirebaseProject? p) =>
        p == null ? 'the app\'s own' : 'your own, ${p.projectId}';
    final now = !push.started
        ? 'None.'
        : inUse == null
        ? 'The app\'s own${push.projectId == null ? '' : ', ${push.projectId}'}.'
        : 'Your own, ${inUse.projectId}.';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Firebase project', style: text.titleSmall),
        const SizedBox(height: 4),
        const Text(
          'Notifications come through Firebase, from a relay that holds the '
          'key of the project the app uses. To run a relay of your own, make '
          'a Firebase project with an Android app named $androidPackage, and '
          'import its google-services.json here. The relay and '
          'nerdr-mobile watch are in the README.',
        ),
        const SizedBox(height: 8),
        Text('In use: $now'),
        if (chosen != inUse)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              'Chosen: ${name(chosen)}. Close the app fully and open it '
              'again to use it: Firebase cannot change project while the app '
              'runs. The app then registers its new token with each server '
              'when it connects.',
              style: TextStyle(color: Theme.of(context).colorScheme.primary),
            ),
          ),
        Wrap(
          spacing: 8,
          children: [
            TextButton(
              onPressed: _pick,
              child: const Text('Import google-services.json…'),
            ),
            TextButton(onPressed: _paste, child: const Text('Paste it…')),
            if (chosen != null)
              TextButton(
                onPressed: () => _choose(null),
                child: const Text('Use the app\'s own'),
              ),
          ],
        ),
      ],
    );
  }
}
