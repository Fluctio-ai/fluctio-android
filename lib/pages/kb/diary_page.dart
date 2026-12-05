import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../chat/chat_controller.dart';
import '../../chat/chat_routes.dart';
import '../../kb/diary_models.dart';
import '../../kb/diary_repo.dart';
import '../../kb/shelved_actions.dart';
import '../../l10n/app_localizations.dart';
import '../../theme/app_theme.dart';
import '../../theme/tokens.dart';
import '../../ui/chevron_list_tile.dart';
import '../../ui/fling_detector.dart';
import '../../ui/shell_back.dart';
import '../../ui/shell_drawer.dart';
import '../../ui/system_gestures.dart';
import '../../ui/master_detail.dart';
import '../../ui/load_states.dart';
import '../../ui/row_meta.dart';
import '../../util/dates.dart';
import '../app_drawer.dart';

/// Diary (web `agents/<id>/knowledge/diary`, stacked for mobile): the
/// month heatmap calendar stays on top; the area below swaps between the
/// month's entries (nothing selected) and the selected day's content —
/// never a page navigation.
///
/// Phone with a day open: the page swaps to a FIXED week head (the open
/// day's row) over the day content — no scroll-driven fold, so opening a
/// day lands in reading mode directly and the head cannot stall between
/// the two rests. Back (button or system key) returns to the month list;
/// the next system back reveals the drawer.
class KbDiaryPage extends ConsumerStatefulWidget {
  const KbDiaryPage({super.key, this.initialDate});

  /// YYYY-MM-DD day to open directly (card-source jumps, ?date=).
  final String? initialDate;

  @override
  ConsumerState<KbDiaryPage> createState() => _KbDiaryPageState();
}

/// Today as the diary's YYYY-MM-DD UTC+8 frame (server dates live there).
String _todayCST() =>
    DateTime.now().toUtc().add(const Duration(hours: 8)).toIso8601String().substring(0, 10);

