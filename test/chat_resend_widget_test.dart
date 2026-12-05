import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:fluctio_android/chat/chat_controller.dart';
import 'package:fluctio_android/chat/chat_engine.dart';
import 'package:fluctio_android/chat/models.dart';
import 'package:fluctio_android/chat/rewind.dart';
import 'package:fluctio_android/files/agent_files.dart';
import 'package:fluctio_android/files/workspace_files.dart';
import 'package:fluctio_android/l10n/app_localizations.dart';
import 'package:fluctio_android/pages/app_shell.dart';
import 'package:fluctio_android/pages/chat/chat_page.dart';
import 'package:fluctio_android/pages/chat/composer.dart';
import 'package:fluctio_android/pages/chat/message_list.dart';
import 'package:fluctio_android/theme/app_theme.dart';

/// 重发 on a user turn (contract §5 rewind): the long-press entry, the
/// composer refill with its hint row, and what a send does with the
/// target armed.

/// Same agent fake as chat_page_focus_test.
class _OneAgent extends AgentsController {
  @override
  AgentsState build() => const AgentsState(
        agents: [AgentInfo(id: 'a1', name: 'Agent One')],
        selectedId: 'a1',
        loaded: true,
      );
}

/// Chat store with the resend path faked: records what the page asked
/// for and publishes the transcript the real controller would produce.
class _FakeChatStore extends ChatStoreController {
  _FakeChatStore({this.refuse = false});

  /// Answer the rewind like a gateway with a turn in flight (409).
  final bool refuse;
  final calls = <String>[];

  @override
  ChatStore build() => ChatStore(
        activeKey: 'a1|s1',
        chats: {
          'a1|s1': ChatUiState(entries: [
            UserEntry(key: 'u1', text: '第一问'),
            AssistantEntry(key: 'a1', text: '回答一'),
            UserEntry(key: 'u2', text: '第二问'),
            AssistantEntry(key: 'a2', text: '回答二'),
          ]),
        },
      );

  List<UiEntry> get _entries => state.chats['a1|s1']!.entries;

  void _publish(List<UiEntry> entries) => state = ChatStore(
        activeKey: 'a1|s1',
        chats: {'a1|s1': ChatUiState(entries: entries)},
      );

  @override
  Future<bool> resendFrom(UserEntry target, String text,
      {List<String> images = const [],
      List<PendingAttachment> attachments = const [],
      bool? chatOnly,
      bool? thinking}) async {
    calls.add('resendFrom:${target.key}:$text');
    if (refuse) throw const RewindRejectedException('turn_in_flight');
    final i = _entries.indexWhere((e) => e.key == target.key);
    _publish([..._entries.take(i), target.copyWith(text: text)]);
    return true;
  }

  @override
  Future<void> send(String text,
      {List<String> images = const [],
      List<PendingAttachment> attachments = const [],
      bool? chatOnly,
      bool? thinking}) async {
    calls.add('send:$text');
    _publish([..._entries, UserEntry(key: 'u${_entries.length}', text: text)]);
  }
}

