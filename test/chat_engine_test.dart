import 'package:flutter_test/flutter_test.dart';

import 'package:fluctio_android/chat/chat_engine.dart';
import 'package:fluctio_android/chat/models.dart';

ChatEngine _primed({int seq = -1}) {
  final e = ChatEngine();
  if (seq >= 0) {
    e.loadHistory(HistoryPage(messages: [], earliestSeq: 0, hasMore: false, latestSeq: seq),
        older: false);
  }
  return e;
}

void main() {
  group('streaming turns', () {
    test('deltas accumulate, content commits the segment', () {
      final e = ChatEngine();
      e.beginSend('hi', const []);
      e.applyFrame(null, {'seq': 1, 'type': 'content_delta', 'data': {'delta': 'Hel'}});
      e.applyFrame(null, {'seq': -1, 'type': 'content_delta', 'data': {'delta': 'lo'}});
      var state = e.snapshot();
      expect(state.phase, TurnPhase.streaming);
      expect(state.entries.last, isA<AssistantEntry>());
      expect((state.entries.last as AssistantEntry).text, 'Hello');
      expect((state.entries.last as AssistantEntry).streaming, isTrue);

      e.applyFrame(2, {'seq': 2, 'type': 'content', 'data': {'content': 'Hello world'}});
      state = e.snapshot();
      final last = state.entries.last as AssistantEntry;
      expect(last.text, 'Hello world');
      expect(last.streaming, isFalse);
    });

    test('multi-iteration turns: second delta batch opens a new segment', () {
      final e = _primed(seq: 2);
      e.beginSend('q', const []);
      e.applyFrame(3, {'seq': 3, 'type': 'content', 'data': {'content': 'part 1'}});
      e.applyFrame(null, {'seq': -1, 'type': 'content_delta', 'data': {'delta': 'part 2'}});
      e.applyFrame(4, {'seq': 4, 'type': 'content', 'data': {'content': 'part 2 final'}});
      e.applyFrame(5, {'seq': 5, 'type': 'done'});
      final state = e.snapshot();
      final assistants = state.entries.whereType<AssistantEntry>().toList();
      expect(assistants.length, 2);
      expect(assistants[0].text, 'part 1');
      expect(assistants[1].text, 'part 2 final');
      expect(state.phase, TurnPhase.idle);
    });

    test('done commits a still-streaming bubble', () {
      final e = _primed();
      e.beginSend('q', const []);
      e.applyFrame(null, {'seq': -1, 'type': 'content_delta', 'data': {'delta': 'partial'}});
      final effects = e.applyFrame(9, {'seq': 9, 'type': 'done'});
      expect(effects.turnDone, isTrue);
      final last = e.snapshot().entries.last as AssistantEntry;
      expect(last.text, 'partial');
      expect(last.streaming, isFalse);
      expect(e.snapshot().phase, TurnPhase.idle);
    });
  });

  group('seq dedup', () {
    test('replayed frames (seq <= lastSeq) are skipped', () {
      final e = _primed(seq: 10);
      e.applyFrame(5, {'seq': 5, 'type': 'content', 'data': {'content': 'old'}});
      e.applyFrame(10, {'seq': 10, 'type': 'content', 'data': {'content': 'also old'}});
      expect(e.snapshot().entries.whereType<AssistantEntry>(), isEmpty);
      e.applyFrame(11, {'seq': 11, 'type': 'content', 'data': {'content': 'new'}});
      expect((e.snapshot().entries.last as AssistantEntry).text, 'new');
    });

    test('content_delta (seq -1) is never treated as a replay', () {
      final e = _primed(seq: 100);
      e.beginSend('q', const []);
      e.applyFrame(null, {'seq': -1, 'type': 'content_delta', 'data': {'delta': 'x'}});
      expect((e.snapshot().entries.last as AssistantEntry).text, 'x');
    });

    test('id line dedups frames whose JSON seq is missing', () {
      final e = _primed(seq: 3);
      e.applyFrame(3, {'type': 'content', 'data': {'content': 'dupe'}});
      expect(e.snapshot().entries.whereType<AssistantEntry>(), isEmpty);
      e.applyFrame(4, {'type': 'content', 'data': {'content': 'live'}});
      expect((e.snapshot().entries.last as AssistantEntry).text, 'live');
    });
  });

  group('tools', () {
    test('tool_call then tool_result pair by id', () {
      final e = _primed();
      e.beginSend('q', const []);
      e.applyFrame(1, {'seq': 1, 'type': 'tool_call', 'data': {'id': 'c1', 'name': 'search', 'arguments': '{"q":"x"}'}});
      e.applyFrame(2, {'seq': 2, 'type': 'tool_result', 'data': {'id': 'c1', 'name': 'search', 'result': 'hits'}});
      final tools = e.snapshot().entries.whereType<ToolEntry>().toList();
      expect(tools.length, 1);
      expect(tools[0].result, 'hits');
      expect(tools[0].arguments, '{"q":"x"}');
    });

    test('orphan tool_result becomes a standalone card', () {
      final e = _primed();
      e.applyFrame(1, {'seq': 1, 'type': 'tool_result', 'data': {'id': 'zz', 'name': 'exec', 'result': 'out'}});
      final tools = e.snapshot().entries.whereType<ToolEntry>().toList();
      expect(tools.length, 1);
      expect(tools[0].result, 'out');
    });

    test('nameless tool_call frames (dirty session_events replays) are dropped',
        () {
      // Real-world dirty row shape replayed from the server's event log:
      // early synthetic memory_search events were persisted without a
      // name — they used to render as a "工具调用" card stuck running.
      final e = _primed();
      e.applyFrame(1, {
        'seq': 1,
        'type': 'tool_call',
        'data': {'id': 'synth-memory_search', 'arguments': '[object Object]'},
      });
      expect(e.snapshot().entries.whereType<ToolEntry>(), isEmpty);

      e.applyFrame(2, {
        'seq': 2,
        'type': 'tool_call',
        'data': {
          'id': 'synth-memory_search',
          'name': 'memory_search',
          'arguments': '{"query":"好","limit":3}',
        },
      });
      final tools = e.snapshot().entries.whereType<ToolEntry>().toList();
      expect(tools.single.name, 'memory_search');
      expect(tools.single.arguments, '{"query":"好","limit":3}');
    });

    test('toggleTool flips expanded', () {
      final e = _primed();
      e.applyFrame(1, {'seq': 1, 'type': 'tool_call', 'data': {'id': 'c1', 'name': 'n'}});
      e.toggleTool('tc-c1');
      expect((e.snapshot().entries.whereType<ToolEntry>().single).expanded, isTrue);
    });
  });

  group('tool rounds (ToolRoundsBundle parity)', () {
    test('live: parallel calls share a round, post-result call starts the next', () {
      final e = _primed();
      e.beginSend('q', const []);
      e.applyFrame(1, {'seq': 1, 'type': 'tool_call', 'data': {'id': 'a', 'name': 'exec'}});
      e.applyFrame(2, {'seq': 2, 'type': 'tool_call', 'data': {'id': 'b', 'name': 'exec'}});
      // The agent loop waits for the whole round's results before the
      // next call — c can only land after both.
      e.applyFrame(3, {'seq': 3, 'type': 'tool_result', 'data': {'id': 'a', 'name': 'exec', 'result': 'r'}});
      e.applyFrame(4, {'seq': 4, 'type': 'tool_result', 'data': {'id': 'b', 'name': 'exec', 'result': 'r'}});
      e.applyFrame(5, {'seq': 5, 'type': 'tool_call', 'data': {'id': 'c', 'name': 'write_file'}});
      final tools = e.snapshot().entries.whereType<ToolEntry>().toList();
      expect(tools.map((t) => t.round), [1, 1, 2]);
    });

    test('history: one round per assistant toolCalls batch, results pair in place', () {
      final e = ChatEngine();
      e.loadHistory(
          HistoryPage(
            earliestSeq: 0,
            hasMore: false,
            messages: [
              HistoryMessage(role: 'user', seq: 1, content: 'q'),
              HistoryMessage(role: 'assistant', seq: 2, content: '', toolCalls: [
                ToolCallData(id: 'a', name: 'exec'),
                ToolCallData(id: 'b', name: 'exec'),
              ]),
              HistoryMessage(role: 'tool', toolCallId: 'a', name: 'exec', content: 'r1'),
              HistoryMessage(role: 'tool', toolCallId: 'b', name: 'exec', content: 'r2'),
              HistoryMessage(role: 'assistant', seq: 3, content: '', toolCalls: [
                ToolCallData(id: 'c', name: 'write_file'),
              ]),
              HistoryMessage(role: 'tool', toolCallId: 'c', name: 'write_file', content: 'r3'),
              HistoryMessage(role: 'assistant', seq: 4, content: 'done'),
            ],
          ),
          older: false);
      final tools = e.snapshot().entries.whereType<ToolEntry>().toList();
      expect(tools.length, 3);
      expect(tools.map((t) => t.round), [1, 1, 2]);
      expect(tools.map((t) => t.result), ['r1', 'r2', 'r3']);
    });

    test('toggleToolGroup rides the snapshot as openToolGroups', () {
      final e = _primed();
      e.applyFrame(1, {'seq': 1, 'type': 'tool_call', 'data': {'id': 'a', 'name': 'exec'}});
      e.applyFrame(2, {'seq': 2, 'type': 'tool_call', 'data': {'id': 'b', 'name': 'exec'}});
      e.toggleToolGroup('tc-a');
      expect(e.snapshot().openToolGroups, {'tc-a'});
      e.toggleToolGroup('tc-a');
      expect(e.snapshot().openToolGroups, isEmpty);
    });
  });

  group('steer / auth / notices', () {
    test('steer echo dedups the optimistic pending bubble', () {
      final e = _primed();
      e.beginSend('q', const []);
      e.beginSteer('more input');
      e.applyFrame(1, {'seq': 1, 'type': 'steer', 'data': {'content': 'more input'}});
      final users = e.snapshot().entries.whereType<UserEntry>().toList();
      expect(users.where((u) => u.text == 'more input').length, 1);
      expect(users.where((u) => u.text == 'more input').single.pendingSteer, isFalse);
    });

    test('unmatched steer echo appends a user bubble', () {
      final e = _primed();
      e.applyFrame(1, {'seq': 1, 'type': 'steer', 'data': {'content': 'from web tab'}});
      expect(e.snapshot().entries.whereType<UserEntry>().single.text, 'from web tab');
    });

    test('dropSteer removes only the matching pending bubble', () {
      final e = _primed();
      e.beginSend('q', const []);
      e.beginSteer('x');
      e.dropSteer('x');
      expect(e.snapshot().entries.where((u) => u is UserEntry && u.pendingSteer), isEmpty);
    });

    test('auth_prompt parses options and markAuthAnswered flags it', () {
      final e = _primed();
      e.applyFrame(1, {
        'seq': 1,
        'type': 'auth_prompt',
        'data': {
          'description': 'run rm -rf',
          'options': [
            {'cmd': '/yes', 'label_zh': '授权执行', 'label_en': 'Approve'},
            {'cmd': '/no', 'label_zh': '拒绝', 'label_en': 'Deny'},
          ],
        },
      });
      final card = e.snapshot().entries.whereType<AuthPromptEntry>().single;
      expect(card.options.length, 2);
      expect(card.options.first.label('zh'), '授权执行');
      expect(card.options.first.label('en'), 'Approve');
      e.markAuthAnswered();
      expect((e.snapshot().entries.whereType<AuthPromptEntry>().single).answered, isTrue);
    });

    test('error event → serverError notice; session_title → effect', () {
      final e = _primed();
      e.applyFrame(1, {'seq': 1, 'type': 'error', 'data': {'message': 'boom'}});
      final notice = e.snapshot().entries.whereType<NoticeEntry>().single;
      expect(notice.kind, NoticeKind.serverError);
      expect(notice.text, 'boom');

      final fx = e.applyFrame(2,
          {'seq': 2, 'type': 'session_title', 'data': {'sessionKey': 's-1', 'title': 'New title'}});
      expect(fx.titleChanged, isTrue);
    });

    test('legacy bus frames (no type) are ignored, not rendered', () {
      final e = _primed();
      e.applyFrame(null, {'text': '616852424:1727714683780-0; Typing...', 'parseMode': 'text'});
      e.applyFrame(null, {'text': '', 'parseMode': 'text'});
      expect(e.snapshot().entries, isEmpty);
    });
  });

  group('send lifecycle', () {
    test('failLastSend flags the bubble for resend; takeFailedUser reclaims it', () {
      final e = _primed();
      e.beginSend('hello', const []);
      e.failLastSend();
      var user = e.snapshot().entries.whereType<UserEntry>().single;
      expect(user.failed, isTrue);
      expect(e.snapshot().phase, TurnPhase.idle);

      final reclaimed = e.takeFailedUser();
      expect(reclaimed!.text, 'hello');
      expect(e.snapshot().entries.whereType<UserEntry>(), isEmpty);
    });

    test('takeLastUserForRegenerate returns the last non-steer user turn', () {
      final e = _primed();
      e.beginSend('first', const []);
      e.applyFrame(1, {'seq': 1, 'type': 'done'});
      e.beginSteer('mid');
      final last = e.takeLastUserForRegenerate();
      expect(last!.text, 'first');
    });

    test('disconnect never settles a turn: markReconnecting keeps it active', () {
      final e = _primed();
      e.beginSend('q', const []);
      e.applyFrame(null, {'seq': -1, 'type': 'content_delta', 'data': {'delta': 'partial'}});
      e.markReconnecting();
      final state = e.snapshot();
      expect(state.phase, TurnPhase.reconnecting);
      expect(state.turnActive, isTrue);
      // Finish arrives over subscribe with a later seq.
      e.applyFrame(7, {'seq': 7, 'type': 'done'});
      expect(e.snapshot().phase, TurnPhase.idle);
    });

    test('progress frames recover streaming after reconnecting', () {
      final e = _primed();
      e.beginSend('q', const []);
      e.applyFrame(null, {'seq': -1, 'type': 'content_delta', 'data': {'delta': 'partial'}});
      e.markReconnecting();
      // Server's own reconnecting tier (upstream retries) only refreshes
      // the hint; the banner is a client-disconnect marker.
      e.applyFrame(null, {
        'seq': -1,
        'type': 'reconnecting',
        'data': {'attempt': 3, 'reason': 'rate_limit'}
      });
      expect(e.snapshot().statusHint, '3');
      expect(e.snapshot().statusReason, 'rate_limit');
      // Subscribe re-anchor delivers progress: the banner clears (web
      // parity, chat-screen.tsx:1098) instead of sticking until done.
      e.applyFrame(null, {'seq': -1, 'type': 'content_delta', 'data': {'delta': ' more'}});
      final state = e.snapshot();
      expect(state.phase, TurnPhase.streaming);
      expect(state.statusHint, isEmpty);
      expect(state.statusReason, isEmpty);
      e.applyFrame(7, {'seq': 7, 'type': 'done'});
      expect(e.snapshot().phase, TurnPhase.idle);
    });

    test('an upstream rate-limit retry clears on the first progress frame', () {
      // The server retries its provider call mid-stream (contract §4
      // `reconnecting`); the turn itself never lost the client link, so
      // the phase stays streaming and the pill is the only indicator.
      final e = _primed();
      e.beginSend('q', const []);
      e.applyFrame(null, {'seq': -1, 'type': 'content_delta', 'data': {'delta': 'partial'}});
      e.applyFrame(null, {
        'seq': -1,
        'type': 'reconnecting',
        'data': {'attempt': 2, 'reason': 'rate_limit'}
      });
      var state = e.snapshot();
      expect(state.phase, TurnPhase.streaming);
      expect(state.statusHint, '2');
      expect(state.statusReason, 'rate_limit');
      e.applyFrame(null, {'seq': -1, 'type': 'content_delta', 'data': {'delta': ' resumed'}});
      state = e.snapshot();
      expect(state.statusHint, isEmpty);
      expect(state.statusReason, isEmpty);
      expect(state.phase, TurnPhase.streaming);
      e.applyFrame(7, {'seq': 7, 'type': 'done'});
      expect(e.snapshot().phase, TurnPhase.idle);
    });

    test('a connection-class retry carries no rate-limit reason', () {
      final e = _primed();
      e.beginSend('q', const []);
      e.applyFrame(null, {'seq': -1, 'type': 'reconnecting', 'data': {'attempt': 2}});
      expect(e.snapshot().statusHint, '2');
      expect(e.snapshot().statusReason, isEmpty);
    });

    test('explicit stop settles locally', () {
      final e = _primed();
      e.beginSend('q', const []);
      e.applyFrame(null, {'seq': -1, 'type': 'content_delta', 'data': {'delta': 'partial'}});
      e.markStopping();
      e.addLocalNotice(NoticeKind.stopped, '', NoticeTone.warn);
      e.settleStopped();
      final state = e.snapshot();
      expect(state.phase, TurnPhase.idle);
      expect((state.entries.whereType<AssistantEntry>().single).text, 'partial');
    });
  });

  group('history', () {
    test('maps roles, pairs tool results, notices carry no seq', () {
      final e = ChatEngine();
      e.loadHistory(
        HistoryPage(
          latestSeq: 30,
          earliestSeq: 2,
          hasMore: true,
          messages: const [
            HistoryMessage(role: 'user', content: 'q1', seq: 2, timestamp: 1),
            HistoryMessage(role: 'assistant', content: '', seq: 3, toolCalls: [
              ToolCallData(id: 'c1', name: 'search', arguments: '{}'),
            ]),
            HistoryMessage(role: 'tool', content: 'hits', name: 'search', toolCallId: 'c1', seq: 4),
            HistoryMessage(role: 'assistant', content: 'answer', seq: 5),
            HistoryMessage(role: 'assistant', kind: 'compaction_notice', content: 'compressed'),
            HistoryMessage(role: 'user', kind: 'turn_aborted_notice', content: 'turn aborted'),
          ],
        ),
        older: false,
      );
      final state = e.snapshot();
      // user, tool card, assistant, compaction notice, abort notice
      expect(state.entries.length, 5);
      final tool = state.entries.whereType<ToolEntry>().single;
      expect(tool.result, 'hits');
      expect(state.entries.whereType<NoticeEntry>().map((n) => n.kind),
          containsAll([NoticeKind.compaction, NoticeKind.turnAborted]));
      expect(state.historyHasMore, isTrue);
      expect(state.earliestSeq, 2);
      // Resume cursor comes from latestEventSeq (30), not the message max (5).
      expect(state.lastSeq, 30);
    });

    test('HistoryMessage.fromJson parses sender metadata', () {
      final m = HistoryMessage.fromJson(const {
        'role': 'user',
        'content': 'hi',
        'seq': 7,
        'senderName': 'idoubi',
        'senderChannel': 'wechat',
      });
      expect(m.senderName, 'idoubi');
      expect(m.senderChannel, 'wechat');
      // Own sends carry no sender block at all.
      expect(HistoryMessage.fromJson(const {'role': 'user', 'content': 'own'}).senderChannel, isNull);
    });

    test('user entries carry their IM sender channel through to the badge', () {
      final e = ChatEngine();
      e.loadHistory(
        HistoryPage(
          earliestSeq: 1,
          hasMore: false,
          messages: const [
            HistoryMessage(role: 'user', content: 'from wechat group', seq: 1, senderChannel: 'wechat'),
            HistoryMessage(role: 'user', content: 'own send', seq: 2),
          ],
        ),
        older: false,
      );
      final users = e.snapshot().entries.whereType<UserEntry>().toList();
      expect(users[0].senderChannel, 'wechat');
      expect(users[1].senderChannel, isNull);
    });

    test('nameless toolCalls in history are skipped (dirty-row defense)', () {
      final e = ChatEngine();
      e.loadHistory(
        HistoryPage(
          earliestSeq: 1,
          hasMore: false,
          messages: const [
            HistoryMessage(role: 'assistant', content: '', toolCalls: [
              ToolCallData(id: 'synth-memory_search', name: '', arguments: '[object Object]'),
              ToolCallData(id: 'c2', name: 'exec', arguments: '{}'),
            ]),
          ],
        ),
        older: false,
      );
      final tools = e.snapshot().entries.whereType<ToolEntry>().toList();
      expect(tools.single.name, 'exec');
    });

    test('pagination prepends older pages', () {
      final e = ChatEngine();
      e.loadHistory(
        const HistoryPage(
          messages: [HistoryMessage(role: 'user', content: 'new', seq: 10)],
          earliestSeq: 10,
          hasMore: true,
        ),
        older: false,
      );
      e.loadHistory(
        const HistoryPage(
          messages: [HistoryMessage(role: 'user', content: 'old', seq: 5)],
          earliestSeq: 5,
          hasMore: false,
        ),
        older: true,
      );
      final state = e.snapshot();
      expect(state.entries.length, 2);
      expect((state.entries.first as UserEntry).text, 'old');
      expect(state.historyHasMore, isFalse);
      expect(state.earliestSeq, 5);
    });

    test('multimodal user history keeps imageUrls', () {
      final e = ChatEngine();
      e.loadHistory(
        const HistoryPage(
          messages: [HistoryMessage(role: 'user', content: 'look', imageUrls: ['data:image/png;base64,AA'])],
          earliestSeq: 1,
          hasMore: false,
        ),
        older: false,
      );
      expect((e.snapshot().entries.single as UserEntry).imageUrls.single, startsWith('data:'));
    });
  });

  group('rewind broadcast (contract §5 multi-device sync)', () {
    ChatEngine loaded() => ChatEngine()
      ..loadHistory(
          HistoryPage(
            messages: const [
              HistoryMessage(role: 'user', content: 'q1', seq: 1),
              HistoryMessage(role: 'assistant', content: '', seq: 2, toolCalls: [
                ToolCallData(id: 'c1', name: 'search', arguments: '{}'),
              ]),
              HistoryMessage(role: 'tool', content: 'hits', name: 'search', toolCallId: 'c1', seq: 2),
              HistoryMessage(role: 'user', content: 'q2', seq: 3),
              HistoryMessage(role: 'assistant', content: 'a2', seq: 4),
            ],
            earliestSeq: 1,
            hasMore: false,
            latestSeq: 4,
          ),
          older: false);

    test('a rewind frame cuts every entry with seq >= beforeSeq and asks for a resync', () {
      final e = loaded();
      final effects = e.applyFrame(5, {'seq': 5, 'type': 'rewind', 'data': {'beforeSeq': 3}});
      expect(effects.transcriptReset, isTrue,
          reason: 'the local cut is best-effort; the controller reloads history regardless');
      final state = e.snapshot();
      expect(state.entries.whereType<UserEntry>().map((u) => u.text), ['q1']);
      // The paired tool card carries its assistant message's seq (2) — it
      // survives; the cut assistant answer does not.
      expect(state.entries.whereType<ToolEntry>().map((t) => t.name), ['search']);
      expect(state.entries.whereType<AssistantEntry>(), isEmpty);
      expect(state.phase, TurnPhase.idle);
      expect(state.lastSeq, 5, reason: 'the rewind event advances the subscribe cursor');
    });

    test('replaying the same rewind frame is a no-op', () {
      final e = loaded();
      e.applyFrame(5, {'seq': 5, 'type': 'rewind', 'data': {'beforeSeq': 3}});
      e.applyFrame(5, {'seq': 5, 'type': 'rewind', 'data': {'beforeSeq': 3}});
      expect(e.snapshot().entries.whereType<UserEntry>().map((u) => u.text), ['q1']);
      expect(e.lastSeq, 5);
    });

    test('beforeSeq 0 rewinds everything (server archives start at seq 0)', () {
      final e = loaded();
      e.applyFrame(5, {'seq': 5, 'type': 'rewind', 'data': {'beforeSeq': 0}});
      expect(e.snapshot().entries.whereType<UserEntry>(), isEmpty);
      expect(e.lastSeq, 5);
    });

    test('a mid-turn rewind settles the turn and drops the live tail', () {
      final e = loaded();
      e.beginSend('q3', const []);
      e.applyFrame(null, {'seq': -1, 'type': 'content_delta', 'data': {'delta': 'partial'}});
      final effects = e.applyFrame(6, {'seq': 6, 'type': 'rewind', 'data': {'beforeSeq': 3}});
      expect(effects.transcriptReset, isTrue);
      final state = e.snapshot();
      expect(state.phase, TurnPhase.idle);
      expect(state.entries.whereType<UserEntry>().map((u) => u.text), ['q1']);
      expect(state.entries.where((x) => x is AssistantEntry && x.streaming), isEmpty);
    });

    test('a pure-live transcript has no seqs to cut — it relies on the resync effect', () {
      // Regression for the first e2e rewind run: entries built on the live
      // path (optimistic user bubble + streamed answer) carry no seq, so
      // the seq-keyed cut misses entirely and the transcriptReset effect
      // (controller force-reload) is the only thing that heals the view.
      final e = ChatEngine();
      e.beginSend('q1', const []);
      e.applyFrame(null, {'seq': -1, 'type': 'content_delta', 'data': {'delta': 'partial'}});
      final effects = e.applyFrame(1, {'seq': 1, 'type': 'rewind', 'data': {'beforeSeq': 0}});
      expect(effects.transcriptReset, isTrue);
      expect(e.snapshot().entries.whereType<UserEntry>().map((u) => u.text), ['q1'],
          reason: 'the local cut cannot match seq-less entries; the reload heals instead');
    });
  });

  group('server turnInFlight reconciliation + working label', () {
    test('HistoryPage.fromJson parses turnInFlight (default false)', () {
      expect(HistoryPage.fromJson(const {'history': []}).turnInFlight, isFalse);
      expect(HistoryPage.fromJson(const {'history': [], 'turnInFlight': true}).turnInFlight, isTrue);
    });

    test('reload during a server-side turn keeps the turn active; completion settles to idle', () {
      final e = ChatEngine();
      expect(e.phase, TurnPhase.idle);
      e.loadHistory(
        const HistoryPage(
          messages: [HistoryMessage(role: 'user', content: 'long task', seq: 1)],
          earliestSeq: 1,
          hasMore: false,
          turnInFlight: true,
        ),
        older: false,
      );
      expect(e.phase, TurnPhase.streaming);
      expect(e.snapshot().turnActive, isTrue);

      e.loadHistory(
        const HistoryPage(
          messages: [
            HistoryMessage(role: 'user', content: 'long task', seq: 1),
            HistoryMessage(role: 'assistant', content: 'done', seq: 2),
          ],
          earliestSeq: 1,
          hasMore: false,
          turnInFlight: false,
        ),
        older: false,
      );
      expect(e.phase, TurnPhase.idle);
    });

    test('rewind resync while reconnecting does not downgrade the reconnecting phase', () {
      final e = ChatEngine();
      e.beginSend('q', const []);
      e.markReconnecting();
      e.loadHistory(
        const HistoryPage(messages: [], earliestSeq: 0, hasMore: false, turnInFlight: true),
        older: false,
      );
      expect(e.phase, TurnPhase.reconnecting);
    });

    test('runningToolName reports the unanswered tool in the latest run only', () {
      final e = ChatEngine();
      expect(e.snapshot().runningToolName, isNull);
      e.beginSend('q', const []);
      e.applyFrame(1, {
        'type': 'tool_call',
        'data': {'id': 't1', 'name': 'read_file', 'arguments': '{}'},
      });
      expect(e.snapshot().runningToolName, 'read_file');
      e.applyFrame(2, {
        'type': 'tool_result',
        'data': {'id': 't1', 'result': 'ok'},
      });
      expect(e.snapshot().runningToolName, isNull);
    });
  });
}
