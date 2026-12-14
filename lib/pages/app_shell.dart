import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../l10n/app_localizations.dart';
import '../notify/notify_service_controller.dart';
import '../theme/tokens.dart';
import '../util/app_toast.dart';
import '../ui/breakpoints.dart';
import '../ui/shell_back.dart';
import '../ui/shell_drawer.dart';
import 'app_drawer.dart';

/// True while the exit-confirm toast is up (2s window via
/// [_lastBackAt]): the next back press is the confirming one.
///
/// Back ladder (user feedback 2026-12-02, revised same day): at the
/// bottom route with the drawer CLOSED, back reveals the drawer — the
/// last stop before exit. With the drawer OPEN (however it was
/// opened), back goes straight to the exit path: service mode hides to
/// background, otherwise the confirm toast; the press inside the
/// window exits. Back NEVER closes the drawer — that ping-ponged
/// drawer↔page forever with no way out (closing is a gesture/tap job).
enum _BackStage { idle, toast }

/// Adaptive navigation shell (web app-shell.tsx parity): on wide layouts
/// every authenticated page renders next to the permanent left sidebar —
/// chat, the tools pages, wiki, research, settings all keep the same
/// navigation surface, like the web PC layout. On phones the shell hosts
/// the side-by-side drawer: the drawer docks left at 85% width (one
/// surface with the page, no scrim — Doubao parity, user request
/// 2026-12-02) and survives navigation here, so its scroll position
/// outlives page switches.
///
/// Mounted ONCE around the route tree (ShellRoute) so state — sidebar,
/// drawer, scroll positions — survives navigation.
///
/// Also owns the double-back-to-exit ladder: with a ShellRoute, a back
/// press at the inner navigator's bottom routes to the ROOT navigator
/// (go_router's _findCurrentNavigator falls back when the shell can't
/// pop), so a PopScope on any page inside the shell is never consulted —
/// the guard must live HERE, under the root route.
class AppShell extends ConsumerStatefulWidget {
  const AppShell({super.key, required this.path, required this.child});

  /// The matched route location (ShellRoute hands over
  /// `state.matchedLocation`); bare paths render without the shell chrome.
  final String path;
  final Widget child;

  @override
  ConsumerState<AppShell> createState() => _AppShellState();
}