String _ymd(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

class _KbDiaryPageState extends ConsumerState<KbDiaryPage> {
  late DateTime _month = DateTime.parse('${_todayCST().substring(0, 7)}-01');
  late String _genDate = _todayCST();
  String? _selected;

  /// Supersedes in-flight day searches: only the latest fling may land.
  int _shiftSeq = 0;

  /// The shell back claim, captured at mount. A plain [ValueNotifier] so
  /// life-cycle code can sync it; writes are deferred to the frame's end
  /// (the shell listens on it and must not be marked dirty mid-build).
  late final ValueNotifier<bool Function()?> _back;

  @override
  void initState() {
    super.initState();
    _back = ref.read(shellBackControllerProvider);
    // Deep-linked day (card-source jump): land on its month with it open.
    final initial = widget.initialDate;
    final d = initial == null ? null : DateTime.tryParse('${initial}T00:00:00');
    if (d != null) {
      _month = DateTime(d.year, d.month, 1);
      _genDate = _ymd(d);
      _selected = _genDate;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncBackHandler();
  }

  @override
  void dispose() {
    if (_back.value == _claimBack) _back.value = null;
    // The exclusion follows the day view's life: never leave the system
    // back gesture disabled after this page.
    setSystemGestureExclusion(false);
    super.dispose();
  }

  /// The phone day view is an in-page state, not a route — the shell's
  /// back ladder can't see it. Claim the press while a day is open so
  /// back returns to the month list; the wide docked pane keeps none.
  void _syncBackHandler() {
    final dayView = _selected != null && !MasterDetailScaffold.isSplit(context);
    // The day view owns the screen edges: a fling (often started at an
    // edge) switches dates, so keep the system back gesture out of it.
    setSystemGestureExclusion(dayView);
    final handler = dayView ? _claimBack : null;
    if (_back.value == handler) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_back.value != handler) _back.value = handler;
    });
  }

  bool _claimBack() {
    if (_selected == null) return false;
    _closeDay();
    return true;
  }

  void _closeDay() {
    _shiftSeq++; // a day search still loading must not reopen the view
    setState(() => _selected = null);
    _syncBackHandler();
  }

  void _shiftMonth(int delta) {
    _shiftSeq++;
    setState(() {
      _month = DateTime(_month.year, _month.month + delta, 1);
      _selected = null;
    });
    _syncBackHandler();
  }

  /// Fling left/right inside the open day = next/previous day WITH
  /// content (calendar convention: right = back a day) — empty days are
  /// skipped. Searches across month boundaries (the searched month is
  /// loaded on demand) and never lands after today; with nothing to
  /// land on it stays put. A new fling supersedes one still loading.
  Future<void> _shiftDay(int deltaDays) async {
    final s = _selected;
    if (s == null) return;
    final agentId = ref.read(agentsProvider).selectedId;
    if (agentId == null) return;
    final seq = ++_shiftSeq;
    final from = DateTime.parse('$s 00:00:00');
    final today = DateTime.parse('${_todayCST()} 00:00:00');
    final todayMonth = DateTime(today.year, today.month, 1);
    var month = DateTime(_month.year, _month.month, 1);
    // Two years of empty months is far past any plausible diary gap.
    for (var i = 0; i < 24; i++) {
      if (deltaDays > 0 && month.isAfter(todayMonth)) return;
      final ym = _ymd(month).substring(0, 7);
      final List<DailyDiary> list;
      try {
        list = await ref.read(diaryMonthProvider((agentId, ym)).future);
      } catch (_) {
        return;
      }
      if (!mounted || seq != _shiftSeq) return;
      DateTime? pick;
      for (final d in list) {
        if (d.isEmptyDay) continue;
        final day = DateTime.parse('${d.date} 00:00:00');
        if (day.isAfter(today)) continue;
        if (deltaDays > 0 ? !day.isAfter(from) : !day.isBefore(from)) continue;
        if (pick == null ||
            (deltaDays > 0 ? day.isBefore(pick) : day.isAfter(pick))) {
          pick = day;
        }
      }
      if (pick != null) {
        final chosen = pick;
        setState(() {
          _genDate = _ymd(chosen);
          _selected = _genDate;
          _month = DateTime(chosen.year, chosen.month, 1);
        });
        return;
      }
      month = DateTime(month.year, month.month + deltaDays, 1);
    }
  }

  Future<void> _pickDate() async {
    final today = DateTime.tryParse(_todayCST());
    final picked = await showDatePicker(
      context: context,
      initialDate: DateTime.tryParse(_genDate) ?? today ?? DateTime.now(),
      firstDate: DateTime(today?.year ?? 2026, 1, 1),
      lastDate: today ?? DateTime.now(),
    );
    if (picked != null) setState(() => _genDate = _ymd(picked));
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final agentId = ref.watch(agentsProvider.select((a) => a.selectedId));
    if (agentId == null) {
      return Scaffold(appBar: AppBar(title: Text(l.kbDiary)));
    }
    final ym = _ymd(_month).substring(0, 7);
    final diaries = ref.watch(diaryMonthProvider((agentId, ym)));
    final split = MasterDetailScaffold.isSplit(context);

    // A run that just finished → reload the month (and the selected
    // day's entry, if shown).
    ref.listen(diaryGeneratingProvider, (prev, next) {
      final finished = prev != null && prev.any((d) => !next.contains(d));
      if (finished) {
        ref.invalidate(diaryMonthProvider((agentId, ym)));
        final s = _selected;
        if (s != null) ref.invalidate(diaryEntryProvider((agentId, s)));
      }
    });

    // Wide (tablet landscape): the left column keeps month nav + heat
    // calendar + generate row + the month entries ALWAYS visible; the
    // selected day's pane docks right (no fold, no swap). Phone opens a
    // day in one scrolling view instead (further below).
    //
    // The open day renders from its own entry provider and stays
    // mounted across a month load (a cross-month day fling swaps the
    // month provider to loading) — a whole-body skeleton here used to
    // blank out the text being read.
    final list = diaries.value ?? const <DailyDiary>[];
    final byDate = {for (final d in list) d.date: d};
    final entries =
        list.where((d) => !d.isEmptyDay).toList()..sort((a, b) => b.date.compareTo(a.date));
    final genRunning =
        ref.watch(diaryGeneratingProvider.select((s) => s.contains(_genDate)));
    // An already-empty day yields nothing on regeneration — the
    // server had no summaries for it (web genDateIsEmpty).
    final genDateEmpty = byDate[_genDate]?.isEmptyDay ?? false;

    void openDay(String date) {
      _shiftSeq++;
      setState(() {
        _genDate = date;
        _selected = date;
      });
      _syncBackHandler();
    }

    // The month layout's head: nav + the full heat grid + generate row.
    Widget calendarHead() => _CalendarHead(
          month: _month,
          byDate: byDate,
          selected: _selected ?? _genDate,
          onShiftMonth: _shiftMonth,
          onTapDay: openDay,
          generateRow: _GenerateRow(
            date: _genDate,
            running: genRunning,
            disabled: genRunning || genDateEmpty,
            onPick: _pickDate,
            onGenerate: () =>
                ref.read(diaryGeneratingProvider.notifier).start(agentId, _genDate),
          ),
        );

    final entriesPane = entries.isEmpty
        ? Center(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Text(l.diaryNoDiaryMonth,
                  style: Theme.of(context)
                      .textTheme
                      .bodySmall
                      ?.copyWith(
                          color: Theme.of(context).colorScheme.outline)),
            ),
          )
        : RefreshIndicator(
            onRefresh: () =>
                ref.refresh(diaryMonthProvider((agentId, ym)).future),
            child: ListView.builder(
              itemCount: entries.length,
              itemBuilder: (context, i) {
                final d = entries[i];
                return ChevronListTile(
                  selected: _selected == d.date,
                  title: Text(d.overview.isNotEmpty ? d.overview : d.date,
                      maxLines: 1, overflow: TextOverflow.ellipsis),
                  subtitle: Text(
                      l.diaryListMeta(d.themes.length, d.blindspots.length),
                      maxLines: 1),
                  trailing: RowMetaTime.day(d.date),
                  onTap: () => openDay(d.date),
                );
              },
            ),
          );
    // Month-data chrome for the list area (error / first load); the open
    // day view bypasses it entirely.
    Widget monthArea() {
      if (diaries.hasError) return ErrorPane(message: l.chatHistoryError);
      if (diaries.isLoading && list.isEmpty) {
        return const SkeletonListView(itemCount: 6);
      }
      return entriesPane;
    }

    final dayOpen = _selected != null;
    final dayColor = Theme.of(context).colorScheme.outlineVariant;
    final Widget listPane = !split && dayOpen
        // Phone reading mode: a fixed week head + day content. Opening a
        // day lands here directly (no fold), and the day flings own the
        // horizontal space outright — the drawer gesture is off while a
        // day is open.
        ? HorizontalFlingDetector(
            onFlingLeft: () => _shiftDay(1),
            onFlingRight: () => _shiftDay(-1),
            child: _DayScrollView(
              agentId: agentId,
              date: _selected!,
              head: _WeekHead(
                month: _month,
                date: _selected!,
                byDate: byDate,
                onShiftMonth: _shiftMonth,
                onTapDay: openDay,
              ),
              onClose: _closeDay,
            ),
          )
        // Every other state: the fixed head above a swap area (the
        // month list on the phone; the list column on wide layouts).
        : Column(
            children: [
              calendarHead(),
              Divider(height: 1, color: dayColor),
              Expanded(child: monthArea()),
            ],
          );

    // MasterDetailScaffold renders BOTH layouts: wide = list|detail with
    // the selected day docked right; phone = the list alone (the day
    // view already lives inside `listPane` above).
    final drawerOpen = ref.watch(shellDrawerProvider);
    return PopScope(
      // System back: the open day returns to the month list (the diary
      // is a pushed route, so this page must handle it — the shell only
      // sees the bare root). The month list reveals the drawer; under an
      // open drawer the shell's own ladder takes the press.
      canPop: split || drawerOpen,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_selected != null) {
          _closeDay();
        } else if (!drawerOpen) {
          ref.read(shellDrawerProvider.notifier).open();
        }
      },
      child: MasterDetailScaffold(
        appBar: AppBar(
            // The open day's back is the shell-level affordance: back to
            // the month list (same as the system back).
            leading: !split && dayOpen
                ? IconButton(
                    tooltip: l.kbViewList,
                    onPressed: _closeDay,
                    icon: const Icon(LucideIcons.arrowLeft, size: 20),
                  )
                : ShellDrawerButton.adaptive(context),
            title: Text(l.kbDiary)),
        drawerFling: !dayOpen,
        placeholderIcon: LucideIcons.calendarDays,
        placeholderText: l.kbSelectToView,
        listPane: listPane,
        detail: !split || !dayOpen
            ? null
            : _DayPane(agentId: agentId, date: _selected!, onClose: _closeDay),
      ),
    );
  }
}

