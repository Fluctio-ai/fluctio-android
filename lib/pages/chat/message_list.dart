import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../api/api_client.dart';
import '../../auth/auth_controller.dart';
import '../../chat/chat_controller.dart';
import '../../chat/chat_engine.dart';
import '../../chat/channel_mark.dart';
import '../../chat/markdown.dart';
import '../../chat/produced_files.dart';
import '../../chat/reply_options.dart';
import '../../l10n/app_localizations.dart';
import '../../theme/app_theme.dart';
import '../../ui/app_fab.dart';
import '../../ui/load_states.dart';
import '../../ui/row_actions_menu.dart';
import '../../util/dates.dart';
import 'typing_dots.dart';
import '../../theme/font_scale.dart';
import '../../theme/tokens.dart';
import '../../files/file_preview.dart';
import '../../files/agent_files.dart';
import '../../files/workspace_files.dart';
import '../../webview/web_container.dart';
import 'chat_image.dart';
import 'image_viewer.dart';
import 'workspace_panel.dart';

/// Reverse transcript list: newest pinned at the bottom, the older page
/// fetched on approach to the top (reverse list — maxScrollExtent is the
/// oldest end). Rendering mirrors the web chat: assistant messages are
/// bare markdown (no bubble), user messages are right-aligned tinted
/// bubbles. Entries animate in with the 160ms rise+fade entrance from
/// the design tokens (reduced-motion → pure fade).
class MessageList extends ConsumerStatefulWidget {
  const MessageList(
      {super.key,
      required this.state,
      this.jumpSeq,
      this.onResend,
      this.scrollToTop});

  final ChatUiState state;

  /// #seq-N anchor (diary deep links): pull older history until covered,
  /// then scroll the target entry into view. Consumed once per element
  /// (the list is keyed by session, so a session switch restarts it).
  final int? jumpSeq;

  /// "重发" on a user turn (contract §5 rewind): the page refills the
  /// composer with that turn and arms the rewind. null hides the entry —
  /// the gateway doesn't implement rewind, or the session is read-only.
  final ValueChanged<UserEntry>? onResend;

  /// Title-tap "back to top" signal (WeChat parity): the chat page bumps
  /// the value on every header-title tap; each bump rolls the transcript
  /// to the oldest end of the CURRENTLY loaded list — no fetches on the
  /// way. null (dashboard branch) simply has nothing to listen to.
  final ValueNotifier<int>? scrollToTop;

  @override
  ConsumerState<MessageList> createState() => _MessageListState();
}

class _MessageListState extends ConsumerState<MessageList> {
  final Set<String> _animated = {};
  final ScrollController _scroll = ScrollController();
  bool _awayFromBottom = false;

  // ---- pull-for-latest state ----
  /// Accumulated underscroll at the newest end (reverse list: the min
  /// extent is the bottom). A silent accumulator — the pill only
  /// consumes the boolean thresholds below, so it never enters setState
  /// and overscroll notifications stay allocation-free.
  double _pullPx = 0;
  bool _pullShown = false;
  bool _refreshing = false;
  /// One refresh per drag: set on fire, cleared only when the drag ends,
  /// so holding the overscroll past the trigger can't re-arm mid-refresh.
  bool _pullFired = false;
  static const _pullShowPx = 8.0;
  static const _pullTrigger = 72.0;

  void _refreshLatest() {
    setState(() => _refreshing = true);
    HapticFeedback.lightImpact();
    ref.read(chatStoreProvider.notifier).refreshLatest().whenComplete(() {
      if (mounted) setState(() => _refreshing = false);
    });
  }

  // ---- seq deep-link jump state ----
  int? _pendingSeq;
  int? _targetI; // reverse-list index of the anchor entry
  BuildContext? _anchor;
  int? _builtMinI, _builtMaxI; // reverse-index range the itemBuilder covered

  // ---- title double-tap back-to-top ----
  int _scrollToTopSeen = 0;
  bool _rollingToTop = false;
  // Newest double-tap wins: a fresh tap bumps the generation and stale
  // rolls exit at their next checkpoints.
  int _rollGen = 0;
  /// Offset where the last completed roll-to-top LANDED. This anchor is
  /// the sequence-driven flip gate for the NEXT double-tap — deliberately
  /// NOT proximity to maxScrollExtent: that extent is an estimate that
  /// drifts after settling, which read the parked-at-top state as "not at
  /// the oldest" and turned the second tap into a silent no-op. A drag
  /// away from the anchor clears the gate by distance, re-arming roll.
  double? _rollAnchor;

  @override
  void initState() {
    super.initState();
    final seq = widget.jumpSeq;
    if (seq != null && seq > 0) {
      _pendingSeq = seq;
      _runSeqJump();
    }
    widget.scrollToTop?.addListener(_onScrollToTopSignal);
  }

  @override
  void didUpdateWidget(covariant MessageList old) {
    super.didUpdateWidget(old);
    if (widget.scrollToTop != old.scrollToTop) {
      old.scrollToTop?.removeListener(_onScrollToTopSignal);
      widget.scrollToTop?.addListener(_onScrollToTopSignal);
    }
  }

  void _onScrollToTopSignal() {
    final v = widget.scrollToTop?.value ?? 0;
    if (v > _scrollToTopSeen) {
      _scrollToTopSeen = v;
      _rollToTop();
    }
  }

