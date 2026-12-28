import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../api/api_client.dart';
import '../auth/auth_controller.dart';
import '../auth/session_cookie.dart';
import '../files/agent_files.dart';
import '../l10n/app_localizations.dart';
import '../pages/app_drawer.dart';
import '../ui/fling_detector.dart';
import '../util/app_toast.dart';
import 'local_web_server.dart';

/// Web-app routes the native app embeds in the fallback container — the
/// WebView-fallback contract in one place (a web-side rename breaks here,
/// visibly, instead of at four inline call sites).
abstract final class WebRoutes {
  static String wiki(String agentId) => '/agents/$agentId/wiki';
  static String noteEditor(String agentId) => '/agents/$agentId/knowledge/notes';
  static String diagnostics() => '/settings/diag';

  /// Workspace html preview — an /api file route the container proxies
  /// (the one non-web-page path the container legitimately loads).
  static String agentFile(String agentId, String path) =>
      '/api/agents/$agentId/files/${encodeWorkspacePath(path)}';

  static bool isAgentFile(String path) =>
      path.startsWith('/api/agents/') && path.contains('/files/');
}

/// Generic WebView fallback container (ticket 10): expensive web
/// features (whiteboards / graphs / diagnostics) load the web app
/// inside a WebView instead of a native rewrite. Auth is the session
/// cookie, injected via WebViewCookieManager before the first load —
/// the same mechanism the browser uses, so no token-in-URL exposure.
class WebContainerPage extends ConsumerStatefulWidget {
  const WebContainerPage({super.key, required this.title, required this.path, this.showTitle = true});

  final String title;

  /// ROOT-RELATIVE only (`/agents/…`, `/api/…`) — the container prepends
  /// the base URL itself, and the bundled-webui local server routes only
  /// `/api/*` to the gateway. An absolute URL becomes a bogus web route
  /// and SPA-falls-back to the new-chat page.
  final String path;

  /// False hides the app bar entirely — for web pages that carry their
  /// own title/back header, so the two never stack up.
  final bool showTitle;

  @override
  ConsumerState<WebContainerPage> createState() => _WebContainerPageState();
}

class _WebContainerPageState extends ConsumerState<WebContainerPage> {
  static const _printChannel = MethodChannel('fluctio/print');

  WebViewController? _controller;
  int _stackIndex = 0; // 0 = loading, 1 = content, 2 = error
  bool _local = false;
  bool _printing = false;
  // Resolved in build() — Theme.of is illegal in initState and flaky in
  // async callbacks; the injection callback reads this field.
  bool _dark = false;
  bool _themePreseeded = false;
  double _progress = 0;