// ---- calendar geometry ----
const double _cellH = 38; // one calendar week row
const double _navH = 48; // month nav row
const double _generateH = 44; // date chip + generate button row
const double _headTopPad = 8;

/// Weekday-label row (Monday-first), shared by the month grid and the
/// day view's fixed week head.
Widget _dowRow(BuildContext context) {
  final theme = Theme.of(context);
  final dows = weekdayShortLabels(AppLocalizations.of(context)!.localeName);
  return Row(
    children: [
      for (final d in dows)
        Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Center(
              child: Text(d,
                  style: theme.textTheme.labelSmall
                      ?.copyWith(color: theme.colorScheme.outline)),
            ),
          ),
        ),
    ],
  );
}

/// One heatmap day cell for [day] of [month] (web diary-view.tsx
/// thresholds): shade = themes + blindspots carried that day; red frame
/// = generated but empty (no summaries); faded = never generated; 30% =
/// future (no diary yet).
Widget _heatCell(
  BuildContext context, {
  required DateTime month,
  required Map<String, DailyDiary> byDate,
  required String selected,
  required ValueChanged<String> onTapDay,
  required int day,
}) {
  final theme = Theme.of(context);
  final date = _ymd(DateTime(month.year, month.month, day));
  final dia = byDate[date];
  final future = date.compareTo(_todayCST()) > 0;
  final scheme = theme.colorScheme;
  Color? bg;
  Border? border;
  Color fg = scheme.onSurface;
  if (dia != null && !dia.isEmptyDay) {
    final w = dia.themes.length + dia.blindspots.length;
    bg = scheme.primary
        .withValues(alpha: w <= 2 ? 0.25 : w <= 4 ? 0.45 : w <= 7 ? 0.65 : 0.85);
  } else if (dia != null) {
    border = Border.all(color: scheme.error);
    fg = scheme.error;
  }
  if (date == selected) {
    border = Border.all(color: scheme.primary, width: 2);
  }
  return SizedBox(
    height: _cellH, // compact cells — the reading area gets the savings
    child: Padding(
      padding: const EdgeInsets.all(2),
      child: InkWell(
        onTap: future ? null : () => onTapDay(date),
        borderRadius: BorderRadius.all(AppRadius.nested),
        child: Container(
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: bg,
            border: border,
            borderRadius: BorderRadius.all(AppRadius.nested),
          ),
          child: Opacity(
            opacity: future ? 0.3 : dia == null ? 0.55 : 1,
            child: Text('$day', style: theme.textTheme.labelSmall?.copyWith(color: fg)),
          ),
        ),
      ),
    ),
  );
}

