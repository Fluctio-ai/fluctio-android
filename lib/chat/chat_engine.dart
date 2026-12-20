import 'package:flutter/foundation.dart';

import '../util/text.dart';
import 'models.dart';

/// Phase of the in-flight (or just-finished) turn. A network drop never
/// maps back to [idle]: the turn keeps running server-side on a detached
/// context (handlers.go:1409) and the UI reconnects via subscribe. Only
/// an explicit stop or a `done` event settles the phase.
enum TurnPhase { idle, sending, streaming, reconnecting, stopping }

/// Structured notice kinds — the UI owns the localized copy; `text` carries
/// the server-provided body when there is one.
enum NoticeKind { serverError, stopped, compaction, turnAborted, historyError, offlineCache }

enum NoticeTone { info, warn, error }

sealed class UiEntry {
  const UiEntry({required this.key, this.seq});
  final String key;

  /// Server sequence anchor — drives #seq-N deep links (diary segment
  /// chips → the exact message). History entries carry the wire seq;
  /// local-only entries (notices, pending sends, cached replays) are
  /// null.
  final int? seq;
}

class UserEntry extends UiEntry {
  const UserEntry({
    required super.key,
    required this.text,
    this.imageUrls = const [],
    this.attachments = const [],
    this.senderChannel,
    this.pendingSteer = false,
    this.failed = false,
    this.ts = 0,
    super.seq,
  });

  final String text;
  final List<String> imageUrls;

  /// Non-image workspace files sent with this turn (the wire history
  /// never carries them back — web parity, only imageUrls resurface).
  final List<PendingAttachment> attachments;

  /// IM channel a history user message came from (group-chat senders —
  /// null on the owner's own app/web sends).
  final String? senderChannel;
  final bool pendingSteer;
  final bool failed;

  /// Unix ms — history entries carry the server timestamp, live entries
  /// are stamped locally (wire frames carry none). 0 = unknown.
  final int ts;

  UserEntry copyWith({
    String? text,
    List<String>? imageUrls,
    List<PendingAttachment>? attachments,
    bool? pendingSteer,
    bool? failed,
    int? ts,
  }) =>
      UserEntry(
        key: key,
        text: text ?? this.text,
        imageUrls: imageUrls ?? this.imageUrls,
        attachments: attachments ?? this.attachments,
        senderChannel: senderChannel,
        pendingSteer: pendingSteer ?? this.pendingSteer,
        failed: failed ?? this.failed,
        ts: ts ?? this.ts,
        seq: seq,
      );
}

class AssistantEntry extends UiEntry {
  const AssistantEntry(
      {required super.key, required this.text, this.streaming = false, this.ts = 0, super.seq});

  final String text;
  final bool streaming;
  final int ts;

  AssistantEntry copyWith({String? text, bool? streaming, int? ts}) => AssistantEntry(
        key: key,
        text: text ?? this.text,
        streaming: streaming ?? this.streaming,
        ts: ts ?? this.ts,
        seq: seq,
      );
}

class ToolEntry extends UiEntry {
  const ToolEntry({
    required super.key,
    required this.name,
    this.arguments = '',
    this.result,
    this.expanded = false,
    this.round = 1,
    super.seq,
  });

  final String name;
  final String arguments;
  final String? result;
  final bool expanded;

  /// 1-based round within the current tool run (web ToolRoundsBundle's
  /// "across N rounds"). History: one per assistant toolCalls batch. Live:
  /// a call that lands after every prior call in the run has its result
  /// starts a new round — the agent loop waits for all results before the
  /// next round, so that boundary is exact.
  final int round;

  ToolEntry copyWith({
    String? name,
    String? arguments,
    String? result,
    bool? expanded,
    int? round,
  }) =>
      ToolEntry(
        key: key,
        name: name ?? this.name,
        arguments: arguments ?? this.arguments,
        result: result ?? this.result,
        expanded: expanded ?? this.expanded,
        round: round ?? this.round,
        seq: seq,
      );
}

class NoticeEntry extends UiEntry {
  const NoticeEntry({required super.key, required this.kind, required this.text, required this.tone});