  /// Title double-tap "back to top", sequence-driven, two distinct
  /// triggers that only share the loadMore call:
  /// - Trigger A (drag): scrolling near the oldest end paginates — the
  ///   NotificationListener below, unchanged.
  /// - Trigger B (double-tap): a state machine, NOT a position probe.
  ///   Tap 1 rolls to the oldest loaded entry and records WHERE it
  ///   landed (_rollAnchor). While still parked on that anchor, the next
  ///   tap flips ONE older page and rolls across it, re-anchoring. Any
  ///   drag away from the anchor re-arms roll for the following tap.
  /// Diagnostic tracing is debug-build-only (kDebugMode).
  Future<void> _rollToTop() async {
    final gen = ++_rollGen;
    if (!mounted || !_scroll.hasClients) return;
    _rollingToTop = true;
    try {
      final anchor = _rollAnchor;
      final flipping =
          anchor != null && (_scroll.offset - anchor).abs() < 24;
      if (kDebugMode) {
        debugPrint('scrolltop: gen=$gen offset=${_scroll.offset} '
            'max=${_scroll.position.maxScrollExtent} '
            'anchor=$anchor flipping=$flipping');
      }
      if (!flipping) {
        var prev = _scroll.offset;
        for (var hop = 0; hop < 30; hop++) {
          if (gen != _rollGen || !mounted || !_scroll.hasClients) return;
          final target = _scroll.position.maxScrollExtent;
          if (_scroll.offset >= target - 2) {
            _rollAnchor = _scroll.offset;
            if (kDebugMode) {
              debugPrint('scrolltop: settled at ${_scroll.offset}');
            }
            return;
          }
          await _scroll.animateTo(target,
              duration: const Duration(milliseconds: 320),
              curve: Curves.easeOutCubic);
          if (gen != _rollGen || !mounted || !_scroll.hasClients) return;
          if (_scroll.offset < prev - 1) return; // user took over mid-roll
          prev = _scroll.offset;
        }
        return; // hops exhausted mid-way — next tap re-rolls (no anchor)
      }
      final entriesBefore =
          ref.read(chatStoreProvider).active?.entries.length ?? 0;
      // Trigger B's page flip: an explicit loadMore, independent of the
      // scroll-position gate (which stays suppressed while we roll).
      await ref.read(chatStoreProvider.notifier).loadMore();
      if (gen != _rollGen || !mounted || !_scroll.hasClients) return;
      final entriesAfter =
          ref.read(chatStoreProvider).active?.entries.length ?? 0;
      if (kDebugMode) {
        debugPrint('scrolltop: flipped $entriesBefore -> $entriesAfter');
      }
      if (entriesAfter == entriesBefore) return; // exhausted / failed
      // One frame for the inserted page's layout estimate, then roll
      // hop-by-hop — each hop re-reads the extent so newly built rows
      // keep extending the target until it settles.
      await WidgetsBinding.instance.endOfFrame;
      if (gen != _rollGen || !mounted || !_scroll.hasClients) return;
      var prev = _scroll.offset;
      for (var hop = 0; hop < 30; hop++) {
        if (gen != _rollGen || !mounted || !_scroll.hasClients) return;
        final target = _scroll.position.maxScrollExtent;
        if (_scroll.offset >= target - 2) {
          _rollAnchor = _scroll.offset;
          if (kDebugMode) {
            debugPrint('scrolltop: post-flip settled at ${_scroll.offset}');
          }
          return;
        }
        await _scroll.animateTo(target,
            duration: const Duration(milliseconds: 320),
            curve: Curves.easeOutCubic);
        if (gen != _rollGen || !mounted || !_scroll.hasClients) return;
        if (_scroll.offset < prev - 1) return; // user took over mid-roll
        prev = _scroll.offset;
      }
      _rollAnchor = _scroll.offset;
    } finally {
      if (gen == _rollGen) _rollingToTop = false;
    }
  }

  /// Deep-link landing (#seq-N). Three phases: cover (page older history
  /// until an entry with seq >= target loads), coarse-jump the reverse
  /// list by an estimated entry height, then let the itemBuilder anchor
  /// registration snap exactly via [Scrollable.ensureVisible]. Bail-out
  /// everywhere is quiet — the coarse position (or the newest end) is
  /// still a sane landing.
  Future<void> _runSeqJump() async {
    final seq = _pendingSeq!;
    // Phase 1 — cover. loadMore is engine-guarded against re-entry.
    // Coverage is cursor-based, NOT "any loaded entry has seq >= target":
    // the newest page always satisfies that (diary targets typically sit
    // many pages below the loaded window), which skipped the walk entirely
    // and landed on the oldest loaded row instead. earliestSeq is the
    // oldest seq the server actually returned and pages tile the archive
    // contiguously, so earliestSeq <= target means the target's row range
    // has been fetched (if the exact row was filtered server-side, phase
    // 2 lands on the nearest surviving entry).
    final deadline = DateTime.now().add(const Duration(seconds: 20));
    while (mounted && DateTime.now().isBefore(deadline)) {
      final s = widget.state;
      if (!s.historyLoading) {
        final earliest = s.earliestSeq;
        if (earliest != null && earliest <= seq) break; // covered
        if (!s.historyHasMore) break; // archive exhausted — closest end wins
        ref.read(chatStoreProvider.notifier).loadMore();
      }
      await Future<void>.delayed(const Duration(milliseconds: 150));
    }
    if (!mounted || _pendingSeq == null || !_scroll.hasClients) return;
    // Phase 2 — coarse jump. Reverse list: offset grows toward the older
    // end, so the anchor sits (len-1-idx) average-heights from the
    // newest end. Estimation misses are corrected in phase 3.
    final s = widget.state;
    final idx = s.entries.indexWhere((e) => (e.seq ?? -1) >= seq);
    if (idx < 0) {
      _pendingSeq = null; // uncovered (offline cache / seq past the end)
      return;
    }
    _targetI = s.entries.length - 1 - idx;
    _builtMinI = _builtMaxI = null;
    _scroll.jumpTo((((s.entries.length - 1 - idx) * 240.0))
        .clamp(0.0, _scroll.position.maxScrollExtent));
    // Phase 3 — snap. The anchor registers when the target item builds;
    // otherwise step toward the target by the estimated remaining
    // distance (same 240px/entry constant as the coarse jump), measuring
    // a FRESH built range each attempt — the running min/max across all
    // passes is polluted by the initial viewport and would misjudge the
    // direction. A few attempts, then settle on wherever we landed.
    for (var attempt = 0; attempt < 3 && mounted && _anchor == null; attempt++) {
      await Future<void>.delayed(const Duration(milliseconds: 150));
      if (_anchor != null || !mounted || !_scroll.hasClients) break;
      final minI = _builtMinI, maxI = _builtMaxI, targetI = _targetI;
      _builtMinI = _builtMaxI = null; // next pass re-measures
      if (minI == null || maxI == null || targetI == null) continue;
      if (targetI > maxI) {
        _scroll.jumpTo((_scroll.offset + (targetI - maxI) * 240.0)
            .clamp(0.0, _scroll.position.maxScrollExtent));
      } else if (targetI < minI) {
        _scroll.jumpTo((_scroll.offset - (minI - targetI) * 240.0)
            .clamp(0.0, _scroll.position.maxScrollExtent));
      } else {
        break;
      }
    }
  }