/// The Monday-first week containing [selected] as one grid row. Days
/// outside [month] render as empty slots (the month grid maps its day
/// numbers onto this month only); the selected day itself is always in
/// month, so the row never hides it.
Widget _selectedWeekRow(
  BuildContext context, {
  required DateTime month,
  required String selected,
  required Map<String, DailyDiary> byDate,
  required ValueChanged<String> onTapDay,
}) {
  final sel = DateTime.tryParse('${selected}T00:00:00');
  if (sel == null) return const SizedBox.shrink();
  final weekStart = DateTime(sel.year, sel.month, sel.day)
      .subtract(Duration(days: (sel.weekday + 6) % 7));
  return Row(
    children: [
      for (var i = 0; i < 7; i++)
        Expanded(
          child: DateTime(weekStart.year, weekStart.month, weekStart.day + i).month !=
                  month.month
              ? const SizedBox(height: _cellH)
              : _heatCell(context,
                  month: month,
                  byDate: byDate,
                  selected: selected,
                  onTapDay: onTapDay,
                  day: DateTime(weekStart.year, weekStart.month, weekStart.day + i).day),
        ),
    ],
  );
}

class _MonthNav extends StatelessWidget {
  const _MonthNav({required this.month, required this.onShift});

  final DateTime month;
  final ValueChanged<int> onShift;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l = AppLocalizations.of(context)!;
    return SizedBox(
      height: _navH,
      child: Row(
        children: [
          IconButton(
            onPressed: () => onShift(-1),
            tooltip: l.diaryPrevMonth,
            icon: const Icon(LucideIcons.chevronLeft, size: 18),
          ),
          Expanded(
            child: Center(
              child: Text(formatMonthTitle(month, locale: l.localeName),
                  style: theme.textTheme.titleSmall),
            ),
          ),
          IconButton(
            onPressed: () => onShift(1),
            tooltip: l.diaryNextMonth,
            icon: const Icon(LucideIcons.chevronRight, size: 18),
          ),
        ],
      ),
    );
  }
}

