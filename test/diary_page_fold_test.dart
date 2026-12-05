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

/// The diary day view is ONE scroll view whose calendar head folds with
/// the finger (user report 2026-12-05: the old threshold-triggered fold
/// read as stuck-then-snapped). Scroll offset 0 = calendar expanded,
/// `maxExtent - minExtent` = folded to the open day's week.

class _OneAgent extends AgentsController {
  @override
  AgentsState build() => const AgentsState(
        agents: [AgentInfo(id: 'a1', name: 'Agent One')],
        selectedId: 'a1',
        loaded: true,
      );
}

const day = '2026-12-03';
final diary = DailyDiary(
  date: day,
  overview: '当天的综述',
  themes: [
    for (var i = 0; i < 24; i++)
      DiaryTheme(title: '主题 $i', summary: '摘要 $i', points: const ['要点一', '要点二']),
  ],
);

void main() {
  /// How many times the day's entry provider (re)built — pull-to-refresh
  /// calls `ref.refresh` on it, so the count is "did a refresh fire".
  var entryBuilds = 0;

  Future<void> pumpPage(WidgetTester tester, {String? initialDate}) async {
    tester.view.physicalSize = const Size(390, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    entryBuilds = 0;
    await tester.pumpWidget(ProviderScope(
      overrides: [
        agentsProvider.overrideWith(_OneAgent.new),
        diaryMonthProvider.overrideWith((ref, _) async => [diary]),
        diaryEntryProvider.overrideWith((ref, _) async {
          entryBuilds++;
          return diary;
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
  }

  ScrollController scrollOf(WidgetTester tester) =>
      tester.widget<CustomScrollView>(find.byType(CustomScrollView)).controller!;

  /// The head's travel between its two rests.
  double rangeOf(WidgetTester tester) {
    final delegate = tester
        .widget<SliverPersistentHeader>(find.byType(SliverPersistentHeader).first)
        .delegate;
    return delegate.maxExtent - delegate.minExtent;
  }

  /// Reads up by [travel] in finger-sized steps (no fling: every step
  /// lands on its own frame), then releases.
  Future<void> readUp(WidgetTester tester, double travel) async {
    // Start on the day's content, below the expanded head + day bar.
    final start =
        tester.getTopLeft(find.byType(CustomScrollView)) + const Offset(195, 600);
    final gesture = await tester.startGesture(start);
    // Across the touch slop first — that part never reaches the scroll.
    await gesture.moveBy(const Offset(0, -30));
    await tester.pump();
    var left = travel - scrollOf(tester).offset;
    while (left > 30) {
      await gesture.moveBy(const Offset(0, -30));
      await tester.pump();
      left = travel - scrollOf(tester).offset;
    }
    if (left > 0.5) {
      await gesture.moveBy(Offset(0, -left));
      await tester.pump();
    }
    expect(scrollOf(tester).offset, closeTo(travel, 1));
    await gesture.up();
  }

  Future<void> foldAndSettle(WidgetTester tester) async {
    await readUp(tester, rangeOf(tester) * 0.7);
    await tester.pumpAndSettle();
    expect(scrollOf(tester).offset, closeTo(rangeOf(tester), 0.5));
  }

  testWidgets('a day opens in the reading view with the calendar expanded',
      (tester) async {
    await pumpPage(tester, initialDate: day);
    expect(find.byType(CustomScrollView), findsOneWidget);
    expect(scrollOf(tester).offset, 0);
    // The head has somewhere to fold to (a month is 4–6 week rows).
    expect(rangeOf(tester), greaterThan(0));
    expect(find.text('主题 23'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the head tracks the finger while the reader scrolls up',
      (tester) async {
    await pumpPage(tester, initialDate: day);
    final start =
        tester.getTopLeft(find.byType(CustomScrollView)) + const Offset(195, 600);
    final gesture = await tester.startGesture(start);
    await gesture.moveBy(const Offset(0, -30)); // touch slop
    await tester.pump();
    final base = scrollOf(tester).offset;
    for (var i = 1; i <= 2; i++) {
      await gesture.moveBy(const Offset(0, -30));
      await tester.pump();
      expect(scrollOf(tester).offset - base, closeTo(30 * i, 0.5));
    }
    await gesture.up();
    // Released in the lower half of the travel: back to expanded.
    await tester.pumpAndSettle();
    expect(scrollOf(tester).offset, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('released past the middle it settles folded, content intact',
      (tester) async {
    await pumpPage(tester, initialDate: day);
    await foldAndSettle(tester);
    expect(find.text('主题 23'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('pulls at the top unfold; refresh only arms once expanded',
      (tester) async {
    await pumpPage(tester, initialDate: day);
    final range = rangeOf(tester);
    await foldAndSettle(tester);
    expect(entryBuilds, 1);

    // A short pull unfolds part-way, then lets go back to folded —
    // and never gets near the refresh.
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 60));
    await tester.pumpAndSettle();
    expect(scrollOf(tester).offset, closeTo(range, 0.5));
    expect(entryBuilds, 1);

    // A long pull unfolds all the way. The finger never overscrolled
    // past 0, so this is still not a refresh.
    await tester.drag(find.byType(CustomScrollView), Offset(0, range * 0.8));
    await tester.pumpAndSettle();
    expect(scrollOf(tester).offset, 0);
    expect(entryBuilds, 1);

    // From the expanded rest, a pull past it is the refresh.
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 200));
    await tester.pumpAndSettle();
    expect(entryBuilds, 2);
    expect(tester.takeException(), isNull);
  });

  testWidgets('day flings only switch dates once folded', (tester) async {
    await pumpPage(tester, initialDate: day);
    // Expanded: the horizontal space stays with the drawer gesture —
    // the generate row still shows the opened day.
    await tester.fling(find.byType(CustomScrollView), const Offset(-300, 0), 1200);
    await tester.pumpAndSettle();
    expect(find.text(day), findsOneWidget);

    await foldAndSettle(tester);
    await tester.fling(find.byType(CustomScrollView), const Offset(-300, 0), 1200);
    await tester.pumpAndSettle();
    expect(find.text(day), findsNothing);
    expect(find.text('2026-12-04'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('back returns to the month list, calendar first expanded again',
      (tester) async {
    await pumpPage(tester, initialDate: day);
    await foldAndSettle(tester);
    await tester.tap(find.byIcon(LucideIcons.arrowLeft));
    await tester.pumpAndSettle();
    expect(find.byType(CustomScrollView), findsNothing);
    expect(find.text('当天的综述'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('from the month list, a day opens expanded', (tester) async {
    await pumpPage(tester);
    expect(find.byType(CustomScrollView), findsNothing);
    await tester.tap(find.text('当天的综述'));
    await tester.pumpAndSettle();
    expect(find.byType(CustomScrollView), findsOneWidget);
    expect(scrollOf(tester).offset, 0);
    expect(tester.takeException(), isNull);
  });
}