  /// Called from itemBuilder: the target entry rendered — snap it into
  /// view once this frame settles (alignment 0.25 keeps a bit of leading
  /// context visible above the anchor).
  void _registerAnchor(BuildContext ctx) {
    _anchor = ctx;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final anchor = _anchor;
      if (anchor != null && anchor.mounted) {
        Scrollable.ensureVisible(anchor,
            duration: const Duration(milliseconds: 200), alignment: 0.25);
      }
    });
  }

  @override
  void dispose() {
    widget.scrollToTop?.removeListener(_onScrollToTopSignal);
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    if (widget.state.historyLoading) {
      return const SkeletonListView(itemCount: 5, leading: false);
    }
    if (widget.state.entries.isEmpty && !widget.state.turnActive) {
      return _EmptyTranscript(l: l);
    }
    final notifier = ref.read(chatStoreProvider.notifier);

    // Day dividers (web chat-screen.tsx:2757 parity): a pill precedes the
    // first user/assistant entry of each new calendar day. Notices and
    // tool cards carry no conversation timestamp — they neither trigger a
    // divider nor reset the day cursor. Precomputed as a set of entries
    // indices; itemBuilder just probes it (itemCount stays 1:1, so the
    // seq-jump index mapping is untouched).
    final dayDividers = <int>{};
    int? lastDay;
    for (var idx = 0; idx < widget.state.entries.length; idx++) {
      final ts = switch (widget.state.entries[idx]) {
        UserEntry e => e.ts,
        AssistantEntry e => e.ts,
        _ => 0,
      };
      if (ts <= 0) continue;
      final d = DateTime.fromMillisecondsSinceEpoch(ts);
      final day = d.year * 10000 + d.month * 100 + d.day;
      if (lastDay != null && day != lastDay) dayDividers.add(idx);
      lastDay = day;
    }

    // Tool groups (web ToolRoundsBundle parity, chat-screen.tsx:3638): a
    // maximal run of consecutive tool entries renders as ONE collapsible
    // card — a long ReAct turn must not carpet the transcript with
    // per-call boxes. Runs of a single entry keep the flat per-call card
    // (the extra layer only shows up when it earns its keep). Mapped by
    // entry index; itemCount stays 1:1 with entries so the seq-jump
    // index mapping is untouched (non-first members render nothing).
    final toolGroups = <int, List<ToolEntry>>{};
    {
      var idx = 0;
      final entries = widget.state.entries;
      while (idx < entries.length) {
        if (entries[idx] is! ToolEntry) {
          idx++;
          continue;
        }
        var end = idx;
        while (end < entries.length && entries[end] is ToolEntry) {
          end++;
        }
        if (end - idx >= 2) {
          final group = entries.sublist(idx, end).cast<ToolEntry>();
          for (var k = idx; k < end; k++) {
            toolGroups[k] = group;
          }
        }
        idx = end;
      }
    }

    // Quick-reply staleness is ONE fact per build, not a per-row
    // predicate (each row probing the list tail would rescan it per
    // streaming rebuild): the latest user entry's index. Any assistant
    // entry before it belongs to an earlier turn, so its option chips
    // must not fire — worst case, tapping an old chip mid-turn would
    // STEER the new, unrelated turn with a stale label (user call
    // 2026-11-23). Same-turn mid-text chips (index > lastUserIdx)
    // stay live (their tap = steer, by design).
    final lastUserIdx =
        widget.state.entries.lastIndexWhere((e) => e is UserEntry);

    return Stack(
      children: [
        NotificationListener<ScrollNotification>(
          onNotification: (n) {
            // !_rollingToTop: the title-tap roll rides the max extent by
            // design — paginating on the way would turn "top of the
            // loaded list" into "load the entire archive" hop after hop.
            if (n.depth == 0 &&
                !_rollingToTop &&
                n.metrics.pixels > n.metrics.maxScrollExtent - 400) {
              notifier.loadMore();
            }
            // Reverse list: offset 0 is the newest message; past ~2
            // screens up the jump-to-latest pill appears (ticket 14).
            if (n.depth == 0 && n.metrics.axis == Axis.vertical) {
              final away = n.metrics.pixels > 600;
              if (away != _awayFromBottom) setState(() => _awayFromBottom = away);
            }
            // Pull-for-latest: at the newest end (min extent, bottom),
            // swiping up past the edge accumulates overscroll; past the
            // trigger it re-anchors the stream and re-syncs the
            // transcript (once per drag). Same flip-only-setState shape
            // as the away-from-bottom tracking above — the accumulator
            // itself never triggers a rebuild. The newest-end gate keys
            // on pixels-at-min, NOT the overscroll sign: when the
            // transcript is shorter than the viewport the under-scroll
            // direction is ambiguous and the notification can arrive
            // with either sign.
            if (n is OverscrollNotification &&
                n.depth == 0 &&
                n.metrics.axis == Axis.vertical &&
                n.overscroll != 0 &&
                n.metrics.pixels <= n.metrics.minScrollExtent + 1 &&
                !_refreshing &&
                !_pullFired) {
              _pullPx += n.overscroll.abs();
              if (_pullPx >= _pullTrigger) {
                _pullPx = 0;
                _pullFired = true;
                _refreshLatest();
              }
              final shown = _pullPx > _pullShowPx;
              if (shown != _pullShown) setState(() => _pullShown = shown);
            }
            if (n is ScrollEndNotification && n.depth == 0) {
              _pullPx = 0;
              _pullFired = false;
              if (_pullShown) setState(() => _pullShown = false);
            }
            return false;
          },
          child: ListView.builder(
            reverse: true,
            controller: _scroll,
            // Web transcript rhythm: space-y-3 (12px) between turns.
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
        itemCount: widget.state.entries.length + (widget.state.loadMoreRunning ? 1 : 0),
        itemBuilder: (context, i) {
          if (widget.state.loadMoreRunning && i == widget.state.entries.length) {
            return const Padding(
              padding: EdgeInsets.symmetric(vertical: 12),
              child: Center(
                child: SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
            );
          }
          final entryIndex = widget.state.entries.length - 1 - i;
          final entry = widget.state.entries[entryIndex];
          _builtMinI = _builtMinI == null ? i : _builtMinI! < i ? _builtMinI : i;
          _builtMaxI = _builtMaxI == null ? i : _builtMaxI! > i ? _builtMaxI : i;
          if (_pendingSeq != null && i == _targetI && _anchor == null) {
            _registerAnchor(context);
          }
          final showRegenerate =
              entry is AssistantEntry && i == 0 && !widget.state.turnActive;
          // Resend (in-place rewind, contract §5): any settled user turn
          // the gateway may cut — never a pending steer echo, a failed
          // bubble (it carries its own retry), or a fork-inherited turn
          // (seq<0 lives in the parent's archive).
          final canResend = widget.onResend != null &&
              entry is UserEntry &&
              !entry.pendingSteer &&
              !entry.failed &&
              (entry.seq ?? 0) >= 0 &&
              !widget.state.turnActive;
          final optionsStale =
              entry is AssistantEntry && entryIndex < lastUserIdx;
          final group = toolGroups[entryIndex];
          Widget row = switch (entry) {
            UserEntry() => _UserBubble(entry: entry),
            AssistantEntry() => _AssistantBubble(
                entry: entry,
                isLast: i == 0,
                optionsStale: optionsStale,
              ),
            // Grouped tools render once at the run's first entry; the
            // remaining members are zero-height placeholders that keep
            // the reverse-list indices aligned (seq-jump anchors, day
            // dividers).
            ToolEntry() => group == null
                ? _ToolCard(entry: entry)
                : entry.key == group.first.key
                    ? _ToolGroupCard(tools: group, open: widget.state.openToolGroups.contains(group.first.key))
                    : const SizedBox.shrink(),
            NoticeEntry() => _NoticeChip(entry: entry),
            AuthPromptEntry() => _AuthCard(entry: entry),
          };
          // The entry itself is always day-owning here (see dayDividers).
          if (dayDividers.contains(entryIndex)) {
            final ts = switch (entry) {
              UserEntry(:final ts) => ts,
              AssistantEntry(:final ts) => ts,
              _ => 0,
            };
            row = Column(children: [_DayDivider(ts: ts), row]);
          }          return _EntryIn(
            animate: _animated.add(entry.key),
            child: GestureDetector(
            // Long-press actions (copy / resend / fork / regenerate) like
            // the web's hover toolbar, adapted for touch.
            onLongPress: () => _messageActions(context, entry,
                regenerate: showRegenerate, resend: canResend),
              behavior: HitTestBehavior.opaque,
              child: row,
            ),
          );
        },
          ),
        ),
        // Jump-to-latest pill (ticket 14) — reverse list, so "latest"
        // is offset 0.
        Positioned(
          right: 12,
          bottom: 8,
          child: IgnorePointer(
            ignoring: !_awayFromBottom,
            child: AnimatedScale(
              scale: _awayFromBottom ? 1 : 0,
              duration: AppMotion.entrance,
              curve: Curves.easeOutCubic,
              child: AnimatedOpacity(
                opacity: _awayFromBottom ? 1 : 0,
                duration: AppMotion.entrance,
                child: AppFab(
                  icon: LucideIcons.arrowDown,
                  onPressed: () {
                    if (_scroll.hasClients) {
                      _scroll.animateTo(0,
                          duration: const Duration(milliseconds: 300),
                          curve: Curves.easeOutCubic);
                    }
                  },
                ),
              ),
            ),
          ),
        ),
        // Pull-for-latest pill: pull progress while dragging past the
        // newest end, a spinner while the resync runs.
        Positioned(
          left: 0,
          right: 0,
          bottom: 8,
          child: IgnorePointer(
            child: AnimatedOpacity(
              opacity: _pullShown || _refreshing ? 1 : 0,
              duration: AppMotion.entrance,
              child: Center(child: _PullForLatest(refreshing: _refreshing)),
            ),
          ),
        ),
      ],
    );
  }

  void _messageActions(BuildContext context, UiEntry entry,
      {required bool regenerate, required bool resend}) {
    final l = AppLocalizations.of(context)!;
    final text = switch (entry) {
      UserEntry u => u.text,
      AssistantEntry a => a.text,
      _ => '',
    };
    // Web gates the fork button on msg.seq != null && msg.seq >= 0 —
    // fork-inherited prefix turns (seq<0) never fork again
    // (chat-screen.tsx:2714, 3213).
    final canFork = entry is AssistantEntry && (entry.seq ?? -1) >= 0;
    if (text.isEmpty && !regenerate && !canFork && !resend) return;
    showRowActionsMenu(context, [
      if (text.isNotEmpty)
        RowAction(
          icon: LucideIcons.copy,
          label: l.chatCopy,
          onRun: () => Clipboard.setData(ClipboardData(text: text)),
        ),
      // User-side redo — the web's Resend sits on the user message too
      // (handleRetry); fork stays on the assistant turn.
      if (resend)
        RowAction(
          icon: LucideIcons.rotateCcw,
          label: l.chatResend,
          onRun: () => widget.onResend!(entry as UserEntry),
        ),
      if (canFork)
        RowAction(
          icon: LucideIcons.gitBranch,
          label: l.chatFork,
          onRun: () async {
            try {
              await ref.read(chatStoreProvider.notifier).fork(entry.seq!);
            } catch (e) {
              if (context.mounted) showApiError(context, e);
            }
          },
        ),
      if (regenerate)
        RowAction(
          icon: LucideIcons.rotateCcw,
          label: l.chatRegenerate,
          onRun: () => ref.read(chatStoreProvider.notifier).regenerate(),
        ),
    ]);
  }
}

