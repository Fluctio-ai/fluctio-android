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
/// Phone with a day open, both live in ONE scroll view ([_DayScrollView]):
/// the calendar is a pinned, collapsible header whose scroll offset 0 is
/// "expanded", so folding and unfolding ride the finger. The earlier
/// threshold-triggered AnimatedSize fold read as stuck-then-snapped
/// (user report 2026-12-05).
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

  /// The open day's calendar is fully folded to its week (phone reading
  /// mode). Reported by [_DayScrollView] from its scroll offset; the page
  /// only routes gestures on it — horizontal day flings take over from
  /// the drawer gesture once the reader scrolled into reading mode.
  bool _folded = false;

  @override
  void initState() {
    super.initState();
    // Deep-linked day (card-source jump): land on its month with it open.
    final initial = widget.initialDate;
    final d = initial == null ? null : DateTime.tryParse('${initial}T00:00:00');
    if (d != null) {
      _month = DateTime(d.year, d.month, 1);
      _genDate = _ymd(d);
      _selected = _genDate;
    }
  }

  void _shiftMonth(int delta) => setState(() {
        _month = DateTime(_month.year, _month.month + delta, 1);
        _selected = null;
        _folded = false;
      });

  /// Fling left/right inside the open day = next/previous day (calendar
  /// convention: right = back a day), clamped at today. The month view
  /// follows across month boundaries so the heat calendar stays in sync.
  void _shiftDay(int deltaDays) {
    final s = _selected;
    if (s == null) return;
    final d = DateTime.parse('$s 00:00:00').add(Duration(days: deltaDays));
    final today = DateTime.parse('${_todayCST()} 00:00:00');
    if (d.isAfter(today)) return;
    setState(() {
      _genDate = _ymd(d);
      _selected = _genDate;
      _month = DateTime(d.year, d.month, 1);
    });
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

    void openDay(String date) => setState(() {
          _genDate = date;
          _selected = date;
          _folded = false;
        });

    // The head at [foldProgress]: 0 = month grid (the list layout, and
    // the day view at rest), 1 = folded to the open day's week.
    Widget calendarHead(double foldProgress) => _CalendarHead(
          month: _month,
          byDate: byDate,
          selected: _selected ?? _genDate,
          foldProgress: foldProgress,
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
        // Phone reading mode: one scroll view, the calendar its folding
        // head. Day flings (left = next day, right = previous) own the
        // horizontal space only once the calendar folded to its week;
        // expanded, swipe-right keeps the drawer (drawerFling below).
        ? HorizontalFlingDetector(
            onFlingLeft: _folded ? () => _shiftDay(1) : null,
            onFlingRight: _folded ? () => _shiftDay(-1) : null,
            child: _DayScrollView(
              agentId: agentId,
              month: _month,
              date: _selected!,
              headBuilder: calendarHead,
              onFoldChanged: (folded) {
                if (folded != _folded) setState(() => _folded = folded);
              },
              onClose: () => setState(() {
                _selected = null;
                _folded = false;
              }),
            ),
          )
        // Every other state: the fixed head above a swap area (the
        // month list on the phone; the list column on wide layouts).
        : Column(
            children: [
              calendarHead(0),
              Divider(height: 1, color: dayColor),
              Expanded(child: monthArea()),
            ],
          );

    // MasterDetailScaffold renders BOTH layouts: wide = list|detail with
    // the selected day docked right; phone = the list alone (the day
    // view already lives inside `listPane` above).
    return MasterDetailScaffold(
      appBar: AppBar(
          leading: ShellDrawerButton.adaptive(context),
          title: Text(l.kbDiary)),
      drawerFling: !dayOpen || !_folded,
      placeholderIcon: LucideIcons.calendarDays,
      placeholderText: l.kbSelectToView,
      listPane: listPane,
      detail: !split || !dayOpen
          ? null
          : _DayPane(agentId: agentId, date: _selected!, onClose: () => setState(() => _selected = null)),
    );
  }
}

// ---- collapsing head geometry ----
// One owner for the numbers the head is DRAWN with and the extents its
// sliver is LAID OUT with — the two must agree or the head clips.
const double _cellH = 38; // one calendar week row
const double _navH = 48; // month nav row
const double _generateH = 44; // date chip + generate button row
const double _headTopPad = 8;
const double _dividerH = 1;

/// Week rows in [month]'s Monday-first grid (4–6).
int _weekRows(DateTime month) {
  final leading = DateTime(month.year, month.month, 1).weekday - 1;
  final daysInMonth = DateTime(month.year, month.month + 1, 0).day;
  return (leading + daysInMonth + 6) ~/ 7;
}

