import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

import 'package:fluctio_android/api/api_client.dart';
import 'package:fluctio_android/auth/auth_controller.dart';
import 'package:fluctio_android/auth/auth_state.dart';
import 'package:fluctio_android/chat/chat_controller.dart';
import 'package:fluctio_android/chat/models.dart';
import 'package:fluctio_android/l10n/app_localizations.dart';
import 'package:fluctio_android/notify/notify_service_controller.dart';
import 'package:fluctio_android/router.dart';
import 'package:fluctio_android/ui/shell_drawer.dart';

/// Auth pre-resolved (loggedIn) so the router's boot gate lets routes
/// through (the harness pattern from widget_test.dart).
class _LoggedInAuth extends AuthController {
  @override
  AuthState build() => const AuthState.loggedIn(
      baseUrl: 'http://localhost:1', allowSelfSigned: false, sid: 'test');
}

/// Agents pre-resolved (one selected) so ChatPage renders past its
/// loading gates and the routed-session latch can act.
class _LoadedAgents extends AgentsController {
  @override
  AgentsState build() => const AgentsState(
      agents: [AgentInfo(id: 'agt1', name: 'A')],
      selectedId: 'agt1',
      loaded: true);
}

/// Minimal harness mounting just the real router — deliberately NOT
/// FluctioApp (its root-lifetime notification services hang settle).
class _RouterHarness extends ConsumerWidget {
  const _RouterHarness();

  @override
  Widget build(BuildContext context, WidgetRef ref) => MaterialApp.router(
        routerConfig: ref.watch(routerProvider),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
      );
}

/// Benign transport for the KB/dashboard side-probes ChatPage's dashboard
/// makes (kb stats, skills, sessions): every REST path answers 200
/// immediately. Never exercised for chat — the store below is stubbed.
class _BenignAdapter implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? requestStream,
      Future<void>? cancelFuture) async {
    return ResponseBody.fromBytes(utf8.encode('{"ok":true}'), 200, headers: {
      Headers.contentTypeHeader: ['application/json'],
    });
  }

  @override
  void close({bool force = false}) {}
}

/// The store under ChatPage, reduced to the surface the routed-session
/// latch touches: build() skips the real controller's SSE/engine
/// plumbing entirely (a real subscribe is what left pending timers in
/// this suite), and openSession just records — the latch's effect.
class _RecordingStore extends ChatStoreController {
  final opens = <(String, String)>[];

  @override
  ChatStore build() => const ChatStore();

  @override
  Future<void> openSession(String agentId, String sessionId, {bool fresh = false}) async {
    opens.add((agentId, sessionId));
    state = ChatStore(activeKey: sessionKeyOf(agentId, sessionId), chats: state.chats);
  }
}

/// Notification-tap routing: a tap payload go()es to `/c/<sid>` (or the
/// native 'open' push maps the web deep link) — the destination must
/// actually open, with the drawer collapsed, even when the app already
/// sits in some conversation or page.
void main() {
  SharedPreferencesAsyncPlatform.instance = InMemorySharedPreferencesAsync.empty();

  // Phone layout for every test below: the default 800x600 test surface
  // is tablet-class (shortestSide ≥ 600 && width ≥ 768) and mounts the
  // permanent sidebar, whose wide-flip reset force-closes the drawer —
  // that would vacate the drawer-collapse assertion.
  setUp(() {
    final view = TestWidgetsFlutterBinding.instance.platformDispatcher.views.first;
    view.physicalSize = const Size(400, 800);
    view.devicePixelRatio = 1.0;
  });
  tearDown(() {
    final view = TestWidgetsFlutterBinding.instance.platformDispatcher.views.first;
    view.reset();
  });

  testWidgets(
      'chat → chat tap: routing to another session switches it (reused element)',
      (tester) async {
    final container = ProviderContainer(overrides: [
      authControllerProvider.overrideWith(_LoggedInAuth.new),
      agentsProvider.overrideWith(_LoadedAgents.new),
      apiClientProvider.overrideWithValue(Dio(BaseOptions(baseUrl: 'http://localhost:1'))
        ..httpClientAdapter = _BenignAdapter()),
      chatStoreProvider.overrideWith(_RecordingStore.new),
    ]);
    await tester.pumpWidget(UncontrolledProviderScope(
        container: container, child: const _RouterHarness()));
    await tester.pumpAndSettle();

    _RecordingStore store() => container.read(chatStoreProvider.notifier) as _RecordingStore;

    // A notification tap routes to /c/s-a (payload go(), fresh page):
    // the routed session must open.
    container.read(routerProvider).go('/c/s-a');
    await tester.pump();
    await tester.pump();
    expect(store().opens.last, ('agt1', 's-a'),
        reason: 'route to /c/s-a must open that session');

    // The bug: the user sits in s-a and taps a notification for s-b —
    // go_router keys the page by the route PATTERN (/c/:sid), so the
    // ChatPage element (and its State, with its one-shot routed-session
    // latch) is reused and the tapped session never opened.
    container.read(routerProvider).go('/c/s-b');
    await tester.pump();
    await tester.pump();
    expect(store().opens.last, ('agt1', 's-b'),
        reason: 'notification tap while in a conversation must switch to '
            'the tapped conversation');

    await tester.pumpWidget(const SizedBox());
    container.dispose();
  });

  testWidgets(
      'native tap push (open) maps the deep link, collapses the drawer, routes',
      (tester) async {
    final container = ProviderContainer(overrides: [
      authControllerProvider.overrideWith(_LoggedInAuth.new),
      agentsProvider.overrideWith(_LoadedAgents.new),
      apiClientProvider.overrideWithValue(Dio(BaseOptions(baseUrl: 'http://localhost:1'))
        ..httpClientAdapter = _BenignAdapter()),
      chatStoreProvider.overrideWith(_RecordingStore.new),
    ]);
    await tester.pumpWidget(UncontrolledProviderScope(
        container: container, child: const _RouterHarness()));
    await tester.pumpAndSettle();

    // Registers the fluctio/notify handler; the cold-start pending-route
    // pull finds nothing (channel absent → inert).
    container.read(notifyServiceControllerProvider);
    // Backgrounded with the drawer up: the tap must not land behind it.
    container.read(shellDrawerProvider.notifier).open();

    // The warm path MainActivity pushes: native 'open' + raw web deep link.
    final codec = const MethodChannel('fluctio/notify').codec;
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      'fluctio/notify',
      codec.encodeMethodCall(const MethodCall('open', '/agents/a1/chat/s9')),
      (_) {},
    );
    await tester.pump();

    expect(container.read(shellDrawerProvider), isFalse,
        reason: 'notification navigation must collapse the drawer');
    expect(container.read(routerProvider).state.matchedLocation, '/c/s9',
        reason: 'the web deep link maps to the app chat route');

    await tester.pumpWidget(const SizedBox());
    container.dispose();
  });
}