/// Pull-for-latest pill (same visual vocabulary as _NoticeChip): an
/// up-arrow hint while the drag accumulates, a spinner once the refresh
/// is running.
class _PullForLatest extends StatelessWidget {
  const _PullForLatest({required this.refreshing});

  final bool refreshing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l = AppLocalizations.of(context)!;
    final color = theme.colorScheme.outline;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: theme.colorScheme.secondaryContainer,
        borderRadius: AppRadius.cardBorder,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (refreshing)
            const SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          else
            Icon(LucideIcons.arrowUp, size: 14, color: color),
          const SizedBox(width: 6),
          Text(
            refreshing ? l.chatFetchingLatest : l.chatPullForLatest,
            style: theme.textTheme.bodySmall?.copyWith(color: color),
          ),
        ],
      ),
    );
  }
}

class _EmptyTranscript extends StatelessWidget {
  const _EmptyTranscript({required this.l});

  final AppLocalizations l;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(LucideIcons.messageCircle, size: 44, color: theme.colorScheme.outline),
          const SizedBox(height: 12),
          Text(l.chatEmpty, style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.outline)),
        ],
      ),
    );
  }
}

/// 160ms rise + fade entrance (design token: 消息入场 160ms 上浮淡入);
/// reduced-motion requests degrade to a pure fade.
class _EntryIn extends StatefulWidget {
  const _EntryIn({required this.animate, required this.child});

  final bool animate;
  final Widget child;

  @override
  State<_EntryIn> createState() => _EntryInState();
}

class _EntryInState extends State<_EntryIn> {
  bool _played = false;

  @override
  Widget build(BuildContext context) {
    if (!widget.animate || _played) return widget.child;
    final reduceMotion = MediaQuery.of(context).disableAnimations;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: AppMotion.entrance,
      curve: Curves.easeOutCubic,
      onEnd: () => _played = true,
      builder: (context, v, child) => Opacity(
        opacity: v,
        child: Transform.translate(
          offset: reduceMotion ? Offset.zero : Offset(0, 8 * (1 - v)),
          child: child,
        ),
      ),
      child: widget.child,
    );
  }
}

class _UserBubble extends ConsumerWidget {
  const _UserBubble({required this.entry});