void main() {
  Future<void> pumpPage(WidgetTester tester, _FakeChatStore store,
      {bool supported = true}) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(ProviderScope(
      overrides: [
        agentsProvider.overrideWith(_OneAgent.new),
        chatStoreProvider.overrideWith(() => store),
        workspaceFilesProvider(('a1', 's1'))
            .overrideWith((ref) async => AgentFileListing(const [], const [])),
        chatRewindSupportedProvider.overrideWith((ref) async => supported),
      ],
      child: MaterialApp(
        theme: AppTheme.light(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        // Menu labels are asserted in Chinese below.
        locale: const Locale('zh'),
        home: const AppShell(path: '/', child: ChatPage()),
      ),
    ));
    // Let the entrance animation and the capability probe settle — a
    // long-press on the very first frame lands before either is done.
    await tester.pumpAndSettle();
  }

  /// Long-press the first user bubble and pick 重发.
  Future<void> arm(WidgetTester tester) async {
    await tester.longPress(find.text('第一问'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('重发'));
    await tester.pumpAndSettle();
  }

  TextEditingController field(WidgetTester tester) =>
      tester.widget<TextField>(find.byType(TextField)).controller!;

  testWidgets('重发 refills the composer and sends only on tap', (tester) async {
    final store = _FakeChatStore();
    await pumpPage(tester, store);
    final l = AppLocalizations.of(tester.element(find.byType(Composer)))!;

    await arm(tester);
    expect(field(tester).text, '第一问');
    expect(find.text(l.chatResendHint), findsOneWidget);
    expect(store.calls, isEmpty, reason: 'nothing leaves until the user taps send');

    await tester.tap(find.byIcon(LucideIcons.send));
    await tester.pumpAndSettle();

    expect(store.calls, ['resendFrom:u1:第一问']);
    expect(field(tester).text, isEmpty);
    expect(find.text(l.chatResendHint), findsNothing);
    // The conversation continues from the resent turn: nothing after it.
    expect(find.text('第一问'), findsOneWidget);
    expect(find.text('回答一'), findsNothing);
    expect(find.text('第二问'), findsNothing);
  });

  testWidgets('a refused rewind puts the draft back, target included', (tester) async {
    final store = _FakeChatStore(refuse: true);
    await pumpPage(tester, store);
    final l = AppLocalizations.of(tester.element(find.byType(Composer)))!;
    await arm(tester);

    await tester.tap(find.byIcon(LucideIcons.send));
    await tester.pumpAndSettle();

    expect(store.calls, ['resendFrom:u1:第一问']);
    expect(field(tester).text, '第一问', reason: 'the typed text is never lost');
    expect(find.text(l.chatResendHint), findsOneWidget, reason: 'still armed');
    expect(find.text(l.chatRewindBusy), findsOneWidget);
    // Let the snackbar expire so no timer outlives the test.
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });

  testWidgets('✕ keeps the text and turns the next send into a plain append', (tester) async {
    final store = _FakeChatStore();
    await pumpPage(tester, store);
    final l = AppLocalizations.of(tester.element(find.byType(Composer)))!;
    await arm(tester);

    await tester.tap(find.byIcon(LucideIcons.x));
    await tester.pumpAndSettle();
    expect(find.text(l.chatResendHint), findsNothing);
    expect(field(tester).text, '第一问');

    await tester.tap(find.byIcon(LucideIcons.send));
    await tester.pumpAndSettle();
    expect(store.calls, ['send:第一问']);
    // Appended at the end — every earlier turn is still on screen.
    expect(find.text('第二问'), findsOneWidget);
  });

  testWidgets('the entry stays hidden on a gateway without rewind', (tester) async {
    await pumpPage(tester, _FakeChatStore(), supported: false);

    await tester.longPress(find.text('第一问'));
    await tester.pumpAndSettle();
    expect(find.text('重发'), findsNothing);
    expect(find.text('复制'), findsOneWidget);
  });

  group('MessageList gating', () {
    Widget listHarness(List<UiEntry> entries, {TurnPhase phase = TurnPhase.idle}) => ProviderScope(
          child: MaterialApp(
            theme: AppTheme.light(),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            locale: const Locale('zh'),
            home: Scaffold(
              body: MessageList(
                state: ChatUiState(entries: entries, phase: phase),
                onResend: (_) {},
              ),
            ),
          ),
        );

    /// Labels of the long-press menu for the bubble showing [text].
    Future<List<String>> menu(WidgetTester tester, Widget harness, String text) async {
      await tester.pumpWidget(harness);
      await tester.pumpAndSettle();
      await tester.longPress(find.text(text).first);
      await tester.pumpAndSettle();
      final labels = [
        for (final t in tester.widgetList<Text>(
            find.descendant(of: find.byType(PopupMenuItem<String>), matching: find.byType(Text))))
          t.data!,
      ];
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      return labels;
    }

    testWidgets('a settled user turn gets 复制 + 重发', (tester) async {
      final labels = await menu(
          tester,
          listHarness(const [
            UserEntry(key: 'u1', text: '普通消息'),
            AssistantEntry(key: 'a1', text: '答'),
          ]),
          '普通消息');
      expect(labels, ['复制', '重发']);
    });

    testWidgets('failed bubbles keep the plain retry — no menu entry', (tester) async {
      final labels = await menu(
          tester,
          listHarness(const [UserEntry(key: 'u1', text: '没发出去', failed: true)]),
          '没发出去');
      expect(labels, ['复制']);
    });

    testWidgets('fork-inherited turns are not this session\'s to cut', (tester) async {
      final labels = await menu(
          tester,
          listHarness(const [
            UserEntry(key: 'u1', text: '继承来的', seq: -2),
            AssistantEntry(key: 'a1', text: '答', seq: -1),
          ]),
          '继承来的');
      expect(labels, ['复制']);
    });

    testWidgets('nothing can be rewound mid-turn', (tester) async {
      final labels = await menu(
          tester,
          listHarness(const [
            UserEntry(key: 'u1', text: '进行中'),
          ], phase: TurnPhase.streaming),
          '进行中');
      expect(labels, ['复制']);
    });

    testWidgets('without the callback (read-only session) the entry is absent', (tester) async {
      final labels = await menu(
          tester,
          ProviderScope(
            child: MaterialApp(
              theme: AppTheme.light(),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              locale: const Locale('zh'),
              home: Scaffold(
                body: MessageList(
                    state: const ChatUiState(entries: [UserEntry(key: 'u1', text: '只读')])),
              ),
            ),
          ),
          '只读');
      expect(labels, ['复制']);
    });
  });
}