/// The phone day view's fixed head: month nav + the open day's week.
/// Tapping a day switches dates in place; the month arrows clear the
/// selection (the page falls back to the month list).
class _WeekHead extends StatelessWidget {
  const _WeekHead({
    required this.month,
    required this.date,
    required this.byDate,
    required this.onShiftMonth,
    required this.onTapDay,
  });

  final DateTime month;
  final String date;
  final Map<String, DailyDiary> byDate;
  final ValueChanged<int> onShiftMonth;
  final ValueChanged<String> onTapDay;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, _headTopPad, 12, 0),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _MonthNav(month: month, onShift: onShiftMonth),
          Container(
            decoration: BoxDecoration(
              borderRadius: AppRadius.cardBorder,
              border: Border.all(color: theme.colorScheme.outlineVariant),
            ),
            padding: const EdgeInsets.all(4),
            child: Column(
              children: [
                _dowRow(context),
                _selectedWeekRow(context,
                    month: month,
                    selected: date,
                    byDate: byDate,
                    onTapDay: onTapDay),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Month nav + heat calendar + generate row: the fixed head of the
/// month layout.
class _CalendarHead extends StatelessWidget {
  const _CalendarHead({
    required this.month,
    required this.byDate,
    required this.selected,
    required this.onShiftMonth,
    required this.onTapDay,
    required this.generateRow,
  });

  final DateTime month;
  final Map<String, DailyDiary> byDate;
  final String selected;
  final ValueChanged<int> onShiftMonth;
  final ValueChanged<String> onTapDay;
  final Widget generateRow;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(12, _headTopPad, 12, 0),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _MonthNav(month: month, onShift: onShiftMonth),
            _HeatCalendar(
              month: month,
              byDate: byDate,
              selected: selected,
              onTapDay: onTapDay,
            ),
            const SizedBox(height: 6),
            generateRow,
          ],
        ),
      );
}

/// One month as a 7-column heatmap; cell shading lives in [_heatCell].
class _HeatCalendar extends StatelessWidget {
  const _HeatCalendar({
    required this.month,
    required this.byDate,
    required this.selected,
    required this.onTapDay,
  });

  final DateTime month;
  final Map<String, DailyDiary> byDate;
  final String selected;
  final ValueChanged<String> onTapDay;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final daysInMonth = DateTime(month.year, month.month + 1, 0).day;
    // weekday: Mon=1..Sun=7 → leading blanks for a Monday-first grid.
    final leading = DateTime(month.year, month.month, 1).weekday - 1;

    Widget cell(int day) => _heatCell(context,
        month: month,
        byDate: byDate,
        selected: selected,
        onTapDay: onTapDay,
        day: day);

    final weeks = (leading + daysInMonth + 6) ~/ 7;
    Widget weekRow(int w) => Row(
          children: [
            for (var i = 0; i < 7; i++)
              Expanded(
                child: w * 7 + i < leading || w * 7 + i >= leading + daysInMonth
                    ? const SizedBox(height: _cellH)
                    : cell(w * 7 + i - leading + 1),
              ),
          ],
        );

    return Container(
      decoration: BoxDecoration(
        borderRadius: AppRadius.cardBorder,
        border: Border.all(color: theme.colorScheme.outlineVariant),
      ),
      clipBehavior: Clip.antiAlias,
      padding: const EdgeInsets.all(4),
      child: Column(
        children: [
          _dowRow(context),
          for (var w = 0; w < weeks; w++) weekRow(w),
        ],
      ),
    );
  }
}

/// Date chip + generate button (the web's input[type=date] + 生成 row).
class _GenerateRow extends StatelessWidget {
  const _GenerateRow({
    required this.date,
    required this.running,
    required this.disabled,
    required this.onPick,
    required this.onGenerate,
  });

  final String date;
  final bool running;
  final bool disabled;
  final VoidCallback onPick;
  final VoidCallback onGenerate;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    return SizedBox(
      height: _generateH,
      child: Row(
        children: [
          Expanded(
            child: InkWell(
              onTap: onPick,
              borderRadius: AppRadius.controlBorder,
              child: Container(
                // 44px touch row — matches the generate button beside it.
                height: 44,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                alignment: Alignment.centerLeft,
                decoration: BoxDecoration(
                  borderRadius: AppRadius.controlBorder,
                  border: Border.all(color: theme.colorScheme.outlineVariant),
                ),
                child: Text(date, style: theme.textTheme.bodySmall),
              ),
            ),
          ),
          const SizedBox(width: 8),
          FilledButton.tonalIcon(
            onPressed: disabled ? null : onGenerate,
            style: FilledButton.styleFrom(
              minimumSize: const Size(0, 44),
            ),
            icon: running
                ? const SizedBox(
                    width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(LucideIcons.sparkles, size: 14),
            label: Text(running ? l.diaryGenerating : l.diaryGenerate),
          ),
        ],
      ),
    );
  }
}