  final UserEntry entry;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final auth = ref.watch(authControllerProvider);
    final l = AppLocalizations.of(context)!;
    // Rhythm breathes with the font tier (WeChat parity) — see
    // fontLayoutScale.
    final f = fontLayoutScale(context);
    // Only third-party history entries carry a channel; own sends stay
    // bare. Hoisted so the Stack below can null-check it (flow analysis
    // never promotes fields). The bubble's padding rides along so the
    // watermark overshoots the visible edge, not just the content box.
    final watermark = channelWatermark(entry.senderChannel,
        padX: 12 * f, padY: 10 * f);
    return Padding(
      padding: EdgeInsets.symmetric(vertical: 4 * f),
      child: Align(
        alignment: Alignment.centerRight,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: EdgeInsets.fromLTRB(12 * f, 10 * f, 12 * f, 10 * f),
              constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width * 0.82),
              // Clips the channel watermark's corner overhang — web
              // parity for the bubble div's overflow-hidden (2ba2ddd).
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(
                // Web: primary/10 tint with primary text (light theme = our
                // primaryContainer accent + onPrimaryContainer). Corners:
                // rounded-2xl with the sender-side corner pulled in
                // (rounded-br-md) — the user sits right, the assistant left,
                // so the tails face who spoke.
                color: scheme.primaryContainer,
                borderRadius: const BorderRadius.only(
                  topLeft: AppRadius.fullscreen,
                  topRight: AppRadius.fullscreen,
                  bottomLeft: AppRadius.fullscreen,
                  bottomRight: AppRadius.control,
                ),
                border: entry.failed ? Border.all(color: scheme.error) : null,
              ),
              // The watermark's negative Positioned offsets may poke past
              // the content box — Stack stays Clip.none so the Container's
              // rounded clip above is the only cropper (web: the span
              // overhangs inside the overflow-hidden bubble div).
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                  if (entry.imageUrls.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Wrap(
                        children: [
                          for (final url in entry.imageUrls)
                            ChatImageThumb(
                              url: url,
                              baseUrl: auth.baseUrl,
                              cookie: auth.sid,
                              size: 84,
                              onTap: () => _openImage(context, ref, url),
                            ),
                        ],
                      ),
                    ),
                  // Non-image workspace attachments: name chips only — the
                  // wire history never carries them back, so this is the
                  // live-send bubble (plus offline cache replay).
                  if (entry.attachments.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          for (final a in entry.attachments)
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                              decoration: BoxDecoration(
                                color: scheme.onPrimaryContainer.withValues(alpha: 0.08),
                                borderRadius: AppRadius.controlBorder,
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(LucideIcons.fileText,
                                      size: 14, color: scheme.onPrimaryContainer),
                                  const SizedBox(width: 5),
                                  ConstrainedBox(
                                    constraints: const BoxConstraints(maxWidth: 180),
                                    child: Text(
                                      a.name,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: AppType.caption,
                                        color: scheme.onPrimaryContainer,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                        ],
                      ),
                    ),
                  if (entry.text.isNotEmpty)
                    Text(entry.text,
                        // The user bubble is the other half of the
                        // conversation — it rendered at the ambient
                        // bodyMedium (15) and read a step larger than
                        // the assistant's 13.5 (user call). readerBody
                        // also puts the locale leading in step (en was
                        // pinned at 1.7 here while assistant text ran 1.5).
                        style: AppTheme.readerBody(context,
                            color: scheme.onPrimaryContainer)),
                  // Awaiting the server's steer echo — dots only: the old
                  // "Thinking…" caption inside the bubble read as text
                  // the user had sent (user report); the wire never
                  // carries it back, so the refreshed transcript never
                  // showed it either.
                  if (entry.pendingSteer)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: TypingDots(
                        size: 4,
                        color: scheme.onPrimaryContainer.withValues(alpha: 0.7),
                      ),
                    ),
                  if (entry.failed)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: TextButton.icon(
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          foregroundColor: scheme.error,
                        ),
                        onPressed: () => ref.read(chatStoreProvider.notifier).resendFailed(),
                        icon: const Icon(LucideIcons.refreshCw, size: 12),
                        label: Text(l.chatResend,
                            style: const TextStyle(fontSize: AppType.chatMeta)),
                      ),
                    ),
                ],
                  ),
                  // IM channel watermark — replaces the old right-aligned
                  // text label (web 2ba2ddd); see channelWatermark.
                  ?watermark,
                ],
              ),
            ),
            // Web gates the user-side time behind hover (opacity-0
            // group-hover, chat-screen.tsx:3158); touch has none, so show
            // it always — same contract as the assistant side's time.
            // Bare time-of-day (web formatTime parity): the calendar day
            // is owned by the day-divider pills, not the per-bubble label.
            if (entry.ts > 0)
              Padding(
                padding: const EdgeInsets.only(top: 5, right: 6),
                child: Text(
                  formatTimeOfDay(
                      DateTime.fromMillisecondsSinceEpoch(entry.ts)),
                  // Mono metadata per DESIGN §3; the chatMeta step keeps
                  // auxiliary labels a rung under the body (user call
                  // 2026-11-23: 附加信息不抢视线); the 6px right inset
                  // mirrors the assistant side's center-ward nudge.
                  style: TextStyle(
                      fontSize: AppType.chatMeta,
                      fontFamily: codeMonoFamily,
                      color: scheme.outline),
                  strutStyle: _metaStrut,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// One forced line box for every meta-row label: with forceStrutHeight
/// the mono time and the CJK button label get IDENTICAL line metrics
/// (the strut pins its own mono family so the box can't follow each
/// text's font), so top-aligned boxes share a single baseline —
/// mixed-script baseline drift (CJK ascents run taller than Latin
/// ones) can never split them apart (user call 2026-11-23: 重新生成
/// 要和 09:18 齐平). Guessed translate constants were tried twice
/// and missed by a device-font hair each time; the strut pins it by
/// construction instead.
const _metaStrut = StrutStyle(
    fontSize: AppType.chatMeta,
    height: 1.2,
    fontFamily: codeMonoFamily,
    forceStrutHeight: true);

class _AssistantBubble extends ConsumerWidget {
  const _AssistantBubble(
      {required this.entry,
      required this.isLast,
      required this.optionsStale});

  final AssistantEntry entry;
  final bool isLast;

  /// The conversation has moved into a newer user turn after this
  /// bubble — its quick-reply chips render disabled (see itemBuilder).
  final bool optionsStale;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final turnActive =
        ref.watch(chatStoreProvider.select((s) => s.active?.turnActive ?? false));
    final canRegenerate = isLast && !entry.streaming && !turnActive;
    // Quick-reply chips (```options fenced block): rendering-time split,
    // entry.text stays raw (web parity, chat-screen.tsx:3111).
    final reply = splitReplyOptions(entry.text);
    // Rhythm breathes with the font tier (WeChat parity) — see
    // fontLayoutScale.
    final f = fontLayoutScale(context);
    return Padding(
      // Web transcript rhythm: space-y-3 (12px) between turns.
      padding: EdgeInsets.symmetric(vertical: 6 * f),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Web agent bubble: bg-muted rounded-2xl with the sender-side
          // corner pulled in (chat-screen.tsx renderRegularBubble,
          // rounded-bl-md). Accidentally flattened in 35273ff's layout
          // pass — restored per the web contract.
          Container(
            padding: EdgeInsets.fromLTRB(12 * f, 10 * f, 12 * f, 10 * f),
            decoration: BoxDecoration(
              color: theme.colorScheme.secondaryContainer,
              borderRadius: const BorderRadius.only(
                topLeft: AppRadius.fullscreen,
                topRight: AppRadius.fullscreen,
                bottomLeft: AppRadius.control,
                bottomRight: AppRadius.fullscreen,
              ),
              border: Border.all(color: theme.colorScheme.outlineVariant),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                transcriptMarkdown(
                  context,
                  reply.text,
                  onTapLink: (href) {
                    // Gateway file URLs and bare workspace paths preview
                    // natively; everything else goes to the browser.
                    openChatLink(context, ref, href);
                  },
                  onLongPressLink: (href) {
                    // Long-press on a file link: the files-surface row
                    // menu (share out / share as link / download) — every
                    // file type, previewable or not.
                    showChatFileLinkActions(context, ref, href);
                  },
                  imageBuilder: (context, url, width, height) => _MarkdownImage(
                    url: url,
                    width: width,
                    height: height,
                  ),
                ),
                // Web's under-text chip row (mt-3 flex-wrap gap-2): tapping
                // sends the label through the composer path — steer while a
                // turn runs, send otherwise (same split as answerAuth).
                // Stale chips (a newer user turn exists) render disabled —
                // see itemBuilder for why they must not fire.
                if (reply.options.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final opt in reply.options)
                          OptionButton(
                            label: opt,
                            onPressed: optionsStale
                                ? null
                                : () {
                                    final store =
                                        ref.read(chatStoreProvider.notifier);
                                    turnActive ? store.steer(opt) : store.send(opt);
                                  },
                          ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
          // Web's under-bubble meta row: the time is always visible, the
          // hover actions (copy/fork) map to our long-press sheet. The
          // mobile-only regenerate joins the row instead of standing alone.
          if (entry.ts > 0 || canRegenerate)
            // crossAxisAlignment.start keeps the time's top identical
            // whether or not the regenerate button joins the row —
            // center-aligned, the button's taller box floated the whole
            // meta line away from the bubble on the last reply (user
            // report 2026-11-23). top: 5 keeps the gap at the
            // pre-polish breathing the smaller chatMeta glyphs asked
            // for (2px read cramped after the 12→11 step). The 6px
            // inset nudges the row toward the center ("half a char").
            Padding(
              padding: const EdgeInsets.only(top: 5, left: 6),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (entry.ts > 0)
                    Text(
                      formatTimeOfDay(
                          DateTime.fromMillisecondsSinceEpoch(entry.ts)),
                      style: TextStyle(
                          fontSize: AppType.chatMeta,
                          fontFamily: codeMonoFamily,
                          color: theme.colorScheme.outline),
                      strutStyle: _metaStrut,
                    ),
                  if (entry.ts > 0 && canRegenerate) const SizedBox(width: 8),
                  if (canRegenerate) _RegenerateButton(),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _RegenerateButton extends ConsumerWidget {
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context)!;
    final color = Theme.of(context).colorScheme.outline;
    // Hand-rolled InkWell, NOT TextButton: a Material button enforces a
    // density-based minimumSize (~28dp tall) and centers its content,
    // which sank this label ~9.5px below the time text on the
    // top-aligned meta row — the strut alone can't cross widget
    // boundaries (measured: user report 2026-11-23 "重新生成像掉
    // 到下一行"). The InkWell hugs the content so the shared _metaStrut
    // baseline lands exactly on the time's.
    return InkWell(
      onTap: () => ref.read(chatStoreProvider.notifier).regenerate(),
      borderRadius: AppRadius.controlBorder,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(LucideIcons.rotateCcw, size: 12, color: color),
            const SizedBox(width: 4),
            Text(l.chatRegenerate,
                style: TextStyle(fontSize: AppType.chatMeta, color: color),
                strutStyle: _metaStrut),
          ],
        ),
      ),
    );
  }
}

class _MarkdownImage extends ConsumerWidget {
  const _MarkdownImage({required this.url, this.width, this.height});

  final String url;
  final double? width;
  final double? height;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final auth = ref.watch(authControllerProvider);
    final resolved = _resolveChatMediaUrl(ref, url, watch: true);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: InkWell(
        onTap: () => _openImage(context, ref, resolved),
        child: ClipRRect(
          borderRadius: AppRadius.controlBorder,
          child: Image(
            image: chatImageProvider(resolved, baseUrl: auth.baseUrl, cookie: auth.sid),
            width: width,
            height: height,
            errorBuilder: (_, _, _) => Container(
              height: 40,
              padding: const EdgeInsets.all(8),
              color: scheme.secondaryContainer,
              child: Icon(LucideIcons.imageOff, size: 18, color: scheme.outline),
            ),
          ),
        ),
      ),
    );
  }
}

class _ToolCard extends ConsumerWidget {
  const _ToolCard({required this.entry});

  final ToolEntry entry;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final l = AppLocalizations.of(context)!;
    final running = entry.result == null;
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 4),
      decoration: BoxDecoration(
        borderRadius: AppRadius.cardBorder,
        border: Border.all(color: theme.colorScheme.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            onTap: () => ref.read(chatStoreProvider.notifier).toggleTool(entry.key),
            borderRadius: BorderRadius.vertical(top: AppRadius.card),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
              child: Row(
                children: [
                  Icon(LucideIcons.terminal, size: 15, color: theme.colorScheme.outline),
                  const SizedBox(width: 8),
                  Expanded(
                    // Metadata stays quiet by ROLE, not by freeze: a
                    // labelMedium rung under the body keeps it below the
                    // transcript at every tier, and everything scales
                    // with the root TextScaler together (user
                    // consistency call 2026-11-19 — one system, no
                    // per-site overrides).
                    child: Text(
                      entry.name.isEmpty ? l.chatToolCalling : entry.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelMedium
                          ?.copyWith(fontFamily: codeMonoFamily),
                    ),
                  ),
                  const SizedBox(width: 8),
                  if (running) const TypingDots()
                  else
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(LucideIcons.check, size: 14, color: theme.colorScheme.primary),
                        const SizedBox(width: 4),
                        Text(l.chatToolDone,
                            style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.outline)),
                      ],
                    ),
                  const SizedBox(width: 6),
                  Icon(entry.expanded ? LucideIcons.chevronUp : LucideIcons.chevronDown,
                      size: 16, color: theme.colorScheme.outline),
                ],
              ),
            ),
          ),
          _ToolDetail(entry: entry),
        ],
      ),
    );
  }
}

