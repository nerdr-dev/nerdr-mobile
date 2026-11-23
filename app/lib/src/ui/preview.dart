import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../app.dart';
import '../forward.dart';
import '../protocol/models.dart';
import 'common.dart';

/// Picks a server on the machine to preview, those of tab first, and
/// opens it.
Future<void> pickPreview(BuildContext context, String place, NerdrTab tab) =>
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _PortPicker(place: place, tab: tab, outer: context),
    );

class _PortPicker extends StatefulWidget {
  const _PortPicker({
    required this.place,
    required this.tab,
    required this.outer,
  });

  final String place;
  final NerdrTab tab;
  final BuildContext outer;

  @override
  State<_PortPicker> createState() => _PortPickerState();
}

class _PortPickerState extends State<_PortPicker> {
  List<ListeningPort>? ports;
  String? error;
  final manual = TextEditingController();

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    manual.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => error = null);
    try {
      final res = await AppScope.of(context).hub.request(widget.place, 'ports');
      if (mounted) setState(() => ports = ListeningPort.listFromJson(res));
    } catch (e) {
      if (!mounted) return;
      final s = '$e';
      setState(
        () => error = s.contains('no op')
            ? 'The connector on the machine is too old to list its servers: '
                  'update nerdr-mobile there. A port can still be given below.'
            : s,
      );
    }
  }

  void _open(int port, {String host = '127.0.0.1', String title = ''}) {
    Navigator.of(context).pop();
    Navigator.of(widget.outer).push(
      MaterialPageRoute<void>(
        builder: (_) => PreviewScreen(
          place: widget.place,
          host: host,
          port: port,
          title: title.isEmpty ? '${widget.tab.name}  :$port' : title,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final found = ports == null ? null : previewPorts(ports!, widget.tab.dir);
    Widget tile(ListeningPort p) => ListTile(
      leading: const Icon(Icons.public),
      title: Text(':${p.port}  ${p.process}'),
      subtitle: Text(
        [
          if (p.dir.isNotEmpty) p.dir,
          if (p.command.isNotEmpty) p.command,
        ].join('\n'),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      onTap: () =>
          _open(p.port, host: p.host, title: '${widget.tab.name}  :${p.port}'),
    );
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.75,
          ),
          child: ListView(
            shrinkWrap: true,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 8, 8),
                child: Row(
                  children: [
                    Expanded(child: Text('Preview', style: text.titleMedium)),
                    IconButton(
                      icon: const Icon(Icons.refresh),
                      tooltip: 'Look again',
                      onPressed: _load,
                    ),
                  ],
                ),
              ),
              if (error != null)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Text(error!),
                )
              else if (found == null)
                const LinearProgressIndicator()
              else ...[
                if (found.here.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 16),
                    child: Text(
                      'No web server runs in this tab\'s worktree. Start '
                      'one, as npm run dev, in a terminal of the tab.',
                    ),
                  ),
                for (final p in found.here) tile(p),
                if (found.elsewhere.isNotEmpty)
                  ExpansionTile(
                    title: Text('Elsewhere (${found.elsewhere.length})'),
                    children: [for (final p in found.elsewhere) tile(p)],
                  ),
              ],
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                child: Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: manual,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(
                          labelText: 'Another port',
                          hintText: '5173',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                        onSubmitted: (_) => _manual(),
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton(onPressed: _manual, child: const Text('Open')),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _manual() {
    final p = int.tryParse(manual.text.trim());
    if (p == null || p <= 0 || p > 65535) {
      showError(context, 'Give a port, as 5173.');
      return;
    }
    // localhost on the machine: sshd tries IPv4 and IPv6 both.
    _open(p, host: 'localhost');
  }
}

/// A web server on the machine, shown through the SSH connection: the
/// phone's loopback forwarded to it, and a WebView on that.
class PreviewScreen extends StatefulWidget {
  const PreviewScreen({
    super.key,
    required this.place,
    required this.host,
    required this.port,
    required this.title,
  });

  /// The folder whose server's connection the port is reached over.
  final String place;

  final String host;
  final int port;
  final String title;

  @override
  State<PreviewScreen> createState() => _PreviewScreenState();
}

class _PreviewScreenState extends State<PreviewScreen> {
  LocalForward? forward;
  WebViewController? web;
  StreamSubscription<Object>? _errors;
  String? error;
  var progress = 0;

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    final session = AppScope.of(context).hub;
    setState(() => error = null);
    LocalForward? f;
    try {
      f = await LocalForward.start(
        () => session.forward(widget.place, widget.host, widget.port),
      );
      if (!mounted) {
        await f.close();
        return;
      }
      // Before the first request: a broadcast stream keeps nothing for
      // a listener that comes later.
      await _errors?.cancel();
      _errors = f.errors.stream.listen((e) {
        if (mounted) setState(() => error = '$e');
      });
      final c = WebViewController();
      await c.setJavaScriptMode(JavaScriptMode.unrestricted);
      await c.setNavigationDelegate(
        NavigationDelegate(
          onProgress: (p) {
            if (mounted) setState(() => progress = p);
          },
          onPageStarted: (_) {
            if (mounted) setState(() => error = null);
          },
          onWebResourceError: (e) {
            if (mounted && e.isForMainFrame != false) {
              setState(() => error = e.description);
            }
          },
        ),
      );
      // Kept before the page loads, so that its errors keep what they
      // say, and closing the screen closes the forward.
      setState(() {
        forward = f;
        web = c;
      });
      await c.loadRequest(f.url);
    } catch (e) {
      // Nothing kept that was made: Again starts afresh.
      await _errors?.cancel();
      _errors = null;
      if (forward == f) forward = null;
      web = null;
      await f?.close();
      if (mounted) setState(() => error = '$e');
    }
  }

  /// Again: the page reloaded, or all of it begun anew if it never came.
  void _again() {
    setState(() => error = null);
    final w = web;
    if (w != null) {
      w.reload();
    } else {
      _start();
    }
  }

  @override
  void dispose() {
    _errors?.cancel();
    forward?.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final w = web;
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.title, overflow: TextOverflow.ellipsis),
        actions: [
          IconButton(
            icon: const Icon(Icons.arrow_back_ios_new),
            tooltip: 'Back in the page',
            onPressed: w == null
                ? null
                : () async {
                    if (await w.canGoBack()) await w.goBack();
                  },
          ),
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: 'Reload',
            onPressed: w?.reload,
          ),
        ],
        bottom: progress > 0 && progress < 100
            ? PreferredSize(
                preferredSize: const Size.fromHeight(2),
                child: LinearProgressIndicator(value: progress / 100),
              )
            : null,
      ),
      body: Column(
        children: [
          if (error != null)
            MaterialBanner(
              content: Text(error!),
              actions: [
                TextButton(onPressed: _again, child: const Text('Again')),
              ],
            ),
          Expanded(
            child: w != null
                ? WebViewWidget(controller: w)
                : error == null
                ? const Center(child: CircularProgressIndicator())
                : const SizedBox.shrink(),
          ),
        ],
      ),
    );
  }
}
