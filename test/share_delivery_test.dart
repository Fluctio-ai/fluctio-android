import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:fluctio_android/chat/chat_controller.dart';
import 'package:fluctio_android/chat/chat_engine.dart';
import 'package:fluctio_android/chat/models.dart';
import 'package:fluctio_android/l10n/app_localizations.dart';
import 'package:fluctio_android/pages/chat/chat_page.dart';
import 'package:fluctio_android/pages/share_target_page.dart';
import 'package:fluctio_android/share/share_receiver.dart';
import 'package:fluctio_android/theme/app_theme.dart';

/// One loaded agent, selected — ChatPage proceeds past its empty states.
class _OneAgent extends AgentsController {
  @override
  AgentsState build() => const AgentsState(
        agents: [AgentInfo(id: 'a1', name: 'Agent One')],
        selectedId: 'a1',
        loaded: true,
      );
}

/// Two settled sessions (a message keeps ChatDashboard out of the tree —
/// its diary provider parks a 5-minute cache timer that outlives the
/// test). [openSession] only flips the active key, so the picker's
/// deliver step keeps its production ordering without a network.
class _FakeStore extends ChatStoreController {
  @override
  ChatStore build() => const ChatStore(
        activeKey: 'a1|s1',
        chats: {
          'a1|s1': ChatUiState(entries: [UserEntry(key: 'u1', text: 'hi')]),
          'a1|s2': ChatUiState(entries: [UserEntry(key: 'u1', text: 'hi')]),
        },
      );

  @override
  Future<void> openSession(String agentId, String sessionId,
      {bool fresh = false}) async {
    state = ChatStore(activeKey: sessionKeyOf(agentId, sessionId), chats: state.chats);
  }

  /// The picker's "new chat" opens a known session so its composer can be
  /// asserted (the base implementation mints a random key with no row).
  @override
  Future<String> newChat() async {
    await openSession('a1', 's2');
    return 's2';
  }
}

class _FakeSessions extends SessionsController {
  @override
  AsyncValue<List<ChatSessionInfo>> build() => const AsyncValue.data([
        ChatSessionInfo(id: 's2', title: 'Shared target', preview: 'preview'),
      ]);
}

/// Seeds a share straight into provider state — no platform channel.
class _TestPendingShare extends PendingShareController {
  @override
  PendingShare? build() => null;

  void seed(PendingShare share) => state = share;
}

const _linkShare = PendingShare(text: 'https://example.com/page');
const _fileShare = PendingShare(
  text: 'https://example.com/page',
  files: [
    PendingAttachment(name: 'note.pdf', url: 'data:application/pdf;base64,AA=='),
  ],
);

/// Pumps ChatPage under the same route shapes the app's ShellRoute
/// exposes, with no network behind the store.
Future<(ProviderContainer, GoRouter)> _pumpChat(WidgetTester tester,
    {String initial = '/'}) async {
  final router = GoRouter(
    initialLocation: initial,
    routes: [
      GoRoute(path: '/', builder: (_, _) => const ChatPage()),
      GoRoute(
        path: '/c/:sid',
        builder: (_, state) => ChatPage(openSid: state.pathParameters['sid'] ?? ''),
      ),
      GoRoute(path: '/share-target', builder: (_, _) => const ShareTargetPage()),
    ],
  );
  addTearDown(router.dispose);
  final container = ProviderContainer(overrides: [
    agentsProvider.overrideWith(_OneAgent.new),
    chatStoreProvider.overrideWith(_FakeStore.new),
    sessionsProvider.overrideWith(_FakeSessions.new),
    pendingShareProvider.overrideWith(_TestPendingShare.new),
  ]);
  addTearDown(container.dispose);
  await tester.pumpWidget(UncontrolledProviderScope(
    container: container,
    child: MaterialApp.router(
      theme: AppTheme.light(),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      routerConfig: router,
    ),
  ));
  await tester.pump();
  return (container, router);
}

/// Arrival → picker on top of the chat, same as the root state listener.
Future<void> _openPicker(WidgetTester tester, ProviderContainer container,
    GoRouter router, PendingShare share) async {
  final pending = container.read(pendingShareProvider.notifier) as _TestPendingShare;
  pending.seed(share);
  await tester.pump();
  router.push('/share-target');
  await tester.pumpAndSettle();
}

void _expectAbsorbed(WidgetTester tester, ProviderContainer container,
    {required bool withFile}) {
  expect(container.read(pendingShareProvider), isNull);
  if (withFile) expect(find.text('note.pdf'), findsOneWidget);
  final field = tester.widget<TextField>(find.byType(TextField));
  expect(field.controller!.text, contains('https://example.com/page'));
}

void main() {
  testWidgets('picker delivery to a session lands on the freshly built chat page',
      (tester) async {
    final (container, router) = await _pumpChat(tester);
    await _openPicker(tester, container, router, _fileShare);

    // Files leave chat as the only destination, so the session list is
    // already expanded; tapping the row is the picker's "next step".
    await tester.tap(find.text('Shared target'));
    await tester.pumpAndSettle();

    _expectAbsorbed(tester, container, withFile: true);
  });

  testWidgets('picker delivery between sessions survives the reused /c/:sid page',
      (tester) async {
    final (container, router) = await _pumpChat(tester, initial: '/c/s1');
    await _openPicker(tester, container, router, _fileShare);

    await tester.tap(find.text('Shared target'));
    await tester.pumpAndSettle();

    _expectAbsorbed(tester, container, withFile: true);
  });

  testWidgets('picker delivery to a new chat survives its go(/) pop',
      (tester) async {
    final (container, router) = await _pumpChat(tester);
    await _openPicker(tester, container, router, _linkShare);

    // A link offers several destinations — choose chat, then new chat.
    await tester.tap(find.text('Send to chat'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('New chat'));
    await tester.pumpAndSettle();

    _expectAbsorbed(tester, container, withFile: false);
  });

  testWidgets('paperclip offers all files, photos and the camera', (tester) async {
    await _pumpChat(tester);
    await tester.tap(find.byIcon(LucideIcons.paperclip));
    await tester.pumpAndSettle();

    final l = AppLocalizations.of(tester.element(find.byType(ChatPage)))!;
    expect(find.text(l.chatAttachFiles), findsOneWidget);
    expect(find.text(l.chatAttachImages), findsOneWidget);
    expect(find.text(l.chatAttachCamera), findsOneWidget);
  });
}