/// The weekday-label row's height: its text under the ambient font tier
/// plus the 4+4 vertical padding around it.
double _dowsHeight(BuildContext context) {
  final style = Theme.of(context).textTheme.labelSmall;
  final painter = TextPainter(
    text: TextSpan(
        text: weekdayShortLabels(Localizations.localeOf(context).languageCode).first,
        style: style),
    textDirection: Directionality.of(context),
    textScaler: MediaQuery.textScalerOf(context),
    maxLines: 1,
  )..layout();
  final height = painter.height;
  painter.dispose();
  return height + 8;
}

/// (min, max) extent of the collapsing head: what survives the fold —
/// nav + labels + the open day's week + divider — and the full month
/// with the generate row and its breathing room below.
(double, double) _headExtents({required double dowsHeight, required int rows}) {
  final card = 2 /* border */ + 8 /* padding */ + dowsHeight;
  final min = _headTopPad + _navH + card + _cellH + _dividerH;
  return (min, min + (rows - 1) * _cellH + 6 + _generateH + 8);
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

/// Month nav + heat calendar + generate row: the fixed head of the list
/// layout, and the content of the collapsing head on the phone day view
/// (drawn at full size there — the pinned sliver clips it bottom-up).
class _CalendarHead extends StatelessWidget {
  const _CalendarHead({
    required this.month,
    required this.byDate,
    required this.selected,
    required this.foldProgress,
    required this.onShiftMonth,
    required this.onTapDay,
    required this.generateRow,
  });

  final DateTime month;
  final Map<String, DailyDiary> byDate;
  final String selected;
  final double foldProgress;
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
              foldProgress: foldProgress,
              onTapDay: onTapDay,
            ),
            const SizedBox(height: 6),
            generateRow,
          ],
        ),
      );
}

/// One month as a 7-column heatmap: shade = themes + blindspots carried
/// that day (diary-view.tsx thresholds). Red frame = generated but empty
/// (no summaries); faded = never generated; 30% = future (no diary yet).
class _HeatCalendar extends StatelessWidget {
  const _HeatCalendar({
    required this.month,
    required this.byDate,
    required this.selected,
    required this.onTapDay,
    this.foldProgress = 0,
  });

  final DateTime month;
  final Map<String, DailyDiary> byDate;
  final String selected;
  final ValueChanged<String> onTapDay;

  /// 0 = month grid, 1 = folded to the open day's week. The head clips
  /// bottom-up while it collapses on its own; this only drives the
  /// crossfade of the FIRST row into the open day's week, so the row
  /// that survives the fold is the week being read.
  final double foldProgress;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l = AppLocalizations.of(context)!;
    final today = _todayCST();
    final dows = weekdayShortLabels(l.localeName); // Monday-first
    final daysInMonth = DateTime(month.year, month.month + 1, 0).day;
    // weekday: Mon=1..Sun=7 → leading blanks for a Monday-first grid.
    final leading = DateTime(month.year, month.month, 1).weekday - 1;

    Widget cell(int day) {
      final date = _ymd(DateTime(month.year, month.month, day));
      final dia = byDate[date];
      final future = date.compareTo(today) > 0;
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

    // Which grid row the open day sits in. Over the second half of the
    // collapse the surviving first row crossfades into the open day's
    // week — unless it already IS that week.
    final sel = DateTime.tryParse('${selected}T00:00:00');
    var selWeek = 0;
    if (sel != null && sel.year == month.year && sel.month == month.month) {
      selWeek = (sel.day - 1 + leading) ~/ 7;
    }
    final fade = selWeek == 0 ? 0.0 : ((foldProgress - 0.5) * 2).clamp(0.0, 1.0);

    return Container(
      decoration: BoxDecoration(
        borderRadius: AppRadius.cardBorder,
        border: Border.all(color: theme.colorScheme.outlineVariant),
      ),
      clipBehavior: Clip.antiAlias,
      padding: const EdgeInsets.all(4),
      child: Column(
        children: [
          Row(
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
          ),
          if (fade <= 0)
            weekRow(0)
          else
            Stack(
              children: [
                Opacity(opacity: 1 - fade, child: weekRow(0)),
                Positioned.fill(
                  child: Opacity(opacity: fade, child: _foldedWeek(context, cell)),
                ),
              ],
            ),
          for (var w = 1; w < weeks; w++) weekRow(w),
        ],
      ),
    );
  }

