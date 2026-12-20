import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:fluctio_android/chat/chat_controller.dart';
import 'package:fluctio_android/chat/chat_engine.dart';
import 'package:fluctio_android/chat/models.dart';
import 'package:fluctio_android/files/agent_files.dart';
import 'package:fluctio_android/files/workspace_files.dart';
import 'package:fluctio_android/l10n/app_localizations.dart';
import 'package:fluctio_android/pages/app_shell.dart';
import 'package:fluctio_android/pages/chat/chat_page.dart';
import 'package:fluctio_android/theme/app_theme.dart';

/// The server's upstream retry tier (contract §4 `reconnecting`) on the
/// chat page: one quiet pill above the composer, the rate-limited wording
/// when `reason:"rate_limit"`, and the client-link banner untouched — it
/// owns the disconnect phase, not this.

/// Same agent fake as chat_resend_widget_test.
class _OneAgent extends AgentsController {
  @override
  AgentsState build() => const AgentsState(
        agents: [AgentInfo(id: 'a1', name: 'Agent One')],
        selectedId: 'a1',
        loaded: true,
      );
}

class _Store extends ChatStoreController {
  _Store(this.initial);
  final ChatUiState initial;

  @override
  ChatStore build() => ChatStore(activeKey: 'a1|s1', chats: {'a1|s1': initial});
}

void main() {
  Future<void> pumpChat(WidgetTester tester, ChatUiState state) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        agentsProvider.overrideWith(_OneAgent.new),
        chatStoreProvider.overrideWith(() => _Store(state)),
        workspaceFilesProvider(('a1', 's1'))
            .overrideWith((ref) async => AgentFileListing(const [], const [])),
        chatRewindSupportedProvider.overrideWith((ref) async => false),
      ],
      child: MaterialApp(
        theme: AppTheme.light(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('zh'),
        home: const AppShell(path: '/', child: ChatPage()),
      ),
    ));
    // Bounded pumps, never pumpAndSettle: the no-hint streaming and
    // reconnecting states render _WorkingStrip, whose TypingDots loop
    // forever (chat_page.dart:948 picks the static _RetryPill only when
    // a statusHint exists). 400ms covers the 160ms entrance family.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
  }

  // A streaming last entry keeps the composer out of its waiting state —
  // but the pinned _WorkingStrip (TypingDots) still loops, hence the
  // bounded pumps in pumpChat.
  const live = [
    UserEntry(key: 'u1', text: 'q'),
    AssistantEntry(key: 'a1', text: 'partial', streaming: true),
  ];

  testWidgets('a rate-limited upstream retry shows the throttle wording', (tester) async {
    await pumpChat(
        tester,
        const ChatUiState(
          entries: live,
          phase: TurnPhase.streaming,
          statusHint: '3',
          statusReason: 'rate_limit',
        ));
    expect(find.text('模型被限流，正在自动重试（第 3 次）'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a connection-class retry shows the network wording', (tester) async {
    await pumpChat(
        tester,
        const ChatUiState(
          entries: live,
          phase: TurnPhase.streaming,
          statusHint: '2',
        ));
    expect(find.text('网络波动，正在重试（第 2 次）'), findsOneWidget);
  });

  testWidgets('no retry running, no pill', (tester) async {
    await pumpChat(
        tester,
        const ChatUiState(entries: live, phase: TurnPhase.streaming));
    expect(find.textContaining('正在重试'), findsNothing);
  });

  testWidgets('a client-link reconnect keeps the banner, not the pill', (tester) async {
    await pumpChat(
        tester,
        const ChatUiState(
          entries: live,
          phase: TurnPhase.reconnecting,
          statusHint: '3',
          statusReason: 'rate_limit',
        ));
    expect(find.text('重连中 · 3'), findsOneWidget);
    // No pill: the retry wording may still ride the AppBar subtitle and
    // the pinned working strip (chat_page.dart:760 workingLabel) — that
    // is product behavior — so key the absence on the pill's own chrome:
    // the timer icon only exists inside _RetryPill.
    expect(find.byIcon(LucideIcons.timer), findsNothing);
  });
}