/// Tool-group card (web ToolRoundsBundle parity): one collapsible card
/// wrapping a run of tool calls — the aggregate header carries totals,
/// expanding reveals one row per call (each itself expandable into
/// arguments/result). Grouped rows stay a flat hairline-separated list,
/// not nested boxes (DESIGN.md 盒中盒 ban).
class _ToolGroupCard extends ConsumerWidget {
  const _ToolGroupCard({required this.tools, required this.open});

  final List<ToolEntry> tools;
  final bool open;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final l = AppLocalizations.of(context)!;
    final store = ref.read(chatStoreProvider.notifier);
    final groupId = tools.first.key;
    final total = tools.length;
    final done = tools.where((t) => t.result != null).length;
    var rounds = 0;
    for (final t in tools) {
      if (t.round > rounds) rounds = t.round;
    }
    final running = done < total;
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 4),
      decoration: BoxDecoration(
        borderRadius: AppRadius.cardBorder,
        border: Border.all(color: theme.colorScheme.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            onTap: () => store.toggleToolGroup(groupId),
            borderRadius: BorderRadius.vertical(top: AppRadius.card),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
              child: Row(
                children: [
                  if (running)
                    // Same running-affordance family as the flat card
                    // (DESIGN §4/§6 TypingDots; reduced-motion freezes
                    // it for free) — the info tint is the header's
                    // in-progress signal, matching the old spinner.
                    TypingDots(color: paletteOf(context).info)
                  else
                    Icon(LucideIcons.wrench, size: 14, color: theme.colorScheme.outline),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      running
                          ? l.chatToolsRunning(done, total, rounds)
                          : l.chatToolsUsed(total, rounds),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Icon(open ? LucideIcons.chevronDown : LucideIcons.chevronRight,
                      size: 16, color: theme.colorScheme.outline),
                ],
              ),
            ),
          ),
          if (open)
            for (var i = 0; i < tools.length; i++) ...[
              Divider(height: 1, color: theme.colorScheme.outlineVariant),
              _ToolGroupRow(entry: tools[i], last: i == tools.length - 1),
            ],
        ],
      ),
    );
  }
}