  final NoticeKind kind;
  final String text;
  final NoticeTone tone;
}

class AuthPromptOption {
  const AuthPromptOption({required this.cmd, required this.labelZh, required this.labelEn});

  final String cmd;
  final String labelZh;
  final String labelEn;

  String label(String localeLanguageCode) => localeLanguageCode == 'zh' ? labelZh : labelEn;
}

class AuthPromptEntry extends UiEntry {
  const AuthPromptEntry({
    required super.key,
    required this.description,
    required this.options,
    this.answered = false,
  });

  final String description;
  final List<AuthPromptOption> options;
  final bool answered;

  AuthPromptEntry copyWith({bool? answered}) => AuthPromptEntry(
        key: key,
        description: description,
        options: options,
        answered: answered ?? this.answered,
      );
}

class ChatUiState {
  const ChatUiState({
    this.entries = const [],
    this.phase = TurnPhase.idle,
    this.statusHint = '',
    this.statusReason = '',
    this.lastSeq = -1,
    this.historyLoading = false,
    this.historyHasMore = false,
    this.earliestSeq,
    this.loadMoreRunning = false,
    this.openToolGroups = const {},
    this.debugFrames = 0,
    this.debugLastEvent = '',
    this.debugLastBus = '',
    this.debugTypeCounts = const {},
  });

  final List<UiEntry> entries;
  final TurnPhase phase;

  /// Attempt counter of the transient retry status — the server's
  /// upstream retry tier (contract §4 `reconnecting`) or a client link
  /// that dropped ([TurnPhase.reconnecting]). Empty = no retry running.
  final String statusHint;

  /// Cause tag of the server retry tier: `rate_limit` when the model
  /// provider throttled us (429), empty for a connection-class retry.
  final String statusReason;
  final int lastSeq;
  final bool historyLoading;
  final bool historyHasMore;
  final int? earliestSeq;
  final bool loadMoreRunning;

  /// Tool-group cards the user opened (keyed by the group's first tool
  /// key) — UI state riding with the transcript so it survives list
  /// recycling and rebuilds, same contract as [ToolEntry.expanded].
  final Set<String> openToolGroups;

  /// On-screen diagnostics (debug builds): raw SSE frames seen by this
  /// session's engine and the last frame's type@seq.
  final int debugFrames;
  final String debugLastEvent;

  /// Type → count histogram of received frames (diagnostics).
  final Map<String, int> debugTypeCounts;

  /// Last non-empty legacy bus frame text (diagnostics).
  final String debugLastBus;

  bool get turnActive => phase != TurnPhase.idle;

  /// Name of the tool in the latest run still awaiting its result, or
  /// null when the model is thinking / streaming text. Drives the chat
  /// header's "Using `<tool>`…" status line (web workingLabel parity).
  String? get runningToolName {
    for (var i = entries.length - 1; i >= 0; i--) {
      final e = entries[i];
      if (e is UserEntry && !e.pendingSteer) return null;
      if (e is ToolEntry) return e.result == null ? e.name : null;
    }
    return null;
  }

  /// Show the "thinking" indicator while the turn runs but no streaming
  /// bubble is on screen yet.
  bool get awaitingFirstDelta =>
      phase != TurnPhase.stopping &&
      (entries.isEmpty || entries.last is! AssistantEntry || !(entries.last as AssistantEntry).streaming);
}

/// Side effects a frame asks the controller to perform — repo calls the
/// pure engine can't make (refresh session metadata after a title change
/// / reload lists after a turn).
class FrameEffects {
  const FrameEffects(
      {this.turnDone = false, this.titleChanged = false, this.transcriptReset = false, this.authPrompt});
  final bool turnDone;
  final bool titleChanged;

  /// A `rewind` frame arrived: the server removed transcript rows, and the
  /// engine's in-memory cut is best-effort only (entries built on the live
  /// path carry no seq, so the seq-keyed cut can miss) — the controller
  /// force-reloads history so server truth wins.
  final bool transcriptReset;

  /// Non-null when this frame was an auth_prompt (carries its
  /// description) — the controller turns it into a background
  /// notification (the turn idles until the user answers).
  final String? authPrompt;
}

