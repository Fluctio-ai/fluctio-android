import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:fluctio_android/chat/chat_controller.dart';
import 'package:fluctio_android/chat/models.dart';
import 'package:fluctio_android/kb/diary_models.dart';
import 'package:fluctio_android/kb/diary_repo.dart';
import 'package:fluctio_android/l10n/app_localizations.dart';
import 'package:fluctio_android/pages/kb/diary_page.dart';
import 'package:fluctio_android/theme/app_theme.dart';
import 'package:fluctio_android/ui/chevron_list_tile.dart';
import 'package:fluctio_android/ui/shell_back.dart';

/// The diary day view is a fixed week head over the day's content: a day
/// opens in reading mode directly, back returns to the month list, and a
/// system back is claimed for that first step (the shell reveals the
/// drawer on the next one). Regression for the old scroll-fold head —
/// short content could stall the fold half-way and show a week plus the
/// next row's top.

class _OneAgent extends AgentsController {
  @override
  AgentsState build() => const AgentsState(
        agents: [AgentInfo(id: 'a1', name: 'Agent One')],
        selectedId: 'a1',
        loaded: true,
      );
}

const day = '2026-12-03';

DailyDiary diaryFor(String date) => DailyDiary(
      date: date,
      overview: date == day ? '当天的综述' : '另一天的综述 $date',
      themes: [
        for (var i = 0; i < 24; i++)
          DiaryTheme(title: '主题 $i', summary: '摘要 $i', points: const ['要点一', '要点二']),
      ],
    );

void main() {
  /// How many times the day's entry provider (re)built — pull-to-refresh
  /// calls `ref.refresh` on it, so the count is "did a refresh fire".
  var entryBuilds = 0;

  Future<ProviderContainer> pumpPage(
    WidgetTester tester, {
    String? initialDate,
    DailyDiary? dayEntry,
    List<DailyDiary>? monthList,
    List<DailyDiary> Function(String ym)? monthFor,
  }) async {
    tester.view.physicalSize = const Size(390, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    entryBuilds = 0;
    await tester.pumpWidget(ProviderScope(
      overrides: [
        agentsProvider.overrideWith(_OneAgent.new),
        diaryMonthProvider.overrideWith((ref, t) async =>
            monthFor?.call(t.$2) ?? monthList ?? [diaryFor(day)]),
        diaryEntryProvider.overrideWith((ref, t) async {
          entryBuilds++;
          return dayEntry ?? diaryFor(t.$2);
        }),
      ],
      child: MaterialApp(
        theme: AppTheme.light(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('zh'),
        home: KbDiaryPage(initialDate: initialDate),
      ),
    ));
    await tester.pumpAndSettle();
    return ProviderScope.containerOf(tester.element(find.byType(KbDiaryPage)));
  }

  Finder backButton() => find.byIcon(LucideIcons.arrowLeft);

  testWidgets('deep link opens the day straight in reading mode', (tester) async {
    await pumpPage(tester, initialDate: day);
    expect(backButton(), findsOneWidget);
    expect(find.text('主题 23'), findsOneWidget);
    // No month layout around it, and no fold machinery: the head is a
    // fixed week row, not a collapsible sliver.
    expect(find.byType(ChevronListTile), findsNothing);
    expect(find.byType(CustomScrollView), findsNothing);
    expect(find.byType(SliverPersistentHeader), findsNothing);
    // The month layout's raw date chip belongs to the month view only.
    expect(find.text(day), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a day from the month list opens directly in reading mode',
      (tester) async {
    await pumpPage(tester);
    expect(find.byType(ChevronListTile), findsOneWidget);
    await tester.tap(find.text('当天的综述'));
    await tester.pumpAndSettle();
    expect(backButton(), findsOneWidget);
    expect(find.byType(ChevronListTile), findsNothing);
    expect(find.text('主题 23'), findsOneWidget);
    expect(find.text(day), findsNothing); // month chip gone
    expect(tester.takeException(), isNull);
  });

  testWidgets('back from a day returns to the month list', (tester) async {
    await pumpPage(tester, initialDate: day);
    await tester.tap(backButton());
    await tester.pumpAndSettle();
    expect(backButton(), findsNothing);
    expect(find.byType(ChevronListTile), findsOneWidget);
    expect(find.text('主题 23'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('system back is claimed back to the month list, then released',
      (tester) async {
    final container = await pumpPage(tester, initialDate: day);
    final claim = container.read(shellBackControllerProvider).value;
    expect(claim, isNotNull);
    expect(claim!.call(), isTrue);
    await tester.pumpAndSettle();
    expect(backButton(), findsNothing);
    expect(find.byType(ChevronListTile), findsOneWidget);
    // The next system back falls through to the shell (drawer reveal).
    expect(container.read(shellBackControllerProvider).value, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('day flings switch dates right away, no fold gate',
      (tester) async {
    await pumpPage(tester,
        initialDate: day,
        monthList: [diaryFor(day), diaryFor('2026-12-04')]);
    await tester.fling(find.byType(ListView), const Offset(-300, 0), 1200);
    await tester.pumpAndSettle();
    expect(find.text('另一天的综述 2026-12-04'), findsOneWidget);
    await tester.fling(find.byType(ListView), const Offset(300, 0), 1200);
    await tester.pumpAndSettle();
    expect(find.text('当天的综述'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('flings skip days with no content', (tester) async {
    // 12-04 has no row at all; the next day with content is 12-05.
    await pumpPage(tester,
        initialDate: day,
        monthList: [diaryFor(day), diaryFor('2026-12-05')]);
    await tester.fling(find.byType(ListView), const Offset(-300, 0), 1200);
    await tester.pumpAndSettle();
    expect(find.text('另一天的综述 2026-12-05'), findsOneWidget);
    // Back the other way returns to the open day, still not a month jump.
    await tester.fling(find.byType(ListView), const Offset(300, 0), 1200);
    await tester.pumpAndSettle();
    expect(find.text('当天的综述'), findsOneWidget);
    expect(find.byType(ChevronListTile), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('flings cross month boundaries without leaving the day view',
      (tester) async {
    await pumpPage(
      tester,
      initialDate: '2026-12-01',
      monthFor: (ym) => ym == '2026-11'
          ? [diaryFor('2026-11-30')]
          : [diaryFor('2026-12-01')],
    );
    // Right = previous day; the previous month is loaded on demand.
    await tester.fling(find.byType(ListView), const Offset(300, 0), 1200);
    await tester.pumpAndSettle();
    expect(find.text('另一天的综述 2026-11-30'), findsOneWidget);
    expect(find.byType(ChevronListTile), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the week head stays put while the day content scrolls',
      (tester) async {
    await pumpPage(tester, initialDate: day);
    final top = tester.getTopLeft(find.text('周一')).dy;
    await tester.drag(find.byType(ListView), const Offset(0, -400));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.text('周一')).dy, top);
    expect(tester.takeException(), isNull);
  });

  testWidgets('pull-to-refresh works on a short day (no fold gate)',
      (tester) async {
    final short = DailyDiary(
      date: day,
      overview: '短日子',
      themes: [DiaryTheme(title: '唯一主题', summary: '', points: const ['要点'])],
    );
    await pumpPage(tester, initialDate: day, dayEntry: short);
    expect(entryBuilds, 1);
    await tester.drag(find.byType(ListView), const Offset(0, 300));
    await tester.pumpAndSettle();
    expect(entryBuilds, 2);
    expect(tester.takeException(), isNull);
  });
}