/// Phone reading mode: the day view is a plain column — fixed week head,
/// day bar, then the day's own scroll view. Nothing folds, so opening a
/// day lands in reading mode immediately and content length never affects
/// how much calendar shows.
class _DayScrollView extends ConsumerWidget {
  const _DayScrollView({
    required this.agentId,
    required this.date,
    required this.head,
    required this.onClose,
  });

  final String agentId;
  final String date;

  /// The fixed week head (built by the page — it owns the month data).
  final Widget head;

  /// Back to the month list.
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context)!;
    final entry = ref.watch(diaryEntryProvider((agentId, date)));
    final localGen = ref.watch(diaryGeneratingProvider.select((s) => s.contains(date)));

    final d = entry.value;
    final generating = localGen || (d?.generating ?? false);
    final regenDisabled = generating || (d != null && !d.generating && d.isEmptyDay);

    return Column(
      children: [
        head,
        Divider(height: 1, color: Theme.of(context).colorScheme.outlineVariant),
        _DayBar(
          date: date,
          generating: generating,
          regenDisabled: regenDisabled,
          // The page's AppBar carries the back button on phones.
          showBack: false,
          onBack: onClose,
          onRegenerate: () =>
              ref.read(diaryGeneratingProvider.notifier).start(agentId, date),
        ),
        Expanded(
          child: entry.when(
            loading: () => const SingleChildScrollView(
              padding: EdgeInsets.all(16),
              child: SkeletonProseLines(),
            ),
            error: (e, _) => ErrorPane(message: l.chatHistoryError),
            data: (day) => RefreshIndicator(
              onRefresh: () =>
                  ref.refresh(diaryEntryProvider((agentId, date)).future),
              child: ListView(
                // A day switch starts at the new day's top.
                key: ValueKey(date),
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
                children: [
                  _dayBody(context,
                      agentId: agentId, generating: generating, d: day),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// The selected day's content for the WIDE layout's docked detail pane:
/// the day's bar above a refreshing list. (The phone reading mode lives
/// in [_DayScrollView].)
class _DayPane extends ConsumerWidget {
  const _DayPane({required this.agentId, required this.date, required this.onClose});

  final String agentId;
  final String date;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context)!;
    final entry = ref.watch(diaryEntryProvider((agentId, date)));
    final localGen = ref.watch(diaryGeneratingProvider.select((s) => s.contains(date)));

    final d = entry.value;
    final generating = localGen || (d?.generating ?? false);
    final regenDisabled = generating || (d != null && !d.generating && d.isEmptyDay);

    return Column(
      children: [
        _DayBar(
          date: date,
          generating: generating,
          regenDisabled: regenDisabled,
          onBack: onClose,
          onRegenerate: () => ref.read(diaryGeneratingProvider.notifier).start(agentId, date),
        ),
        Expanded(
          child: entry.when(
            loading: () => const SkeletonProse(),
            error: (e, _) => ErrorPane(message: l.chatHistoryError),
            data: (d) => RefreshIndicator(
              onRefresh: () => ref.refresh(diaryEntryProvider((agentId, date)).future),
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
                children: [
                  _dayBody(context, agentId: agentId, generating: generating, d: d),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// The open day's bar: date + back + regenerate.
class _DayBar extends StatelessWidget {
  const _DayBar({
    required this.date,
    required this.generating,
    required this.regenDisabled,
    required this.onBack,
    required this.onRegenerate,
    this.showBack = true,
  });

  final String date;
  final bool generating;
  final bool regenDisabled;
  final VoidCallback onBack;
  final VoidCallback onRegenerate;

  /// False on phones, where the page AppBar already carries the back.
  final bool showBack;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final label = DateTime.tryParse('${date}T00:00:00');
    return SizedBox(
      height: 44,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(4, 2, 8, 2),
        child: Row(
          children: [
            if (showBack)
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: l.kbViewList,
                onPressed: onBack,
                icon: const Icon(LucideIcons.arrowLeft, size: 18),
              )
            else
              const SizedBox(width: 12),
            Expanded(
              child: Text(
                label == null ? date : formatFullDate(label, locale: l.localeName),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleSmall,
              ),
            ),
            FilledButton.tonalIcon(
              onPressed: regenDisabled ? null : onRegenerate,
              style: FilledButton.styleFrom(
                minimumSize: const Size(0, 40),
              ),
              icon: generating
                  ? const SizedBox(
                      width: 13, height: 13, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(LucideIcons.sparkles, size: 13),
              label: Text(generating ? l.diaryGenerating : l.chatRegenerate,
                  style: theme.textTheme.labelMedium),
            ),
          ],
        ),
      ),
    );
  }
}

/// What the open day shows below its bar — one definition for both
/// layouts.
Widget _dayBody(BuildContext context,
    {required String agentId, required bool generating, DailyDiary? d}) {
  final l = AppLocalizations.of(context)!;
  if (generating) return const _GeneratingHint();
  if (d == null) return EmptyState(icon: LucideIcons.calendarDays, message: l.diaryNoDiary);
  if (d.isEmptyDay) {
    return EmptyState(
        icon: LucideIcons.calendarOff,
        message: d.overview.isEmpty ? l.diaryNoThemes : d.overview);
  }
  return DiaryContent(diary: d, agentId: agentId);
}

class _GeneratingHint extends StatelessWidget {
  const _GeneratingHint();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l = AppLocalizations.of(context)!;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 32),
      child: Center(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(LucideIcons.sparkles, size: 16, color: theme.colorScheme.primary),
            const SizedBox(width: 8),
            Text(l.diaryGenerating,
                style: theme.textTheme.bodyMedium
                    ?.copyWith(color: theme.colorScheme.outline)),
          ],
        ),
      ),
    );
  }
}

/// The diary body — shared shape with the web DiaryContent: overview
/// card, theme cards with #seq segment chips, blindspots, archives.
class DiaryContent extends StatelessWidget {
  const DiaryContent({super.key, required this.diary, required this.agentId});

  final DailyDiary diary;
  final String agentId;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l = AppLocalizations.of(context)!;
    final scheme = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (diary.overview.isNotEmpty) ...[
          Text(l.diaryOverview,
              style: theme.textTheme.labelSmall?.copyWith(color: scheme.outline)),
          const SizedBox(height: 6),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              borderRadius: AppRadius.cardBorder,
              border: Border.all(color: scheme.outlineVariant),
            ),
            child: Text(diary.overview, style: AppTheme.readerBody(context)),
          ),
        ],
        const SizedBox(height: 16),
        Row(
          children: [
            Icon(LucideIcons.fileText, size: 15, color: scheme.primary),
            const SizedBox(width: 6),
            Text(l.diaryThemes, style: theme.textTheme.titleSmall),
          ],
        ),
        const SizedBox(height: 6),
        for (final t in diary.themes) ...[
          _ThemeCard(item: t),
          const SizedBox(height: 8),
        ],
        if (diary.blindspots.isNotEmpty) ...[
          const SizedBox(height: 8),
          Row(
            children: [
              Icon(LucideIcons.triangleAlert, size: 15, color: scheme.primary),
              const SizedBox(width: 6),
              Text(l.diaryBlindspots, style: theme.textTheme.titleSmall),
            ],
          ),
          const SizedBox(height: 6),
          for (final b in diary.blindspots) ...[
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: scheme.primary.withValues(alpha: 0.05),
                borderRadius: AppRadius.cardBorder,
                border: Border.all(color: scheme.primary.withValues(alpha: 0.3)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(b.point, style: AppTheme.readerBody(context)),
                  if (b.reason.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(b.reason,
                        style:
                            theme.textTheme.bodySmall?.copyWith(color: scheme.outline)),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 8),
          ],
        ],
        if (diary.shelved.isNotEmpty) ...[
          const SizedBox(height: 8),
          Row(
            children: [
              Icon(LucideIcons.archiveRestore, size: 15, color: scheme.primary),
              const SizedBox(width: 6),
              Text(l.diaryShelved, style: theme.textTheme.titleSmall),
            ],
          ),
          const SizedBox(height: 6),
          for (final s in diary.shelved) ...[
            _ShelvedCard(item: s, agentId: agentId),
            const SizedBox(height: 8),
          ],
        ],
        if (diary.archives.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text(l.diaryArchives, style: theme.textTheme.titleSmall),
          const SizedBox(height: 6),
          for (final a in diary.archives)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text('· $a',
                  style: AppTheme.readerBody(context, color: scheme.outline)),
            ),
        ],
      ],
    );
  }
}

/// A #seq-N deep-link chip into the chat transcript — the shared visual
/// for theme segment chips and shelved-ledger cards; the route shape
/// comes from chatSessionRoute.
class _SeqChip extends StatelessWidget {
  const _SeqChip({required this.session, required this.seq, this.end});

  final String session;
  final int seq;

  /// Segment ranges render as `#seq-a~b`; single points omit it.
  final int? end;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final rangeEnd = end;
    return InkWell(
      onTap: () => context.push(chatSessionRoute(session, seq: seq)),
      borderRadius: BorderRadius.all(AppRadius.nested),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        decoration: BoxDecoration(
          color: scheme.primary.withValues(alpha: 0.1),
          borderRadius: BorderRadius.all(AppRadius.nested),
          border: Border.all(color: scheme.primary.withValues(alpha: 0.4)),
        ),
        child: Text(
          rangeEnd != null && rangeEnd != seq ? '#seq-$seq~$rangeEnd' : '#seq-$seq',
          style: theme.textTheme.labelSmall?.copyWith(color: scheme.primary),
        ),
      ),
    );
  }
}