/// Pure transcript + turn reducer for one (agent, session). Frames from
/// the POST stream and the parallel subscribe connection both land in
/// [applyFrame]; seq ordering dedups the overlap (handlers.go:1494) —
/// content_delta arrives with seq -1 and is never dropped.
class ChatEngine {
  final List<UiEntry> _entries = <UiEntry>[];
  TurnPhase _phase = TurnPhase.idle;
  String _statusHint = '';
  String _statusReason = '';
  int _lastSeq = -1;
  int? _earliestSeq;
  bool _hasMore = false;
  bool _historyLoading = false;
  bool _loadMoreRunning = false;
  int _counter = 0;

  /// Tool groups the user expanded (see [ChatUiState.openToolGroups]).
  final Set<String> _openGroups = <String>{};

  /// Streaming-bubble accumulator: deltas append into [_streamBuf]
  /// (O(delta)); the materialized string is cached in [_streamText] until
  /// the next append invalidates it.
  StringBuffer? _streamBuf;
  String? _streamText;
  int _debugFrames = 0;
  String _debugLastEvent = '';
  String _debugLastBus = '';
  final Map<String, int> _debugTypeCounts = {};

  String _key(String prefix) => '$prefix-${_counter++}';

  ChatUiState snapshot() {
    _flushStreamText();
    return ChatUiState(
        entries: List.unmodifiable(_entries),
        phase: _phase,
        statusHint: _statusHint,
        statusReason: _statusReason,
        lastSeq: _lastSeq,
        historyLoading: _historyLoading,
        historyHasMore: _hasMore,
        earliestSeq: _earliestSeq,
        loadMoreRunning: _loadMoreRunning,
        openToolGroups: Set.unmodifiable(_openGroups),
        debugFrames: _debugFrames,
        debugLastEvent: _debugLastEvent,
        debugLastBus: _debugLastBus,
        debugTypeCounts: kDebugMode ? Map.unmodifiable(_debugTypeCounts) : const {},
      );
  }

  TurnPhase get phase => _phase;

  int get lastSeq => _lastSeq;

  int? get earliestSeq => _earliestSeq;

  bool get historyHasMore => _hasMore;

  bool get loadMoreRunning => _loadMoreRunning;

  /// Highest message-space seq currently rendered (history entries carry
  /// theirs; local-only entries are null). The refresh-latest gate
  /// compares this against a fresh history page's max message seq —
  /// message-space, NOT the session_events cursor (`latestEventSeq`),
  /// which prunes backwards and can sit at -1 after a failed turn, so it
  /// can never prove "nothing new".
  int? get maxMessageSeq {
    int? max;
    for (final e in _entries) {
      final s = e.seq;
      if (s != null && s >= 0 && (max == null || s > max)) max = s;
    }
    return max;
  }

  /// Read-only view of the transcript (no copy); materializes any pending
  /// streaming text first.
  List<UiEntry> get entries {
    _flushStreamText();
    return _entries;
  }

  // ---- send / steer / stop transitions (controller-driven) ----

  void beginSend(String text, List<String> images, {List<PendingAttachment> attachments = const []}) {
    _entries.add(UserEntry(
      key: _key('u'),
      text: text,
      imageUrls: List.of(images),
      attachments: List.of(attachments),
      ts: DateTime.now().millisecondsSinceEpoch,
    ));
    _statusHint = '';
    _statusReason = '';
    _phase = TurnPhase.sending;
  }

  void markStreaming() {
    if (_phase == TurnPhase.sending) _phase = TurnPhase.streaming;
  }

  /// The POST failed before any frame landed: keep the user bubble with a
  /// resend affordance. The retry sends `rollbackPendingUser: true`, which
  /// drops that same trailing unanswered user turn server-side before the
  /// fresh append (handlers.go:1377).
  void failLastSend() {
    _phase = TurnPhase.idle;
    _statusHint = '';
    _statusReason = '';
    for (var i = _entries.length - 1; i >= 0; i--) {
      final e = _entries[i];
      if (e is UserEntry && !e.pendingSteer) {
        _entries[i] = e.copyWith(failed: true);
        return;
      }
    }
  }