  /// The folded row: the open day's Monday-first week. Days outside
  /// [month] render as empty slots (the shared cell() maps its day
  /// number onto this month only); the selected day itself is always in
  /// month, so the fold never hides it.
  Widget _foldedWeek(BuildContext context, Widget Function(int day) cell) {
    final sel = DateTime.tryParse('${selected}T00:00:00');
    if (sel == null) return const SizedBox.shrink();
    final weekStart = DateTime(sel.year, sel.month, sel.day)
        .subtract(Duration(days: (sel.weekday + 6) % 7));
    return Row(
      children: [
        for (var i = 0; i < 7; i++)
          Expanded(
            child: DateTime(weekStart.year, weekStart.month, weekStart.day + i).month != month.month
                ? const SizedBox(height: _cellH)
                : cell(DateTime(weekStart.year, weekStart.month, weekStart.day + i).day),
          ),
      ],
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

/// The collapsing calendar head of the phone day view. Drawn at full
/// size on every frame; the pinned sliver clips it bottom-up as the
/// reader scrolls. No `snap` — the view settles it itself
/// ([_DayScrollViewState._onScroll]).
class _CollapsingHeadDelegate extends SliverPersistentHeaderDelegate {
  const _CollapsingHeadDelegate({
    required this.minExtent,
    required this.maxExtent,
    required this.headBuilder,
  });

  @override
  final double minExtent;
  @override
  final double maxExtent;
  final Widget Function(double foldProgress) headBuilder;

  @override
  Widget build(BuildContext context, double shrinkOffset, bool overlapsContent) {
    final range = maxExtent - minExtent;
    final progress = range <= 0 ? 0.0 : (shrinkOffset / range).clamp(0.0, 1.0);
    // The pinned head paints OVER the day content scrolling beneath it —
    // without an opaque ground the text reads through the calendar.
    return ColoredBox(
      color: Theme.of(context).scaffoldBackgroundColor,
      child: Column(
        children: [
          Expanded(
            // The head keeps its FULL height at every progress; this box
            // shrinks with the sliver and clips it bottom-up. Squeezing the
            // head instead would overflow its column mid-fold.
            child: ClipRect(
              child: OverflowBox(
                alignment: Alignment.topCenter,
                minHeight: maxExtent - _dividerH,
                maxHeight: maxExtent - _dividerH,
                child: headBuilder(progress),
              ),
            ),
          ),
          Divider(height: _dividerH, color: Theme.of(context).colorScheme.outlineVariant),
        ],
      ),
    );
  }

  @override
  bool shouldRebuild(covariant _CollapsingHeadDelegate oldDelegate) => true;
}

/// A fixed-height pinned strip (the day bar).
class _FixedHeaderDelegate extends SliverPersistentHeaderDelegate {
  const _FixedHeaderDelegate({required this.height, required this.child});

  final double height;
  final Widget child;

  @override
  double get minExtent => height;

  @override
  double get maxExtent => height;

  @override
  Widget build(BuildContext context, double shrinkOffset, bool overlapsContent) =>
      // Pinned too — opaque ground so the day content can't read through
      // the bar while it scrolls underneath.
      ColoredBox(color: Theme.of(context).scaffoldBackgroundColor, child: child);

  @override
  bool shouldRebuild(covariant _FixedHeaderDelegate oldDelegate) => true;
}

/// Phone reading mode: ONE scroll view holding the collapsing calendar,
/// the day's bar and the day's content. Scroll offset 0 is "calendar
/// expanded", so folding and unfolding track the finger; released
/// between the two rests, the head settles to the nearer one.
class _DayScrollView extends ConsumerStatefulWidget {
  const _DayScrollView({
    required this.agentId,
    required this.month,
    required this.date,
    required this.headBuilder,
    required this.onFoldChanged,
    required this.onClose,
  });

  final String agentId;
  final DateTime month;
  final String date;

  /// Draws the calendar head at a fold progress (0 = month grid,
  /// 1 = folded to the open day's week).
  final Widget Function(double foldProgress) headBuilder;

  /// True once the calendar is fully folded; the page routes the
  /// horizontal day flings and the drawer gesture on it.
  final ValueChanged<bool> onFoldChanged;

  /// Back to the month list — run once the calendar has expanded again.
  final VoidCallback onClose;

  @override
  ConsumerState<_DayScrollView> createState() => _DayScrollViewState();
}

class _DayScrollViewState extends ConsumerState<_DayScrollView> {
  final _scroll = ScrollController();
  bool _folded = false;

  /// The head's extents, refreshed each build — [range] is what the
  /// scroll offset traverses between "expanded" and "folded".
  double _headMin = 0;
  double _headMax = 0;
  double get _range => _headMax - _headMin;

  @override
  void initState() {
    super.initState();
    // A fresh view always starts expanded; tell the page after this
    // frame (its setState can't run while the tree is building).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.onFoldChanged(false);
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  bool _onScroll(ScrollNotification n) {
    if (n.depth != 0) return false;
    final p = n.metrics.pixels;
    if (n is ScrollUpdateNotification) {
      final folded = p >= _range - 0.5;
      if (folded != _folded) {
        _folded = folded;
        widget.onFoldChanged(folded);
      }
    } else if (n is ScrollEndNotification && _scroll.hasClients) {
      // Released between the two rests: settle to the nearer one. Only
      // this tail animates — the whole drag tracked the finger. The
      // activity that just ended still owns the position while this
      // notification dispatches (a synchronous animateTo gets disposed
      // before it moves), so start it one frame later.
      if (p > 0.5 && p < _range - 0.5) {
        final to = p >= _range / 2 ? _range : 0.0;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted ||
              !_scroll.hasClients ||
              _scroll.position.isScrollingNotifier.value) {
            return;
          }
          _settle(to);
        });
      }
    }
    return false;
  }

  Future<void> _settle(double to) => _scroll.animateTo(
        to,
        duration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
      );

  /// Back to the list: expand the calendar first, or the head would snap
  /// open when the fixed-height layout replaces this view.
  Future<void> _close() async {
    if (_scroll.hasClients && _scroll.offset > 0.5) await _settle(0);
    if (mounted) widget.onClose();
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final entry = ref.watch(diaryEntryProvider((widget.agentId, widget.date)));
    final localGen = ref
        .watch(diaryGeneratingProvider.select((s) => s.contains(widget.date)));

    final d = entry.value;
    final generating = localGen || (d?.generating ?? false);
    final regenDisabled = generating || (d != null && !d.generating && d.isEmptyDay);

    // The sliver needs the extents before layout — they come from the
    // same constants the head is drawn with.
    final (minExtent, maxExtent) = _headExtents(
        dowsHeight: _dowsHeight(context), rows: _weekRows(widget.month));
    _headMin = minExtent;
    _headMax = maxExtent;

    // The skeleton's lines go straight into this scroll view — the
    // scrollable SkeletonProse can't (a viewport has no intrinsic size).
    final (Widget body, bool fill) = entry.when<(Widget, bool)>(
          loading: () => (
            const Padding(
                padding: EdgeInsets.all(16), child: SkeletonProseLines()),
            false
          ),
          error: (e, _) => (ErrorPane(message: l.chatHistoryError), true),
          data: (day) => (
            _dayBody(context,
                agentId: widget.agentId, generating: generating, d: day),
            false
          ),
        );

    return NotificationListener<ScrollNotification>(
      onNotification: _onScroll,
      child: RefreshIndicator(
        // Pull-to-refresh only arms at scroll offset 0, i.e. with the
        // calendar fully expanded: a pull from the folded state unfolds
        // it first, and only pulling on past that refreshes.
        onRefresh: () =>
            ref.refresh(diaryEntryProvider((widget.agentId, widget.date)).future),
        child: CustomScrollView(
          controller: _scroll,
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            SliverPersistentHeader(
              pinned: true,
              delegate: _CollapsingHeadDelegate(
                minExtent: minExtent,
                maxExtent: maxExtent,
                headBuilder: widget.headBuilder,
              ),
            ),
            SliverPersistentHeader(
              pinned: true,
              delegate: _FixedHeaderDelegate(
                height: 44,
                child: _DayBar(
                  date: widget.date,
                  generating: generating,
                  regenDisabled: regenDisabled,
                  onBack: _close,
                  onRegenerate: () => ref
                      .read(diaryGeneratingProvider.notifier)
                      .start(widget.agentId, widget.date),
                ),
              ),
            ),
            if (fill)
              // Centered in whatever room the pinned headers left.
              SliverFillRemaining(hasScrollBody: false, child: body)
            else
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
                sliver: SliverToBoxAdapter(child: body),
              ),
          ],
        ),
      ),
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
  });

  final String date;
  final bool generating;
  final bool regenDisabled;
  final VoidCallback onBack;
  final VoidCallback onRegenerate;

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
            IconButton(
              visualDensity: VisualDensity.compact,
              tooltip: l.kbViewList,
              onPressed: onBack,
              icon: const Icon(LucideIcons.arrowLeft, size: 18),
            ),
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
