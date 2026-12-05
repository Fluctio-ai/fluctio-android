import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:fluctio_android/chat/chat_controller.dart';
import 'package:fluctio_android/chat/chat_engine.dart';
import 'package:fluctio_android/chat/chat_repo.dart';
import 'package:fluctio_android/chat/models.dart';
import 'package:fluctio_android/l10n/app_localizations.dart';
import 'package:fluctio_android/pages/chat/panels.dart';
import 'package:fluctio_android/theme/app_theme.dart';

/// The session todo sheet's dismiss (contract §5 `DELETE /api/chat/todo`):
/// one tap archives the server-side list and the sheet re-reads empty;
/// a running turn keeps the dismiss hidden (the end-of-turn
/// reconciliation still owns the file).

class _Store extends ChatStoreController {
  _Store(this.turnActive);
  final bool turnActive;

  @override
  ChatStore build() => ChatStore(activeKey: 'a1|s1', chats: {
        'a1|s1': ChatUiState(
          phase: turnActive ? TurnPhase.streaming : TurnPhase.idle,
          entries: const [UserEntry(key: 'u1', text: 'q')],
        ),
      });
}

/// Records the dismiss; [cleared] flips the re-read to an empty list.
class _FakeRepo extends ChatRepo {
  _FakeRepo() : super(Dio());

  final calls = <(String, String)>[];
  var cleared = false;

  @override
  Future<void> clearTodo(String agentId, String sessionId) async {
    calls.add((agentId, sessionId));
    cleared = true;
  }
}

void main() {
  Future<void> openSheet(WidgetTester tester, _FakeRepo repo,
      {bool turnActive = false}) async {
    await tester.pumpWidget(ProviderScope(
      overrides: [
        chatStoreProvider.overrideWith(() => _Store(turnActive)),
        chatRepoProvider.overrideWithValue(repo),
        todoProvider(('a1', 's1')).overrideWith((ref) async => TodoData(items: [
              if (!repo.cleared) const TodoItem(text: '买牛奶'),
            ])),
      ],
      child: MaterialApp(
        theme: AppTheme.light(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('zh'),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showTodoSheet(context),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('买牛奶'), findsOneWidget);
  }

  testWidgets('dismiss archives the list and the sheet goes empty', (tester) async {
    final repo = _FakeRepo();
    await openSheet(tester, repo);

    await tester.tap(find.byTooltip('归档并清除待办'));
    await tester.pumpAndSettle();

    expect(repo.calls, [('a1', 's1')]);
    expect(find.text('买牛奶'), findsNothing);
    expect(find.text('本会话暂无待办'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('no dismiss while a turn is still running', (tester) async {
    await openSheet(tester, _FakeRepo(), turnActive: true);
    expect(find.byTooltip('归档并清除待办'), findsNothing);
  });
}