  void beginSteer(String text) => _entries.add(UserEntry(
        key: _key('u'),
        text: text,
        pendingSteer: true,
        ts: DateTime.now().millisecondsSinceEpoch,
      ));

  /// Steer rejected (409 — no active turn): drop the optimistic bubble;
  /// the caller falls back to a normal send.
  void dropSteer(String text) {
    for (final e in _entries.reversed) {
      if (e is UserEntry && e.pendingSteer) {
        if (e.text == text) _entries.remove(e);
        return;
      }
    }
  }

  UserEntry? takeFailedUser() {
    for (final e in _entries.reversed) {
      if (e is UserEntry && e.failed) {
        _entries.remove(e);
        return e;
      }
    }
    return null;
  }

  /// Regenerate: hand back the last real user turn so the controller can
  /// resend it (with rollback — a no-op once it has been answered).
  ({String text, List<String> images, List<PendingAttachment> attachments})?
      takeLastUserForRegenerate() {
    for (final e in _entries.reversed) {
      if (e is UserEntry && !e.pendingSteer) {
        return (text: e.text, images: e.imageUrls, attachments: e.attachments);
      }
    }
    return null;
  }

  /// In-place rewind (contract §5 rewind): drop [entryKey] and every
  /// entry after it — the server removed those turns, so the transcript
  /// must not render them either. Returns false when the key is gone (a
  /// history reload re-minted the keys meanwhile); the caller then falls
  /// back to [truncateFromSeq].
  ///
  /// `_lastSeq` is deliberately left alone: it is the subscribe cursor
  /// over session EVENTS and only ever moves forward — rewinding it would
  /// replay the removed turns' events onto the truncated transcript.
  bool truncateFrom(String entryKey) {
    final i = _entries.indexWhere((e) => e.key == entryKey);
    if (i < 0) return false;
    _entries.removeRange(i, _entries.length);
    _clearStreamState();
    // A rewind only succeeds with no turn in flight on the server; a
    // stale `reconnecting` phase here would keep send() refusing forever.
    _phase = TurnPhase.idle;
    _statusHint = '';
    _statusReason = '';
    // Expanded tool groups whose rows vanished are dead bookkeeping.
    _openGroups.removeWhere((k) => !_entries.any((e) => e.key == k));
    return true;
  }

  /// Seq-keyed twin of [truncateFrom], for a target whose local key is
  /// gone: cut from the first history entry with `seq >= [seq]` (every
  /// later entry goes with it, live ones included). False when no entry
  /// carries such a seq.
  bool truncateFromSeq(int seq) {
    final i = _entries.indexWhere((e) => (e.seq ?? -1) >= seq);
    return i < 0 ? false : truncateFrom(_entries[i].key);
  }

  void markStopping() => _phase = TurnPhase.stopping;

  void markReconnecting() {
    if (_phase == TurnPhase.sending || _phase == TurnPhase.streaming || _phase == TurnPhase.stopping) {
      _phase = TurnPhase.reconnecting;
    }
  }

  /// Explicit stop confirmed by the server: settle the turn locally. Late
  /// events from the still-open subscribe connection are seq-deduped or
  /// appended harmlessly.
  void settleStopped() => _finishTurn();

  void addLocalNotice(NoticeKind kind, String text, NoticeTone tone) =>
      _entries.add(NoticeEntry(key: _key('n'), kind: kind, text: text, tone: tone));

  void markAuthAnswered() {
    for (final e in _entries.reversed) {
      if (e is AuthPromptEntry) {
        if (!e.answered) _entries[_entries.indexOf(e)] = e.copyWith(answered: true);
        return;
      }
    }
  }

  /// Expand/collapse a tool card in place (pure UI state, rides along
  /// with the transcript so history and live turns behave identically).
  void toggleTool(String key) {
    for (var i = 0; i < _entries.length; i++) {
      final e = _entries[i];
      if (e is ToolEntry && e.key == key) {
        _entries[i] = e.copyWith(expanded: !e.expanded);
        return;
      }
    }
  }