/// One tool call inside a [_ToolGroupCard]: status glyph + mono name,
/// tapping expands into arguments/result via the shared [_ToolDetail].
class _ToolGroupRow extends ConsumerWidget {
  const _ToolGroupRow({required this.entry, this.last = false});

  final ToolEntry entry;

  /// The run's final row — its ripple clips to the card's bottom radius.
  final bool last;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final running = entry.result == null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        InkWell(
          onTap: () => ref.read(chatStoreProvider.notifier).toggleTool(entry.key),
          borderRadius: last ? BorderRadius.vertical(bottom: AppRadius.card) : null,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(10, 6, 10, 6),
            child: Row(
              children: [
                if (running) const TypingDots(size: 4)
                else
                  Icon(LucideIcons.check, size: 12, color: theme.colorScheme.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    entry.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelMedium
                        ?.copyWith(fontFamily: codeMonoFamily),
                  ),
                ),
                const SizedBox(width: 6),
                Icon(entry.expanded ? LucideIcons.chevronDown : LucideIcons.chevronRight,
                    size: 14, color: theme.colorScheme.outline),
              ],
            ),
          ),
        ),
        _ToolDetail(entry: entry),
      ],
    );
  }
}

/// Shared per-call payload under a tool card's header: produced-file rows
/// (always surfaced once the result lands) and the expandable
/// arguments/result blocks. Memoization lives here so the jsonDecode /
/// listing walks run once per settled result, not per streaming delta.
class _ToolDetail extends ConsumerStatefulWidget {
  const _ToolDetail({required this.entry});

  final ToolEntry entry;

  @override
  ConsumerState<_ToolDetail> createState() => _ToolDetailState();
}

class _ToolDetailState extends ConsumerState<_ToolDetail> {
  /// Memoized extraction: arguments/result are immutable after settle and
  /// the listing only changes on turn-end invalidate — re-running
  /// jsonDecode (write_file arguments can carry 100KB+) on every
  /// streaming delta for every visible card is pure waste. Re-extract
  /// only when either input's identity changes.
  String? _cachedResult;
  AgentFileListing? _cachedListing;
  List<ProducedFile> _producedFiles = const [];

  List<ProducedFile> _produced() {
    final entry = widget.entry;
    // Running tools carry no result yet — nothing could have landed.
    if (entry.result == null || !toolCallProducesFiles(entry.name)) {
      return const [];
    }
    final parts = splitSessionKey(ref.read(chatStoreProvider).activeKey);
    if (parts == null) return const [];
    final listing =
        ref.watch(workspaceFilesProvider((parts.agentId, parts.sessionId))).value;
    if (listing == null) return const [];
    if (identical(entry.result, _cachedResult) && identical(listing, _cachedListing)) {
      return _producedFiles;
    }
    _cachedResult = entry.result;
    _cachedListing = listing;
    return _producedFiles = extractProducedFiles(
        entry.name, entry.arguments, entry.result, listing.scopePrefixes,
        exists: listing.pathSet.contains);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final entry = widget.entry;
    final produced = _produced();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (produced.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 0, 10, 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final f in produced) _ProducedFileRow(file: f),
              ],
            ),
          ),
        if (entry.expanded)
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (entry.arguments.isNotEmpty)
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.secondaryContainer,
                      borderRadius: AppRadius.controlBorder,
                    ),
                    child: SelectableText(
                      entry.arguments,
                      style:
                          theme.textTheme.bodySmall?.copyWith(fontFamily: 'monospace', fontSize: AppType.caption),
                    ),
                  ),
                if (entry.arguments.isNotEmpty && entry.result != null)
                  Divider(height: 12, color: theme.colorScheme.outlineVariant),
                if (entry.result != null)
                  SelectableText(
                    entry.result!,
                    style:
                        theme.textTheme.bodySmall?.copyWith(fontFamily: 'monospace', fontSize: AppType.caption),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

/// One produced-file row under a tool card (web FilesPanel row parity):
/// icon + name + size; tap opens the docked workspace panel preview on
/// the tablet split layout, the full-screen previewer everywhere else.
class _ProducedFileRow extends ConsumerWidget {
  const _ProducedFileRow({required this.file});

  final ProducedFile file;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final name = file.path.split('/').last;
    return InkWell(
      onTap: () {
        // The one routing policy (openWorkspaceFileSmart): tablet split →
        // docked panel preview; everything else → push previewer.
        final agentId = splitSessionKey(ref.read(chatStoreProvider).activeKey)?.agentId;
        if (agentId == null) return;
        openWorkspaceFileSmart(context, ref,
            agentId: agentId, path: file.path, displayName: name);
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          children: [
            Icon(isImageFileName(name) ? LucideIcons.image : LucideIcons.fileText,
                size: 15, color: theme.colorScheme.primary),
            const SizedBox(width: 8),
            Expanded(
              child: Text(name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall),
            ),
            if (file.size != null)
              Text(formatWorkspaceSize(file.size!),
                  style: theme.textTheme.labelSmall
                      ?.copyWith(color: theme.colorScheme.outline)),
          ],
        ),
      ),
    );
  }
}