/// One shelved-ledger entry (web ShelvedCard): topic + the situation
/// when deferred + a #seq-N chip back into that conversation. Tapping
/// the card body is itself the confirm (ticket #16: viewing counts as
/// settlement, resolution="manual") then deep-links; long-press offers
/// "stop reminding". Rows without an id (legacy snapshots) keep the old
/// inert behaviour. Resolved entries render with the success tint as
/// the closed loop.
class _ShelvedCard extends ConsumerWidget {
  const _ShelvedCard({required this.item, required this.agentId});

  final DiaryShelved item;
  final String agentId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final l = AppLocalizations.of(context)!;
    final scheme = theme.colorScheme;
    final success = paletteOf(context).success;
    final resolved = item.resolved;
    final open = !resolved;
    return InkWell(
      onTap: open
          ? () => openShelvedEntry(context, ref, agentId, item)
          : null,
      onLongPress: open && item.settleable
          ? () => stopRemindingShelved(context, ref, agentId, item)
          : null,
      borderRadius: AppRadius.cardBorder,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: resolved
              ? success.withValues(alpha: 0.05)
              : scheme.surfaceContainerHighest.withValues(alpha: 0.3),
          borderRadius: AppRadius.cardBorder,
          border: Border.all(
              color: resolved
                  ? success.withValues(alpha: 0.3)
                  : scheme.outlineVariant),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      if (resolved) ...[
                        Icon(LucideIcons.check, size: 14, color: success),
                        const SizedBox(width: 4),
                      ],
                      Expanded(
                          child: Text(item.topic, style: AppTheme.readerBody(context))),
                    ],
                  ),
                  if (item.context.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(item.context,
                        style:
                            theme.textTheme.bodySmall?.copyWith(color: scheme.outline)),
                  ],
                  const SizedBox(height: 4),
                  Text(
                    resolved
                        ? l.diaryShelvedResolved
                        : l.diaryShelvedSince(item.since, item.daysOpen),
                    style: theme.textTheme.labelSmall?.copyWith(color: scheme.outline),
                  ),
                ],
              ),
            ),
            if (item.session.isNotEmpty) ...[
              const SizedBox(width: 8),
              _SeqChip(session: item.session, seq: item.seq),
            ],
          ],
        ),
      ),
    );
  }
}

class _ThemeCard extends StatelessWidget {
  const _ThemeCard({required this.item});

  final DiaryTheme item;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        borderRadius: AppRadius.cardBorder,
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(item.title, style: theme.textTheme.titleSmall),
          if (item.summary.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(item.summary,
                style: AppTheme.readerBody(context, color: scheme.outline)),
          ],
          if (item.points.isNotEmpty)
            for (final p in item.points)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text('· $p', style: AppTheme.readerBody(context)),
              ),
          if (item.segments.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                // #seq chips deep-link the transcript to the segment's
                // first message (chatSessionRoute builds the shape).
                for (final seg in item.segments.take(6))
                  _SeqChip(session: seg.session, seq: seg.start, end: seg.end),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