  /// Expand/collapse a tool-group card ([groupId] = the first tool key —
  /// stable across streaming because the group only ever grows forward).
  void toggleToolGroup(String groupId) {
    if (!_openGroups.add(groupId)) _openGroups.remove(groupId);
  }

  // ---- history ----

  void beginHistoryLoad() {
    _historyLoading = true;
  }

  void setLoadMoreRunning(bool value) => _loadMoreRunning = value;

  void loadHistory(HistoryPage page, {required bool older}) {
    final batch = <UiEntry>[];
    // Round continuity across an older page's seam: the predecessor of
    // the page's first message is the oldest already-loaded entry.
    final boundary = older && _entries.isNotEmpty ? _entries.first : null;
    for (final m in page.messages) {
      _mapHistoryMessage(m, batch, boundary: boundary);
    }
    if (older) {
      _entries.insertAll(0, batch);
    } else {
      _entries
        ..clear()
        ..addAll(batch);
      _clearStreamState();
      // Reconcile with server truth rather than unconditionally dropping
      // to idle: a refresh / rewind resync / pull-for-latest while the
      // server still has a turn running must keep the working phase (Stop
      // button + typing status) instead of flipping back to an idle Send.
      // A local `sending` phase (POST dispatched, no frame yet) also wins
      // over a history read that raced ahead of the POST.
      if (page.turnInFlight) {
        if (_phase == TurnPhase.idle || _phase == TurnPhase.stopping) {
          _phase = TurnPhase.streaming;
        }
      } else if (_phase != TurnPhase.sending) {
        _phase = TurnPhase.idle;
        _statusHint = '';
        _statusReason = '';
      }
    }
    _historyLoading = false;
    _hasMore = page.hasMore;
    _earliestSeq = page.earliestSeq > 0 ? page.earliestSeq : null;
    for (final m in page.messages) {
      final seq = m.seq;
      if (seq != null && seq > _lastSeq) _lastSeq = seq;
    }
    final latest = page.latestSeq;
    if (latest != null && latest > _lastSeq) _lastSeq = latest;
  }

  /// Offline cache replay (ticket 11): cached recent messages become
  /// entries directly, headed by an offline banner; the seq cursor stays
  /// at -1 so a later online history load re-syncs cleanly.
  void loadCachedMessages(List<dynamic> messages) {
    _entries.clear();
    _clearStreamState();
    _entries.add(const NoticeEntry(
        key: 'cache-banner', kind: NoticeKind.offlineCache, text: '', tone: NoticeTone.info));
    for (final m in messages) {
      if (m.kind.isNotEmpty) {
        _entries.add(NoticeEntry(
          key: _key('n'),
          kind: switch (m.kind) {
            'serverError' => NoticeKind.serverError,
            'stopped' => NoticeKind.stopped,
            'compaction' => NoticeKind.compaction,
            'turnAborted' => NoticeKind.turnAborted,
            _ => NoticeKind.historyError,
          },
          text: m.content,
          tone: NoticeTone.warn,
        ));
      } else if (m.role == 'user') {
        _entries.add(UserEntry(
            key: _key('u'),
            text: m.content,
            imageUrls: m.imageUrls,
            attachments: m.attachments,
            senderChannel: m.senderChannel,
            ts: m.ts));
      } else if (m.role == 'assistant') {
        _entries.add(AssistantEntry(key: _key('a'), text: m.content, ts: m.ts));
      }
    }
    _historyLoading = false;
    _hasMore = false;
    _phase = TurnPhase.idle;
  }

