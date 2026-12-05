import 'package:flutter_test/flutter_test.dart';

import 'package:fluctio_android/chat/chat_engine.dart';
import 'package:fluctio_android/chat/models.dart';
import 'package:fluctio_android/chat/rewind.dart';

/// Resend from an earlier user turn (contract §5 rewind): placing that
/// turn on the wire, and mirroring the server's cut in the transcript.
void main() {
  HistoryMessage user(String content, int seq) =>
      HistoryMessage(role: 'user', content: content, seq: seq);
  HistoryMessage bot(String content, int seq) =>
      HistoryMessage(role: 'assistant', content: content, seq: seq);

  String kindOf(UiEntry e) => switch (e) {
        UserEntry u => 'u:${u.text}',
        AssistantEntry a => 'a:${a.text}',
        ToolEntry t => 't:${t.name}',
        _ => '?',
      };

  group('findBeforeSeq', () {
    test('a history-loaded entry answers with its own seq', () {
      const target = UserEntry(key: 'u-1', text: 'q', seq: 4);
      expect(findBeforeSeq(entries: const [target], target: target, rows: const []), 4);
    });

    test('a live entry is the k-th same-text user row from the end', () {
      // Live entries carry no seq — everything was typed and streamed in
      // this process.
      const entries = <UiEntry>[
        UserEntry(key: 'u-0', text: 'q1'),
        AssistantEntry(key: 'a-0', text: 'a1'),
        UserEntry(key: 'u-1', text: 'q2'),
        AssistantEntry(key: 'a-1', text: 'a2'),
      ];
      final rows = [user('q1', 0), bot('a1', 1), user('q2', 2), bot('a2', 3)];
      expect(
          findBeforeSeq(entries: entries, target: entries[0] as UserEntry, rows: rows), 0);
      expect(
          findBeforeSeq(entries: entries, target: entries[2] as UserEntry, rows: rows), 2);
    });

    test('a repeated question lands on its own occurrence', () {
      const entries = <UiEntry>[
        UserEntry(key: 'u-0', text: '继续'),
        AssistantEntry(key: 'a-0', text: 'ok'),
        UserEntry(key: 'u-1', text: '继续'),
        AssistantEntry(key: 'a-1', text: 'ok'),
      ];
      final rows = [user('继续', 0), bot('ok', 1), user('继续', 2), bot('ok', 3)];
      expect(
          findBeforeSeq(entries: entries, target: entries[0] as UserEntry, rows: rows), 0);
      expect(
          findBeforeSeq(entries: entries, target: entries[2] as UserEntry, rows: rows), 2);
    });

    test('rows the client never renders do not shift the ordinal', () {
      // Runtime-injected turns sit in the archive but never become
      // bubbles; abort markers come back as notices without a seq.
      const entries = <UiEntry>[
        UserEntry(key: 'u-0', text: 'q1'),
        AssistantEntry(key: 'a-0', text: 'a1'),
        UserEntry(key: 'u-1', text: 'q2'),
        AssistantEntry(key: 'a-1', text: 'a2'),
      ];
      final rows = [
        user('q1', 0),
        user('goal_context', 1),
        const HistoryMessage(role: 'user', kind: 'turn_aborted_notice', content: 'aborted'),
        bot('a1', 2),
        user('q2', 3),
        bot('a2', 4),
      ];
      expect(
          findBeforeSeq(entries: entries, target: entries[0] as UserEntry, rows: rows), 0);
    });

    test('a failed local send is not counted — the server never stored it', () {
      const entries = <UiEntry>[
        UserEntry(key: 'u-0', text: 'q'),
        AssistantEntry(key: 'a-0', text: 'a'),
        UserEntry(key: 'u-1', text: 'q', failed: true),
      ];
      final rows = [user('q', 0), bot('a', 1)];
      expect(
          findBeforeSeq(entries: entries, target: entries[0] as UserEntry, rows: rows), 0);
    });

    test('the breadcrumb the server files above an attachment turn still matches', () {
      const entries = <UiEntry>[UserEntry(key: 'u-0', text: '买牛奶')];
      final rows = [user('[Attached: /workspace/list.pdf]\n买牛奶', 5)];
      expect(
          findBeforeSeq(entries: entries, target: entries[0] as UserEntry, rows: rows), 5);
    });

    test('an image-only turn lines up by ordinal over every user row', () {
      const entries = <UiEntry>[
        UserEntry(key: 'u-0', text: ''),
        AssistantEntry(key: 'a-0', text: 'a'),
        UserEntry(key: 'u-1', text: 'x'),
        AssistantEntry(key: 'a-1', text: 'a'),
      ];
      final rows = [user('[image]', 0), bot('a', 1), user('x', 2), bot('a', 3)];
      expect(
          findBeforeSeq(entries: entries, target: entries[0] as UserEntry, rows: rows), 0);
    });

    test('null while the rows do not reach the target — the caller pages on', () {
      const entries = <UiEntry>[
        UserEntry(key: 'u-0', text: 'q1'),
        AssistantEntry(key: 'a-0', text: 'a1'),
        UserEntry(key: 'u-1', text: 'q2'),
      ];
      expect(
          findBeforeSeq(entries: entries, target: entries[0] as UserEntry, rows: [user('q2', 2)]),
          isNull);
    });

    test('a target whose key a reload re-minted falls back to the last same-text turn', () {
      const stale = UserEntry(key: 'u-old', text: 'q');
      const entries = <UiEntry>[
        UserEntry(key: 'u-9', text: 'q'),
        AssistantEntry(key: 'a-9', text: 'a'),
        UserEntry(key: 'u-10', text: 'q'),
        AssistantEntry(key: 'a-10', text: 'a'),
      ];
      final rows = [user('q', 0), bot('a', 1), user('q', 2), bot('a', 3)];
      expect(findBeforeSeq(entries: entries, target: stale, rows: rows), 2);
    });
  });

  group('ChatEngine.truncateFrom', () {
    ChatEngine loaded() => ChatEngine()
      ..loadHistory(
          HistoryPage(messages: [user('q1', 0), bot('a1', 1), user('q2', 2), bot('a2', 3)],
              earliestSeq: 0, hasMore: false, latestSeq: 7),
          older: false);

    test('drops the target and everything after it; the cursor never moves back', () {
      final e = loaded();
      final keys = e.entries.map((x) => x.key).toList();
      expect(e.truncateFrom(keys[2]), isTrue);
      expect(e.entries.map(kindOf), ['u:q1', 'a:a1']);
      expect(e.lastSeq, 7, reason: 'the subscribe cursor only ever moves forward');
      expect(e.phase, TurnPhase.idle);
    });

    test('an unknown key answers false and cuts nothing', () {
      final e = loaded();
      expect(e.truncateFrom('u-nope'), isFalse);
      expect(e.entries.length, 4);
    });

    test('truncateFromSeq cuts from the first entry carrying that seq', () {
      final e = loaded();
      expect(e.truncateFromSeq(2), isTrue);
      expect(e.entries.map(kindOf), ['u:q1', 'a:a1']);
      expect(e.truncateFromSeq(99), isFalse);
    });

    test('a turn that dropped mid-stream settles to idle and loses its buffer', () {
      final e = loaded();
      e.beginSend('q3', const []);
      e.applyFrame(null, {'seq': 8, 'type': 'content_delta', 'data': {'delta': 'partial'}});
      e.markReconnecting();
      expect(e.phase, TurnPhase.reconnecting);
      expect(e.truncateFromSeq(2), isTrue);
      expect(e.phase, TurnPhase.idle, reason: 'a successful rewind means no turn is in flight');
      expect(e.entries.map(kindOf), ['u:q1', 'a:a1']);
      expect(e.entries.last, isNot(isA<AssistantEntry>().having((a) => a.streaming, 'streaming', isTrue)));
    });

    test('tool groups whose rows vanished are forgotten', () {
      final e = ChatEngine()
        ..loadHistory(
            HistoryPage(messages: [
              user('q1', 0),
              HistoryMessage(role: 'assistant', content: '', seq: 1, toolCalls: [
                ToolCallData(id: 'c1', name: 'read_file', arguments: '{}'),
                ToolCallData(id: 'c2', name: 'write_file', arguments: '{}'),
              ]),
              HistoryMessage(role: 'tool', content: 'ok', name: 'read_file', toolCallId: 'c1', seq: 2),
              HistoryMessage(role: 'tool', content: 'ok', name: 'write_file', toolCallId: 'c2', seq: 3),
              bot('a1', 4),
            ], earliestSeq: 0, hasMore: false),
            older: false);
      final group = e.entries.firstWhere((x) => x is ToolEntry).key;
      e.toggleToolGroup(group);
      expect(e.snapshot().openToolGroups, {group});
      expect(e.truncateFromSeq(1), isTrue);
      expect(e.snapshot().openToolGroups, isEmpty);
    });
  });
}