  Future<void> _load() async {
    final auth = ref.read(authControllerProvider);
    final base = Uri.tryParse(auth.baseUrl);
    if (base == null) {
      setState(() => _stackIndex = 2);
      return;
    }
    // Route A (bundled webui): serve the next-export snapshot from
    // assets through the local loopback server — instant loads, no
    // self-signed TLS, /api proxied with the session cookie. Absent
    // snapshot falls back to the live site with cookie injection.
    var target = '${auth.baseUrl}${widget.path}';
    final cookieManager = WebViewCookieManager();
    if (await _hasBundledWebUi()) {
      LocalWebServer.instance.configure(ref.read(apiClientProvider), auth.sid);
      target = await LocalWebServer.instance.urlFor(widget.path);
      _local = true;
    } else {
      // Inject the session cookie for the gateway host (token spike result:
      // cookie injection — the web pages authenticate exactly like a
      // browser; URL params and localStorage are not needed).
      if (auth.sid != null && auth.sid!.isNotEmpty) {
        await cookieManager.setCookie(sessionWebViewCookie(auth.sid!, base));
      }
    }
    final controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(Colors.transparent)
      ..setNavigationDelegate(
        NavigationDelegate(
          // NOTE: no JS from onPageStarted — runJavaScript there races
          // the navigation and wedges the load (onPageFinished never
          // fired). Theme injection lives in onPageFinished.
          onProgress: (p) {
            // Progress fires dozens of times per load; only rebuild on
            // meaningful deltas.
            final v = p / 100.0;
            if (v - _progress >= 0.1 || v >= 1.0) setState(() => _progress = v);
            // One early localStorage write, racing the web app's mount:
            // its ThemeProvider defaults to dark and reads the key once
            // on mount — winning this race removes the dark flash (and
            // the corrective reload) for light-mode users. Best-effort;
            // the onPageFinished injection still settles it either way.
            if (!_themePreseeded && p > 0) {
              _themePreseeded = true;
              _controller?.runJavaScript(
                  "localStorage.setItem('fluctio-theme','${_dark ? 'dark' : 'light'}');");
            }
          },
          onPageFinished: (_) {
            setState(() => _stackIndex = 1);
            // Match the app's theme (ThemeMode.system): the web app
            // drives dark mode via a `.dark` class on <html>, not
            // prefers-color-scheme, so sync it here. Also hides the web
            // app's own sidebar (trigger + container) — the app already
            // owns navigation (drawer/tabs). Re-injected per navigation.
            // The web app's ThemeProvider (and the graph engine behind
            // it) reads localStorage['fluctio-theme'] ONCE on mount —
            // the class alone can't steer React-driven colors. Write
            // the app's mode into that key; when it changed, reload
            // once so the provider re-mounts with the right mode
            // (local loads are instant). Afterwards keep the class and
            // sidebar css in sync per navigation.
            final mode = _dark ? 'dark' : 'light';
            _controller?.runJavaScript('''
(function(){
  var mode = '$mode';
  if (localStorage.getItem('fluctio-theme') !== mode) {
    localStorage.setItem('fluctio-theme', mode);
    location.reload();
    return;
  }
  document.documentElement.classList.toggle('dark', mode === 'dark');
  var s=document.createElement('style');
  s.id='fluctio-hide-sidebar';
  s.textContent='[data-sidebar="trigger"]{display:none!important}'
    +'[data-slot="sidebar-container"]{display:none!important}'
    // The desktop sidebar is gap-spacer + fixed panel: hiding only the
    // panel leaves the w-(--sidebar-width) gap holding ~256px of blank
    // at the left edge (symptom: embedded editor not filling the width).
    +'[data-slot="sidebar-gap"]{display:none!important}'
    +'[data-slot="sidebar-inset"]{margin:0!important;min-width:0!important}';
  if(!document.getElementById('fluctio-hide-sidebar')) document.head.appendChild(s);
})();
''');
          },
          onWebResourceError: (e) {
            if (e.isForMainFrame == true && _stackIndex != 1) {
              setState(() => _stackIndex = 2);
            }
          },
        ),
      )
      ..loadRequest(Uri.parse(target));
    // NOTE: self-signed LAN servers are a documented limitation of the
    // WebView container (the platform view enforces its own certificate
    // checks; no hook to bypass without a custom trust manager).
    setState(() {
      _controller = controller;
      _stackIndex = 0;
    });
  }

  Future<void> _printHtml() async {
    final controller = _controller!;
    final l = AppLocalizations.of(context)!;
    final cookie = ref.read(authControllerProvider).sid ?? '';
    setState(() => _printing = true);
    AppToast.show(l.printPreparing);
    try {
      final url = await controller.currentUrl();
      if (url == null || url.isEmpty) {
        throw StateError('The current page has no URL');
      }
      await _printChannel.invokeMethod<void>('printHtml', {
        'url': url,
        'name': widget.title,
        'cookie': cookie,
      });
    } catch (_) {
      await AppToast.show(l.printFailed);
    } finally {
      if (mounted) setState(() => _printing = false);
    }
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<bool> _hasBundledWebUi() async {
    try {
      await rootBundle.load('assets/webui.zip');
      return true;
    } catch (_) {
      return false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    _dark = theme.brightness == Brightness.dark;
    // No app-bar back button: the embedded web pages carry their own
    // back affordance, so an automatic leading arrow doubled it up. The
    // system gesture/back key walks the web history first, then pops
    // the container.
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        final c = _controller;
        if (c != null && await c.canGoBack()) {
          await c.goBack();
        } else if (context.mounted) {
          Navigator.of(context).pop();
        }
      },
      child: Scaffold(
      appBar: widget.showTitle
          ? AppBar(
              leading: ShellDrawerButton.adaptive(context),
              title: Text(widget.title),
              actions: [
                if (WebRoutes.isAgentFile(widget.path))
                  IconButton(
                    tooltip: l.printFile,
                    onPressed: _printing || _controller == null
                        ? null
                        : _printHtml,
                    icon: const Icon(LucideIcons.printer, size: 20),
                  ),
              ],
            )
          : null,
      // Drawer: hosted by the AppShell on phones (side-by-side dock).
      // DrawerFling: the WebView's horizontal drags bubble scroll
      // notifications that would eat the edge drag — same fallback as
      // the list surfaces (the 36px strip alone is not enough).
      body: SafeArea(
        // No app bar (showTitle=false): the web page owns the top chrome,
        // so consume the system insets here — otherwise its header sits
        // under the status bar and the canvas under the gesture bar.
        top: !widget.showTitle,
        bottom: !widget.showTitle,
        left: !widget.showTitle,
        right: !widget.showTitle,
        child: DrawerFling(
          child: IndexedStack(
            index: _stackIndex,
            children: [
            // 0: loading — blank in local mode (assets answer in
            // milliseconds; a spinner flash is pure noise). Online keeps
            // the progress view.
            _local
                ? const SizedBox.expand()
                : Center(
                    child: SizedBox(
                      width: 180,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          LinearProgressIndicator(value: _progress == 0 ? null : _progress),
                          const SizedBox(height: 8),
                          Text(l.webLoading, style: theme.textTheme.bodySmall),
                        ],
                      ),
                    ),
                  ),
            // 1: content
            _controller == null
                ? const SizedBox.shrink()
                : WebViewWidget(controller: _controller!),
            // 2: error
            _ErrorView(
              onRetry: _load,
              onRelogin: () => ref.read(authControllerProvider.notifier).logout(),
            ),
          ],
          ),
        ),
      ),
      ),
    );
  }
}