  void _mapHistoryMessage(HistoryMessage m, List<UiEntry> batch, {UiEntry? boundary}) {
    switch (m.kind) {
      case 'turn_aborted_notice':
        batch.add(NoticeEntry(key: _key('n'), kind: NoticeKind.turnAborted, text: m.content, tone: NoticeTone.warn));
        return;
      case 'compaction_notice':
        batch.add(NoticeEntry(key: _key('n'), kind: NoticeKind.compaction, text: m.content, tone: NoticeTone.info));
        return;
    }
    switch (m.role) {
      case 'user':
        if (m.content.isEmpty && m.imageUrls.isEmpty) return;
        batch.add(UserEntry(
            key: _key('u'),
            text: m.content,
            imageUrls: m.imageUrls,
            senderChannel: m.senderChannel,
            ts: m.timestamp,
            seq: m.seq));
      case 'assistant':
        if (m.content.isNotEmpty) {
          batch.add(AssistantEntry(key: _key('a'), text: m.content, ts: m.timestamp, seq: m.seq));
        }
        for (final tc in m.toolCalls) {
          // Same dirty-row defense as applyFrame: a nameless tool call
          // renders as a card stuck running forever.
          if (tc.name.isEmpty) continue;
          // The cards carry their assistant message's seq: a seq-keyed
          // rewind cut (truncateFromSeq) must take them with that message.
          batch.add(ToolEntry(
            key: 'tc-${tc.id}',
            name: tc.name,
            arguments: tc.arguments,
            round: _roundForNextTool(batch.isNotEmpty ? batch.last : boundary),
            seq: m.seq,
          ));
        }
      case 'tool':
        // Pair with the call card the preceding assistant entry created;
        // unmatched results (partial page window) become standalone cards.
        final target = 'tc-${m.toolCallId}';
        for (final e in batch.reversed) {
          if (e is ToolEntry && e.key == target && e.result == null) {
            batch[batch.indexOf(e)] = e.copyWith(result: m.content);
            return;
          }
        }
        for (final e in _entries.reversed) {
          if (e is ToolEntry && e.key == target && e.result == null) {
            _entries[_entries.indexOf(e)] = e.copyWith(result: m.content);
            return;
          }
        }
        batch.add(ToolEntry(key: target, name: m.name, result: m.content, seq: m.seq));
    }
  }

  // ---- SSE frames ----