class _AppShellState extends ConsumerState<AppShell>
    with SingleTickerProviderStateMixin {
  /// Pages that never want the shell chrome — web BARE_PATHS parity.
  static const _barePaths = ['/setup'];

  /// Drawer dock width as a screen fraction — the gesture contract's
  /// 85% (2026-11-19). The page slides right by the same amount, so
  /// drawer and page edge sit flush as one surface.
  static const _drawerFraction = 0.85;

  static final _pageShift =
      Tween(begin: Offset.zero, end: const Offset(_drawerFraction, 0));

  /// The drawer rides just LEFT of the page: drawer + page form one
  /// fixed strip (user request 2026-12-02: drag the drawer and BOTH
  /// move together — never the page covering a fixed drawer). Closed,
  /// the strip sits -85% off-screen (drawer outside, page filling the
  /// view); open, it slid right by the same amount, exposing the
  /// page's LEFT edge.
  ///
  /// SlideTransition offsets are fractions of the CHILD's size — this
  /// layer wraps the full-bleed Align, so -0.85 (of screen W) moves
  /// the drawer exactly its own width. The page layer's +0.85 (of its
  /// own W) is the same distance — the seam must stay flush at every
  /// t, or the two layers tear apart mid-drag (user report 2026-12-02:
  /// black gap growing toward the left).
  static final _drawerSlideIn =
      Tween(begin: const Offset(-_drawerFraction, 0), end: Offset.zero);

  late final AnimationController _drawerCtrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 240),
    value: 0,
  );

  /// Foreground→background: stow the drawer at `inactive`, the last phase
  /// while frames still run, so the page is fully settled BEFORE the app
  /// hides. Stowing at `hidden` deferred the setState build to resume's
  /// first frame — the drawer→page flip on every return from background
  /// (user report 2026-12-14). Assigned in initState — a `late final` only
  /// touched in dispose() would never attach the listener.
  late final AppLifecycleListener _lifecycle;

  _BackStage _backStage = _BackStage.idle;
  DateTime? _lastBackAt;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onInactive: _stowDrawer);
    // Provider → controller. Must be idempotent: a drag settle writes
    // the target state back while the controller is already animating
    // toward it — re-issuing animateTo from the current value is safe,
    // but a value-equal idle no-op must not restart anything.
    ref.listenManual(shellDrawerProvider, (_, open) {
      _animateDrawerTo(open ? 1.0 : 0.0);
    });
    // Prime the notify-service flag NOW, not on the back ladder's first
    // read: the provider builds lazily with the not-yet-loaded default
    // (false), so the first drawer-open back press in service mode took
    // the exit branch and flashed the exit toast (user report
    // 2026-12-14). keepAlive keeps it hydrated process-long.
    ref.read(notifyServiceModeProvider);
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _drawerCtrl.dispose();
    super.dispose();
  }

  void _animateDrawerTo(double target) {
    if (!_drawerCtrl.isAnimating && _drawerCtrl.value == target) return;
    _drawerCtrl.animateTo(target,
        duration: _drawerCtrl.duration, curve: AppMotion.entranceCurve);
  }

  /// Snap the controller closed with NO animation (idle at t=0). Shared
  /// by the hide stow and the wide-flip reset — both want the same snap
  /// core; only the provider write timing differs between the two.
  void _snapDrawerClosed() => _drawerCtrl
    ..stop()
    ..value = 0;

  /// Snap the drawer shut with NO animation, at `inactive` (not `hidden`):
  /// frames stop while hidden, so a hide-time setState would only build on
  /// the reopen's FIRST frame — the visible drawer→page flip the user
  /// reported. At inactive the frame still runs, so the snap settles now
  /// and resume finds the page already shown. No animation: a running
  /// animation could otherwise overwrite `value`; the provider close
  /// rides the same sync block and the listener's animate then no-ops
  /// (value == target).
  void _stowDrawer() {
    setState(() => _snapDrawerClosed());
    ref.read(shellDrawerProvider.notifier).close();
  }

  /// Every open/close path (button, back key, fling, drag settle)
  /// funnels here: writing the provider lets the listener drive the
  /// animation; when the state already matches (a drag settling back to
  /// where the provider already is) animate directly.
  void _setDrawer(bool open) {
    if (ref.read(shellDrawerProvider) == open) {
      _animateDrawerTo(open ? 1.0 : 0.0);
    } else {
      final controller = ref.read(shellDrawerProvider.notifier);
      open ? controller.open() : controller.close();
    }
  }

  // Drag-follow (arena GestureDetector): both the 36px edge strip and
  // the open drawer layer route here. The controller tracks the drag
  // 1:1; settle is decided by fling velocity, half-way as fallback.
  void _onDrawerDragUpdate(DragUpdateDetails d) {
    _drawerCtrl.stop();
    final span = MediaQuery.sizeOf(context).width * _drawerFraction;
    if (span <= 0) return;
    _drawerCtrl.value =
        (_drawerCtrl.value + (d.primaryDelta ?? 0) / span).clamp(0.0, 1.0);
  }

  void _onDrawerDragEnd(DragEndDetails d) {
    final v = d.primaryVelocity ?? 0;
    final target =
        v > 350 ? 1.0 : v < -350 ? 0.0 : (_drawerCtrl.value > 0.5 ? 1.0 : 0.0);
    _setDrawer(target > 0.5);
  }

  @override
  Widget build(BuildContext context) {
    // /setup (pre-login) exits directly — no transcript to protect.
    final guarded = !_barePaths.contains(widget.path);
    final wide = hasPermanentSidebar(context);
    // Wide flip reset: the Stack drawer layer is unmounted there; drop
    // any live open state so returning to phone layout doesn't find the
    // drawer stuck open. The provider write goes post-frame (dropped
    // mid-build otherwise).
    if (wide && (_drawerCtrl.value != 0 || ref.watch(shellDrawerProvider))) {
      _snapDrawerClosed();
      WidgetsBinding.instance.addPostFrameCallback(
          (_) => ref.read(shellDrawerProvider.notifier).close());
    }
    Widget body() {
      if (_barePaths.contains(widget.path)) return widget.child;
      if (wide) {
        // Wide layout: the permanent left sidebar (web app-shell
        // parity). The Material wraps the sidebar: child pages bring
        // their own Scaffold, the drawer content (ListTile/InkWell)
        // needs one above it.
        final theme = Theme.of(context);
        return Material(
          color: theme.scaffoldBackgroundColor,
          child: Row(
            children: [
              const SizedBox(width: 300, child: AppDrawer()),
              VerticalDivider(
                  width: 1, thickness: 1, color: theme.colorScheme.outlineVariant),
              Expanded(child: widget.child),
            ],
          ),
        );
      }
      return _phoneShell(context);
    }

    if (!guarded) return body();
    // Back-press ladder on the shell's bottom route. Pages with a pop
    // in the inner navigator (or an open drawer, via the page-layer
    // PopScope in _phoneShell) consume back first — this only sees the
    // bare bottom, from ANY page at its stack root, not just chat.
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        final now = DateTime.now();
        final withinWindow = _lastBackAt != null &&
            now.difference(_lastBackAt!) < const Duration(seconds: 2);
        final confirming =
            _backStage == _BackStage.toast && withinWindow;
        if (ref.read(shellDrawerProvider) || confirming) {
          if (ref.read(notifyServiceModeProvider)) {
            // Service mode keeps the process alive anyway — hiding
            // instead of finishing makes reopening instant.
            ref.read(notifyServiceControllerProvider).moveTaskToBack();
            return;
          }
          if (confirming) {
            SystemNavigator.pop();
            return;
          }
          _backStage = _BackStage.toast;
          _lastBackAt = now;
          AppToast.show(AppLocalizations.of(context)!.exitAgain);
          return;
        }
        // A page with its own in-place back step (the diary's open day
        // returns to its month list) claims this press before the
        // drawer reveal.
        if (ref.read(shellBackControllerProvider).value?.call() ?? false) {
          return;
        }
        // Drawer closed: back reveals it — the last stop before exit,
        // a chance to jump anywhere instead of leaving.
        _setDrawer(true);
        _backStage = _BackStage.idle;
        _lastBackAt = now;
      },
      child: body(),
    );
  }

  /// Phone layout: drawer + page form one strip (see [_drawerSlideIn]).
  /// Both layers slide the SAME screen distance as t goes 0 → 1 — the
  /// drawer tracks the finger, the page rides along, seam flush.
  Widget _phoneShell(BuildContext context) {
    final theme = Theme.of(context);
    final drawerWidth = MediaQuery.sizeOf(context).width * _drawerFraction;
    return AnimatedBuilder(
      animation: _drawerCtrl,
      builder: (context, _) {
        final t = _drawerCtrl.value;
        // Positioned children must sit directly under the Stack, so the
        // claim watch wraps the whole stack rather than the strip.
        return ValueListenableBuilder<bool Function()?>(
          valueListenable: ref.watch(shellBackControllerProvider),
          builder: (context, claim, _) => Stack(children: [
          // Drawer layer. Offstage + TickerMode keep the subtree cheap
          // while fully slid out, yet alive across navigation (scroll
          // position, expanded projects survive page switches).
          MediaQuery.removeViewInsets(
            context: context,
            removeBottom: true,
            child: Offstage(
              offstage: t == 0,
              child: TickerMode(
                enabled: t > 0,
                child: SlideTransition(
                  position: _drawerSlideIn.animate(_drawerCtrl),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: SizedBox(
                      width: drawerWidth,
                      // Same ground the old modal Drawer stood on (M3
                      // default surfaceContainerLow) + hairline seam at
                      // the strip's drawer/page joint.
                      child: Material(
                        color: theme.colorScheme.surfaceContainerLow,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                              border: Border(
                                  right: BorderSide(
                                      color: theme.colorScheme.outlineVariant))),
                          child: GestureDetector(
                            onHorizontalDragUpdate: _onDrawerDragUpdate,
                            onHorizontalDragEnd: _onDrawerDragEnd,
                            child: const AppDrawer(),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          // Page layer. The closing tap-catcher rides INSIDE (it
          // translates with the page): any visible page pixel closes,
          // and while open it doubles as the input block. The PopScope
          // only BLOCKS the inner navigator from popping a page under
          // an open drawer — the exit/back ladder is decided entirely
          // by the shell's own PopScope above (which the blocked pop
          // bubbles up to). Under a single navigator (tests) both
          // scopes share one route, so this one must stay action-free.
          SlideTransition(
            position: _pageShift.animate(_drawerCtrl),
            child: Stack(children: [
              PopScope(
                canPop: t == 0,
                child: widget.child,
              ),
              if (t > 0)
                Positioned.fill(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => _setDrawer(false),
                    // The exposed page strip is the natural handle: a
                    // left drag pushes the page back over the drawer
                    // (both move together — one surface, user request
                    // 2026-12-02).
                    onHorizontalDragUpdate: _onDrawerDragUpdate,
                    onHorizontalDragEnd: _onDrawerDragEnd,
                  ),
                ),
            ]),
          ),
          // 36px edge strip (gesture contract 2026-11-19): an
          // arena-based horizontal drag that wins against inner
          // scrollers when started at the very edge — translucent, so
          // taps and vertical scrolls pass through to the page. Fast
          // flings elsewhere keep working via DrawerFling. A page that
          // claims back for its own in-place step (diary's open day)
          // owns its horizontal gestures — the strip stays off there,
          // or an edge swipe would both switch dates and open the
          // drawer.
          if (claim == null)
            Positioned(
              left: 0,
              top: 0,
              bottom: 0,
              width: AppDrawer.edgeDragWidth,
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onHorizontalDragUpdate: _onDrawerDragUpdate,
                onHorizontalDragEnd: _onDrawerDragEnd,
                child: const SizedBox.expand(),
              ),
            ),
          ]),
        );
      },
    );
  }
}