class _NoticeChip extends StatelessWidget {
  const _NoticeChip({required this.entry});

  final NoticeEntry entry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l = AppLocalizations.of(context)!;
    final palette = paletteOf(context);
    final label = switch (entry.kind) {
      NoticeKind.serverError => entry.text,
      NoticeKind.stopped => l.chatStopped,
      NoticeKind.compaction => entry.text.isEmpty ? l.chatCompacted : entry.text,
      NoticeKind.turnAborted => entry.text,
      NoticeKind.historyError => l.chatHistoryError,
      NoticeKind.offlineCache => l.chatOfflineHint,
    };
    final (icon, color) = switch (entry.tone) {
      NoticeTone.error => (LucideIcons.circleAlert, theme.colorScheme.error),
      NoticeTone.warn => (LucideIcons.triangleAlert, palette.warning),
      NoticeTone.info => (LucideIcons.info, palette.info),
    };
    return Center(
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 6),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.1),
          borderRadius: AppRadius.cardBorder,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 14, color: color),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                label,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: color),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Day divider pill (web chat-screen.tsx:2761 parity): centered capsule,
/// muted text on a translucent muted fill, preceding the first turn of a
/// new calendar day. Relative 今天/昨天 for near days, else MMMEd
/// (11月2日周一) — same policy as the web formatDayDivider.
class _DayDivider extends StatelessWidget {
  const _DayDivider({required this.ts});

  final int ts;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l = AppLocalizations.of(context)!;
    final d = DateTime.fromMillisecondsSinceEpoch(ts);
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final day = DateTime(d.year, d.month, d.day);
    final label = day == today
        ? l.chatToday
        : day == today.subtract(const Duration(days: 1))
            ? l.chatYesterday
            : formatDayLabel(d, locale: l.localeName);
    return Center(
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: AppSpace.sm),
        padding: const EdgeInsets.symmetric(
            horizontal: AppSpace.md, vertical: AppSpace.xs),
        decoration: BoxDecoration(
          color: theme.colorScheme.secondaryContainer.withValues(alpha: 0.4),
          borderRadius: BorderRadius.circular(999),
        ),
        child: Text(label,
            style: TextStyle(
                fontSize: AppType.caption, color: theme.colorScheme.outline)),
      ),
    );
  }
}

class _AuthCard extends ConsumerWidget {
  const _AuthCard({required this.entry});

  final AuthPromptEntry entry;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final l = AppLocalizations.of(context)!;
    final locale = Localizations.localeOf(context).languageCode;
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 4),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        borderRadius: AppRadius.cardBorder,
        border: Border.all(color: theme.colorScheme.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(LucideIcons.shieldCheck, size: 18, color: theme.colorScheme.primary),
              const SizedBox(width: 8),
              Text(l.chatAuthTitle, style: theme.textTheme.titleSmall),
            ],
          ),
          if (entry.description.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(entry.description, style: theme.textTheme.bodySmall),
            ),
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final option in entry.options)
                  OptionButton(
                    label: option.label(locale),
                    onPressed: entry.answered
                        ? null
                        : () => ref.read(chatStoreProvider.notifier).answerAuth(option.cmd),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Option chip shared by quick-reply rows, the auth-prompt card and the
/// /btw side-question sheet (panels.dart) — one face for every tappable
/// model-suggested choice.
class OptionButton extends StatelessWidget {
  const OptionButton({super.key, required this.label, this.onPressed});

  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => OutlinedButton(
        onPressed: onPressed,
        child: Text(label, style: const TextStyle(fontSize: AppType.secondary)),
      );
}

/// Model-emitted sandbox srcs (`![](/workspace/<rel>)`) remap onto the
/// authenticated file API against THIS chat's workspace root — the
/// shallowest scope prefix (web ChatMarkdown urlTransform parity,
/// chat-markdown.tsx:249; contract §4). Before the listing lands the
/// loose-chat guess `sessions/<sid>/` covers the window, same fallback
/// as the web. Everything else passes through. [watch] keeps the listing
/// subscribed during builds — that watch is also what fetches
/// scopePrefixes when no files surface is mounted; event handlers pass
/// false.
String _resolveChatMediaUrl(WidgetRef ref, String url, {bool watch = false}) {
  if (!url.startsWith('/workspace/')) return url;
  final parts = splitSessionKey(ref.read(chatStoreProvider).activeKey);
  final agentId = parts?.agentId ?? ref.read(agentsProvider).selectedId;
  if (agentId == null) return url;
  final sessionId = parts?.sessionId ?? '';
  final listing = watch
      ? ref.watch(workspaceFilesProvider((agentId, sessionId)))
      : ref.read(workspaceFilesProvider((agentId, sessionId)));
  final root = listing.value?.workspaceRoot ??
      (sessionId.isNotEmpty ? 'sessions/$sessionId/' : '');
  return WebRoutes.agentFile(agentId, root + url.substring('/workspace/'.length));
}

/// Opens [url] inside the conversation's image lightbox: every image of
/// the active transcript via [UiEntryGalleryImages.galleryImages], so
/// horizontal swipes page through them (ticket 13); a URL not found in
/// the inventory opens alone (agent files etc.). Inventory and tap
/// resolve through the same remap so `/workspace/` srcs match.
void _openImage(BuildContext context, WidgetRef ref, String url) {
  final auth = ref.read(authControllerProvider);
  final entries = ref.read(chatStoreProvider).active?.entries ?? const <UiEntry>[];
  final urls = [
    for (final e in entries)
      ...[for (final u in e.galleryImages) _resolveChatMediaUrl(ref, u)]
  ];
  final tapped = _resolveChatMediaUrl(ref, url);
  final index = urls.indexOf(tapped);
  openImageViewer(
    context,
    [
      for (final u in (index >= 0 ? urls : [tapped]))
        chatImageProvider(u, baseUrl: auth.baseUrl, cookie: auth.sid),
    ],
    initialIndex: index >= 0 ? index : 0,
  );
}