  FrameEffects applyFrame(int? frameId, Map<String, dynamic> payload, {String tag = ''}) {
    if (kDebugMode) {
      // On-screen diagnostics only; release builds skip the per-frame
      // string interpolation and map write entirely.
      _debugFrames++;
      final dbgType = payload['type'] as String? ?? 'bus';
      _debugTypeCounts['$dbgType$tag'] = (_debugTypeCounts['$dbgType$tag'] ?? 0) + 1;
      if (dbgType == 'bus') {
        final t = payload['text'];
        if (t is String && t.isNotEmpty) {
          _debugLastBus = truncateChars(t, 48, suffix: '');
        }
      }
      _debugLastEvent = '$dbgType$tag@${payload['seq'] ?? frameId ?? '-'}';
    }
    final rawSeq = payload['seq'];
    final seq = rawSeq is int ? rawSeq : rawSeq is num ? rawSeq.toInt() : null;
    if (seq != null && seq >= 0) {
      if (seq <= _lastSeq) {
        _debugTypeCounts['DROPPED$tag'] = (_debugTypeCounts['DROPPED$tag'] ?? 0) + 1;
        return const FrameEffects(); // replay overlap
      }
      _lastSeq = seq;
    } else if (frameId != null && frameId >= 0) {
      if (frameId <= _lastSeq) return const FrameEffects();
      _lastSeq = frameId;
    }
    final type = payload['type'];
    // Progress means it is over: the subscribe re-anchor healed the
    // client link (web parity, chat-screen.tsx:1098), and the same frame
    // is the server's upstream retry tier reporting success. Clear on ANY
    // typed frame (web chat-screen.tsx:1233) instead of sticking until
    // `done`; the server's own `reconnecting` event and untyped legacy
    // bus frames are not this turn's progress and keep the indicator up.
    if (type is String && type != 'reconnecting') {
      if (_phase == TurnPhase.reconnecting) _phase = TurnPhase.streaming;
      _statusHint = '';
      _statusReason = '';
    }
    final data = payload['data'];
    final map = data is Map ? data : const <String, dynamic>{};
    switch (type) {
      case 'content_delta':
        final delta = map['delta'];
        if (delta is String && delta.isNotEmpty) _appendDelta(delta);
      case 'content':
        final content = map['content'];
        _commitContent(content is String ? content : '');
      case 'tool_call':
        final id = map['id'];
        final name = map['name'] as String? ?? '';
        // Frames without a name are legacy dirty rows replayed from the
        // server's session_events log (early synthetic memory_search
        // events persisted before the name field existed). They render
        // as a nameless card stuck "running" forever — drop them.
        if (name.isEmpty) break;
        _entries.add(ToolEntry(
          key: 'tc-${id ?? _key('t')}',
          name: name,
          arguments: map['arguments'] as String? ?? '',
          round: _roundForNextTool(_entries.isEmpty ? null : _entries.last),
        ));
      case 'tool_result':
        final id = map['id'];
        _attachToolResult(
          'tc-${id ?? _key('t')}',
          map['name'] as String? ?? '',
          map['result'] as String? ?? '',
        );
      case 'steer':
        _echoSteer(map['content'] as String? ?? '');
      case 'session_title':
        return const FrameEffects(titleChanged: true);
      case 'compaction_notice':
        _entries.add(NoticeEntry(
          key: _key('n'),
          kind: NoticeKind.compaction,
          text: map['content'] as String? ?? '',
          tone: NoticeTone.info,
        ));
      case 'rewind':
        // A rewind completed somewhere (contract §5 multi-device sync —
        // the subscribe connection delivers it live and on ?since=
        // replay alike). The local cut is best-effort: entries built on
        // the live path carry no seq, so the seq-keyed match can miss —
        // the transcriptReset effect makes the controller resync from
        // history regardless (server truth wins). beforeSeq 0 = rewind
        // everything is legal (server archives start at seq 0).
        final raw = map['beforeSeq'];
        final beforeSeq = raw is int ? raw : raw is num ? raw.toInt() : -1;
        if (beforeSeq >= 0) truncateFromSeq(beforeSeq);
        return const FrameEffects(transcriptReset: true);
      case 'reconnecting':
        final attempt = map['attempt'];
        if (attempt is int) _statusHint = '$attempt';
        final reason = map['reason'];
        _statusReason = reason is String ? reason : '';
      case 'auth_prompt':
        final description = map['description'] as String? ?? '';
        _entries.add(AuthPromptEntry(
          key: _key('auth'),
          description: description,
          options: _authOptions(map['options']),
        ));
        return FrameEffects(authPrompt: description);
      case 'error':
        _notice(map['message'] as String? ?? '', NoticeKind.serverError, NoticeTone.error);
      case 'done':
        _finishTurn();
        return const FrameEffects(turnDone: true);
      default:
        // Frames without a `type` envelope are legacy bus traffic —
        // typing indicators from other tabs, pre-hub cron replies. The
        // web client ignores them; rendering them dumps "Typing…" noise
        // into the transcript, so we ignore them too.
        break;
    }
    return const FrameEffects();
  }

  void _appendDelta(String delta) {
    final last = _entries.isNotEmpty ? _entries.last : null;
    if (last is AssistantEntry && last.streaming) {
      // Accumulate in a buffer: `text + delta` per token would copy the
      // whole reply once per delta — O(L²) over a long answer.
      _streamBuf ??= StringBuffer(last.text);
      _streamBuf!.write(delta);
      _streamText = null;
    } else {
      _entries.add(AssistantEntry(
        key: _key('a'),
        text: delta,
        streaming: true,
        ts: DateTime.now().millisecondsSinceEpoch,
      ));
      _streamBuf = StringBuffer(delta);
      _streamText = delta;
      markStreaming();
    }
  }

  /// Materializes the streaming bubble's buffered text into its entry so
  /// readers of [entries]/[snapshot] see the full accumulated answer.
  void _flushStreamText() {
    final buf = _streamBuf;
    if (buf == null || _streamText != null) return;
    final last = _entries.isNotEmpty ? _entries.last : null;
    if (last is AssistantEntry && last.streaming) {
      _streamText = buf.toString();
      _entries[_entries.length - 1] = last.copyWith(text: _streamText);
    } else {
      _streamText = buf.toString();
    }
  }

  void _clearStreamState() {
    _streamBuf = null;
    _streamText = null;
  }