class _ErrorView extends StatelessWidget {
  const _ErrorView({required this.onRetry, required this.onRelogin});

  final VoidCallback onRetry;
  final VoidCallback onRelogin;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(LucideIcons.wifiOff, size: 40, color: theme.colorScheme.outline),
          const SizedBox(height: 12),
          Text(l.webLoadFailed, style: theme.textTheme.bodyMedium),
          const SizedBox(height: 4),
          Text(l.webReloginHint,
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
              textAlign: TextAlign.center),
          const SizedBox(height: 16),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              OutlinedButton(onPressed: onRetry, child: Text(l.chatLoadAgents)),
              const SizedBox(width: 12),
              FilledButton(onPressed: onRelogin, child: Text(l.signOut)),
            ],
          ),
        ],
      ),
    );
  }
}

/// Push helper used by the five fallback entry points.
///
/// [path] is ROOT-RELATIVE only (`/agents/…`, `/api/…`) — never an
/// absolute URL: the container prepends the base URL itself, and with the
/// bundled webui the local server routes only `/api/*` to the gateway.
/// An absolute URL becomes a bogus web route and the SPA fallback renders
/// the new-chat page instead of the content.
void openWebContainer(BuildContext context, String title, String path) {
  Navigator.of(context).push(
    MaterialPageRoute<void>(
        builder: (_) => WebContainerPage(title: title, path: path)),
  );
}

/// Full-screen mermaid renderer: a tiny local HTML page loading mermaid
/// from CDN and rendering the given source; the cookie is irrelevant
/// here so a plain WebView suffices.
class MermaidViewerPage extends StatefulWidget {
  const MermaidViewerPage({super.key, required this.source});

  final String source;

  @override
  State<MermaidViewerPage> createState() => _MermaidViewerPageState();
}

class _MermaidViewerPageState extends State<MermaidViewerPage> {
  late final WebViewController _controller = WebViewController()
    ..setJavaScriptMode(JavaScriptMode.unrestricted)
    ..loadHtmlString(_html(widget.source), baseUrl: 'https://cdn.jsdelivr.net/');

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        iconTheme: const IconThemeData(color: Colors.black87),
      ),
      body: WebViewWidget(controller: _controller),
    );
  }

  String _html(String src) {
    final escaped = src
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;');
    return '''
<!DOCTYPE html>
<html>
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1.0">
<script src="https://cdn.jsdelivr.net/npm/mermaid@10/dist/mermaid.min.js"></script>
<style>
  body { margin: 0; padding: 12px; background: #fff; font-family: sans-serif; }
  .mermaid { display: flex; justify-content: center; }
</style>
</head>
<body>
<pre class="mermaid">$escaped</pre>
<script>
  mermaid.initialize({ startOnLoad: true, theme: 'default' });
</script>
</body>
</html>
''';
  }
}

void openMermaidViewer(BuildContext context, String source) {
  Navigator.of(context).push(
    MaterialPageRoute<void>(fullscreenDialog: true, builder: (_) => MermaidViewerPage(source: source)),
  );
}
