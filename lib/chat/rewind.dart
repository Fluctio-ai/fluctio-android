import 'chat_engine.dart';
import 'models.dart';

/// Rewind-point resolution for "resend from here" (contract §5 rewind).
///
/// The rewind endpoint addresses the turn to drop by wire seq, but a
/// transcript entry only knows its seq when it came from a history page.
/// Entries created live in this process — `beginSend`, streamed deltas —
/// carry none until the next reload, so they have to be matched against
/// the server's own rows first.

/// The target user turn has no row in the history — nothing to rewind to.
class RewindLocateException implements Exception {
  const RewindLocateException();

  @override
  String toString() => 'RewindLocateException';
}

/// The gateway refused the rewind (409). [code] is its `code` field:
/// `turn_in_flight` or `has_fork_children`.
class RewindRejectedException implements Exception {
  const RewindRejectedException(this.code);

  final String code;

  @override
  String toString() => 'RewindRejectedException($code)';
}

/// Wire seq of the user row [target] stands for — the rewind endpoint's
/// `beforeSeq`. Null when [rows] don't reach it: the caller pages older
/// history and asks again.
///
/// A history-loaded entry (`target.seq != null`) is authoritative and is
/// returned as is. A live entry is placed by ordinal: the k-th same-text
/// user row counting from the END of [rows], where k is the number of
/// same-text user entries from [target] to the end of [entries]. Counting
/// same-text turns on BOTH sides keeps the ordinal stable across rows the
/// client never renders (runtime-injected turns, abort markers, notices)
/// and across local bubbles the server never persisted (failed sends).
int? findBeforeSeq({
  required List<UiEntry> entries,
  required UserEntry target,
  required List<HistoryMessage> rows,
}) {
  final own = target.seq;
  if (own != null) return own;

  // Where the target sits in the transcript. The key is the stable
  // handle; a history reload since the target was picked re-mints keys,
  // and then the LAST same-text turn is the best remaining guess — the
  // same message in every case but a deliberate repeat.
  var index = entries.indexWhere((e) => e.key == target.key);
  if (index < 0) index = entries.lastIndexWhere((e) => _isTargetTurn(e, target));
  if (index < 0) return null;

  var k = 0;
  for (var i = index; i < entries.length; i++) {
    if (_isTargetTurn(entries[i], target)) k++;
  }
  for (var i = rows.length - 1; i >= 0; i--) {
    if (_isTargetRow(rows[i], target) && --k == 0) return rows[i].seq;
  }
  return null;
}

/// An image-only turn has no text to compare — there every real user turn
/// counts, so the ordinal still lines up on both sides.
bool _isTargetTurn(UiEntry e, UserEntry target) =>
    e is UserEntry &&
    !e.failed &&
    !e.pendingSteer &&
    (target.text.trim().isEmpty || _sameText(e.text, target.text));

bool _isTargetRow(HistoryMessage m, UserEntry target) =>
    m.role == 'user' &&
    m.kind == null &&
    (target.text.trim().isEmpty || _sameText(m.content, target.text));

/// The server files `[Attached: /workspace/X]` breadcrumbs above the body
/// while the bubble holds the bare text — either side may be the longer.
bool _sameText(String a, String b) {
  final x = a.trim();
  final y = b.trim();
  return x == y || x.endsWith(y) || y.endsWith(x);
}