  void _commitContent(String content) {
    // Find the (single) in-progress delta bubble, skipping over entries a
    // mid-stream steer echo may have appended, and replace it with the
    // authoritative full text. Only one streaming bubble exists at a time.
    for (var i = _entries.length - 1; i >= 0; i--) {
      final e = _entries[i];
      if (e is! AssistantEntry) continue;
      if (e.streaming) {
        _entries[i] = e.copyWith(text: content, streaming: false);
        _clearStreamState();
        return;
      }
      break; // newest assistant entry is committed → this is a new segment
    }
    if (content.isNotEmpty) {
      _entries.add(AssistantEntry(
        key: _key('a'),
        text: content,
        ts: DateTime.now().millisecondsSinceEpoch,
      ));
    }
  }

  void _attachToolResult(String key, String name, String result) {
    for (final e in _entries.reversed) {
      if (e is ToolEntry && e.key == key && e.result == null) {
        _entries[_entries.indexOf(e)] = e.copyWith(result: result);
        return;
      }
    }
    _entries.add(ToolEntry(key: key, name: name, result: result));
  }

  /// Round for the next tool call given the run's current last entry —
  /// the parallel-vs-serial rule lives on [ToolEntry.round].
  int _roundForNextTool(UiEntry? last) => switch (last) {
        ToolEntry t => t.result == null ? t.round : t.round + 1,
        _ => 1,
      };

  void _echoSteer(String content) {
    if (content.isEmpty) return;
    for (var i = _entries.length - 1; i >= 0; i--) {
      final e = _entries[i];
      if (e is! UserEntry) continue;
      if (!e.pendingSteer) break;
      if (e.text == content) {
        _entries[i] = e.copyWith(pendingSteer: false);
        return;
      }
    }
    _entries.add(UserEntry(
      key: _key('u'),
      text: content,
      ts: DateTime.now().millisecondsSinceEpoch,
    ));
  }

  void _notice(String text, NoticeKind kind, NoticeTone tone) =>
      _entries.add(NoticeEntry(key: _key('n'), kind: kind, text: text, tone: tone));

  void _finishTurn() {
    for (var i = _entries.length - 1; i >= 0; i--) {
      final e = _entries[i];
      if (e is AssistantEntry && e.streaming) {
        _flushStreamText();
        _entries[i] = e.copyWith(streaming: false);
        break;
      }
      if (e is AssistantEntry) break;
    }
    _clearStreamState();
    _phase = TurnPhase.idle;
    _statusHint = '';
    _statusReason = '';
  }

  List<AuthPromptOption> _authOptions(Object? raw) {
    final out = <AuthPromptOption>[];
    if (raw is List) {
      for (final o in raw) {
        if (o is Map) {
          final cmd = o['cmd'];
          if (cmd is String && cmd.isNotEmpty) {
            out.add(AuthPromptOption(
              cmd: cmd,
              labelZh: o['label_zh'] as String? ?? cmd,
              labelEn: o['label_en'] as String? ?? cmd,
            ));
          }
        }
      }
    }
    return out;
  }
}

/// Images an entry contributes to the conversation lightbox: user
/// attachments first, then markdown inline images (both `![]()` and
/// `<img src>` forms, matching what the markdown renderer accepts), in
/// order. One definition beside the entries themselves, so a future
/// image-bearing entry type edits one place.
extension UiEntryGalleryImages on UiEntry {
  List<String> get galleryImages => switch (this) {
        UserEntry u => [...u.imageUrls, ..._mdImageSrcs(u.text)],
        AssistantEntry a => _mdImageSrcs(a.text),
        _ => const [],
      };
}

List<String> _mdImageSrcs(String text) => [
      for (final m in _mdImageRe.allMatches(text)) m.group(1)!,
      for (final m in _imgTagRe.allMatches(text)) m.group(1)!,
    ];

final RegExp _mdImageRe = RegExp(r'!\[[^\]]*\]\(([^)\s]+)(?:\s+"[^"]*")?\)');
final RegExp _imgTagRe = RegExp(r'<img[^>]*\ssrc="([^"]+)"', caseSensitive: false);
