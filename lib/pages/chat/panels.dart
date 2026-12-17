import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:flutter_slidable/flutter_slidable.dart';

import '../kb/kb_editor_page.dart';
import '../kb/todo_views.dart' show TodoBody;


import '../../api/sse.dart';
import '../../chat/chat_controller.dart';
import '../../chat/chat_repo.dart';
import '../../chat/markdown.dart';
import '../../chat/models.dart';
import '../../chat/reply_options.dart';
import '../../files/file_preview.dart';
import '../../files/workspace_files.dart';
import 'message_list.dart' show OptionButton;
import '../../api/api_client.dart';
import '../../l10n/app_localizations.dart';
import '../../theme/app_theme.dart';
import '../../theme/font_scale.dart';
import '../../theme/tokens.dart';
import '../../ui/dialogs.dart';
import '../../ui/row_actions_menu.dart';
import '../../ui/row_meta.dart';
import '../../ui/press_scale.dart';
import '../../ui/slide_action.dart';
import '../../ui/load_states.dart';
import 'typing_dots.dart';

/// One session row (drawer, chat list, share picker): WeChat layout —
/// timestamp on the title line's right, channel/chat-only marks where
/// WeChat puts the mute icon (descriptor line's right). No per-row ⋯:
/// long-press opens the same actions (pin / rename / delete), so the
/// button only burned row-edge space (user feedback 2026-11-21).
class SessionTile extends ConsumerWidget {
  const SessionTile({
    super.key,
    required this.session,
    required this.selected,
    this.leading,
    this.trailing,
    this.slideActions = false,
    required this.onTap,
  });

  final ChatSessionInfo session;
  final bool selected;
  final Widget? leading;
  final Widget? trailing;

  /// Whether the host wraps the row in Slidable swipe actions (the
  /// chat list); the drawer rows stay plain - their horizontal space
  /// belongs to the drawer fling.
  final bool slideActions;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context)!;
    final scheme = Theme.of(context).colorScheme;
    // Vertical rhythm breathes with the font tier (fontLayoutScale) —
    // fixed dp gaps read oversized at 小 and cramped at 大.
    final s = fontLayoutScale(context);
    final title = Text.rich(
      TextSpan(
        text: session.title.isEmpty ? l.chatNew : session.title,
        // Keep-at-top marker after the name (web chat-row marker:
        // 12px pin icon in the muted color, shrink-0 past truncation).
        children: [
          if (session.pinned)
            WidgetSpan(
              alignment: PlaceholderAlignment.middle,
              child: Padding(
                padding: const EdgeInsets.only(left: 5),
                child: Icon(LucideIcons.pin, size: 12, color: scheme.outline),
              ),
            ),
        ],
      ),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      // Transcript size (13.5), the list-title size reference for the
      // whole app (user correction 2026-11-21: the round-3 titleMedium
      // bump made every list family grow to match and the rows read
      // oversized — unify DOWN onto the session size, never up).
      style: const TextStyle(fontSize: AppType.transcript),
    );
    final tile = InkWell(
      onTap: onTap,
      // Long-press menu is the only row action channel (pin / rename /
      // delete) - the ⋯ button was redundant with it.
      onLongPress: () => showRowActionsMenu(context, [
        RowAction(
          icon: session.pinned ? LucideIcons.pinOff : LucideIcons.pin,
          label: session.pinned ? l.chatUnpin : l.chatPin,
          onRun: () => _SessionMenu.run(context, ref, session, 'pin'),
        ),
        RowAction(
          icon: LucideIcons.penLine,
          label: l.chatRename,
          onRun: () => _SessionMenu.run(context, ref, session, 'rename'),
        ),
        RowAction(
          icon: LucideIcons.trash2,
          label: l.chatDelete,
          destructive: true,
          onRun: () => _SessionMenu.run(context, ref, session, 'delete'),
        ),
      ]),
      child: Container(
        color: selected ? scheme.primary.withValues(alpha: 0.08) : null,
        child: Stack(
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(12, 10 * s, 12, 10 * s),
              child: Row(
          children: [
            // Chevron rhythm shared with the KB lists (ChevronListTile).
            leading ??
                Icon(LucideIcons.chevronRight, size: 16, color: scheme.outline),
            const SizedBox(width: 4),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Title line: title + timestamp at the right, like
                  // WeChat's time-on-the-title-line.
                  Row(children: [
                    Expanded(child: title),
                    const SizedBox(width: 8),
                    RowMetaTime(tsMs: session.updatedAt),
                  ]),
                  // Descriptor line: preview + the channel / chat-only
                  // marks in WeChat's mute-icon slot.
                  if (session.preview.isNotEmpty ||
                      session.isReadOnlyChannel ||
                      session.chatOnly)
                    Padding(
                      padding: EdgeInsets.only(top: 2 * s),
                      child: Row(children: [
                        Expanded(
                          child: Text(session.preview,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppTheme.listSubtitleStyle(scheme)),
                        ),
                        if (session.chatOnly)
                          Padding(
                            padding: const EdgeInsets.only(left: 6),
                            child: Tooltip(
                              message: l.chatOnlyMode,
                              child: Icon(LucideIcons.messageCircle,
                                  size: 12, color: scheme.outline),
                            ),
                          ),
                        if (session.isReadOnlyChannel)
                          Padding(
                            padding: const EdgeInsets.only(left: 6),
                            child: Tooltip(
                              message:
                                  '${channelLabel(session.channel)} · ${l.chatImChannelBadge}',
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 5, vertical: 1),
                                decoration: BoxDecoration(
                                  borderRadius:
                                      BorderRadius.all(AppRadius.nested),
                                  border: Border.all(
                                      color: scheme.outlineVariant),
                                ),
                                child: Text(
                                  channelLabel(session.channel),
                                  // Chart step like the row timestamp —
                                  // the channel tag is row metadata, not
                                  // content (user feedback 2026-11-21).
                                  style: Theme.of(context)
                                      .textTheme
                                      .labelSmall
                                      ?.copyWith(
                                          fontSize: AppType.chart,
                                          color: scheme.outline),
                                ),
                              ),
                            ),
                          ),
                      ]),
                    ),
                ],
              ),
            ),
            ?trailing,
          ],
              ),
            ),
            // WeChat-style hairline between rows (user feedback
            // 2026-11-21) — starts at the TITLE's left edge (12+16+4,
            // the chevron zone stays clean) and runs to the row's right
            // end.
            Positioned(
              left: 32,
              right: 0,
              bottom: 0,
              child: Container(height: 1, color: scheme.outlineVariant),
            ),
          ],
        ),
      ),
    );
    if (!slideActions) return tile;
    return Slidable(
      key: ValueKey('session-${session.id}'),
      endActionPane: ActionPane(
        motion: const DrawerMotion(),
        // Three actions (pin / rename / delete) - delete stays at the
        // edge, ~80dp per pane at phone widths.
        extentRatio: 0.6,
        children: [
          SlideActionTile(
            icon: LucideIcons.penLine,
            label: l.chatRename,
            onPressed: () => _SessionMenu.run(context, ref, session, 'rename'),
          ),
          SlideActionTile(
            icon: session.pinned ? LucideIcons.pinOff : LucideIcons.pin,
            label: session.pinned ? l.chatUnpin : l.chatPin,
            onPressed: () => _SessionMenu.run(context, ref, session, 'pin'),
          ),
          SlideActionTile(
            icon: LucideIcons.trash2,
            label: l.chatDelete,
            destructive: true,
            onPressed: () => _SessionMenu.run(context, ref, session, 'delete'),
          ),
        ],
      ),
      child: tile,
    );
  }
}



/// The session row actions, shared by the long-press menu and the
/// chat-list swipe pane. (The per-row ⋯ button was dropped 2026-11-21:
/// long-press covers it and it only burned row-edge space.)
abstract final class _SessionMenu {
  static Future<void> run(BuildContext context, WidgetRef ref,
      ChatSessionInfo session, String action) async {
    final l = AppLocalizations.of(context)!;
    final notifier = ref.read(sessionsProvider.notifier);
    switch (action) {
      case 'pin':
        try {
          await notifier.setPinned(session.id, !session.pinned);
        } catch (e) {
          if (context.mounted) showApiError(context, e);
        }
      case 'rename':
        await promptRename(context, ref, l, session);
      case 'delete':
        final yes = await confirmDelete(context);
        if (yes != true) return;
        try {
          final wasActive = ref.read(chatStoreProvider).activeKey ==
              '${ref.read(agentsProvider).selectedId}|${session.id}';
          await notifier.delete(session.id);
          if (wasActive) await ref.read(chatStoreProvider.notifier).newChat();
        } catch (e) {
          if (context.mounted) showApiError(context, e);
        }
    }
  }

  static Future<void> promptRename(BuildContext context, WidgetRef ref,
      AppLocalizations l, ChatSessionInfo session) async {
    if (!context.mounted) return;
    // Full-page editor instead of the old dialog — same surface as the
    // KB edits.
    await Navigator.of(context).push<bool>(MaterialPageRoute(
      builder: (_) => KbEditorPage(
        heading: l.chatRename,
        hint: l.chatRename,
        initialText: session.title,
        onSave: (text, _, _, _, {status}) async {
          if (text.trim().isEmpty) return false;
          try {
            await ref.read(sessionsProvider.notifier).rename(session.id, text.trim());
            return true;
          } catch (e) {
            if (context.mounted) showApiError(context, e);
            return false;
          }
        },
      ),
    ));
  }
}

/// Todo panel: single data source = the server's todo.md, refetched on
/// turn end by the chat controller.
Future<void> showTodoSheet(BuildContext context) {
  return showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    barrierColor: AppTheme.scrimColor,
    builder: (_) => const _TodoSheet(),
  );
}

class _TodoSheet extends ConsumerWidget {
  const _TodoSheet();

  /// Archive-and-clear (contract §5). Whether it succeeded or failed the
  /// sheet re-reads: on failure the live file is still the truth, on
  /// success it is now empty.
  Future<void> _clear(
      BuildContext context, WidgetRef ref, String agentId, String sessionId) async {
    try {
      await ref.read(chatRepoProvider).clearTodo(agentId, sessionId);
    } catch (e) {
      if (context.mounted) showApiError(context, e);
    }
    if (context.mounted) ref.invalidate(todoProvider((agentId, sessionId)));
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context)!;
    final scheme = Theme.of(context).colorScheme;
    final activeKey = ref.watch(chatStoreProvider.select((s) => s.activeKey));
    final turnActive =
        ref.watch(chatStoreProvider.select((s) => s.active?.turnActive ?? false));
    final agentId = splitSessionKey(activeKey)?.agentId;
    final sessionId = splitSessionKey(activeKey)?.sessionId;
    final todo = agentId == null || sessionId == null
        ? null
        : ref.watch(todoProvider((agentId, sessionId)));

    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.7),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 8, 8),
              child: Row(
                children: [
                  Expanded(child: Text(l.chatTodo, style: Theme.of(context).textTheme.titleMedium)),
                  if (agentId != null && sessionId != null) ...[
                    // A list the user no longer tracks: the server archives
                    // todo.md to a dated snapshot and clears the live file
                    // (contract §5, web progress-panel dismiss). Kept off
                    // an empty list — nothing to archive — and off a
                    // running turn, whose end-of-turn reconciliation still
                    // owns the file (web hides the dismiss while sending).
                    if (!turnActive && (todo?.value?.items.isNotEmpty ?? false))
                      IconButton(
                        tooltip: l.chatTodoClear,
                        icon: const Icon(LucideIcons.archive, size: 18),
                        onPressed: () => _clear(context, ref, agentId, sessionId),
                      ),
                    IconButton(
                      icon: const Icon(LucideIcons.refreshCw, size: 18),
                      onPressed: () => ref.invalidate(todoProvider((agentId, sessionId))),
                    ),
                  ],
                ],
              ),
            ),
            Flexible(
              child: todo == null
                  ? const SizedBox.shrink()
                  : todo.when(
                      loading: () => const Padding(
                        padding: EdgeInsets.all(16),
                        child: SkeletonList(itemCount: 4),
                      ),
                      error: (_, _) => Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(l.chatHistoryError,
                            style: TextStyle(color: scheme.error), textAlign: TextAlign.center),
                      ),
                      data: (data) {
                        if (data.items.isEmpty) {
                          return Padding(
                            padding: const EdgeInsets.all(32),
                            child: Text(l.chatTodoEmpty, style: TextStyle(color: scheme.outline)),
                          );
                        }
                        return ListView.builder(
                          shrinkWrap: true,
                          padding: const EdgeInsets.only(bottom: 8),
                          itemCount: data.items.length,
                          itemBuilder: (context, i) {
                            final item = data.items[i];
                            final style = item.done
                                ? Theme.of(context).textTheme.bodyMedium?.copyWith(
                                    decoration: TextDecoration.lineThrough,
                                    decorationColor: scheme.outline,
                                    color: scheme.outline,
                                  )
                                : Theme.of(context).textTheme.bodyMedium;
                            return ListTile(
                              dense: true,
                              leading: Icon(
                                item.cancelled
                                    ? LucideIcons.circleMinus
                                    : item.done
                                        ? LucideIcons.squareCheckBig
                                        : LucideIcons.square,
                                size: 20,
                                color: item.cancelled || item.done
                                    ? scheme.outline
                                    : scheme.primary,
                              ),
                              title: TodoBody(text: item.text, style: style),
                            );
                          },
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Side question (/btw, contract §4): ask about the open conversation's
/// committed history over an independent SSE stream while the main turn
/// keeps running. Deliberately bypasses ChatEngine (single-turn
/// assumption) — the sheet owns its stream, and closing it cancels the
/// request: abort = disconnect server-side, answer lost (web BtwPanel
/// parity; zero persistence, zero broadcast).
Future<void> showBtwSheet(
  BuildContext context, {
  required String agentId,
  required String sessionId,
}) {
  return showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    barrierColor: AppTheme.scrimColor,
    builder: (_) => _BtwSheet(agentId: agentId, sessionId: sessionId),
  );
}

class _BtwSheet extends ConsumerStatefulWidget {
  const _BtwSheet({required this.agentId, required this.sessionId});

  final String agentId;
  final String sessionId;

  @override
  ConsumerState<_BtwSheet> createState() => _BtwSheetState();
}

class _BtwSheetState extends ConsumerState<_BtwSheet> {
  final _question = TextEditingController();

  /// Abort = close the connection = the server cancels the run.
  CancelToken? _cancel;

  /// Deltas buffer here; [_answer] only updates on the flush timer (see
  /// [_scheduleFlush]) and on terminal frames.
  final _buf = StringBuffer();
  String _answer = '';
  String _error = '';
  bool _running = false;
  Timer? _flushTimer;

  @override
  void dispose() {
    _flushTimer?.cancel();
    _cancel?.cancel('disposed');
    _question.dispose();
    super.dispose();
  }

  /// Deltas land at token frequency (~20/s); flushing per frame would
  /// rebuild the markdown answer at the same rate on top of the main
  /// transcript's own publish cadence — same trade-off as
  /// ChatStoreController._schedulePublish (80ms → ≤12fps).
  void _scheduleFlush() {
    _flushTimer ??= Timer(const Duration(milliseconds: 80), () {
      _flushTimer = null;
      if (mounted) setState(() => _answer = _buf.toString());
    });
  }

  /// [preset] = a quick-reply chip tap: the label becomes the follow-up
  /// question directly (main-transcript chip parity — tap fires, no new
  /// reply channel); null = the input field's content.
  Future<void> _ask([String? preset]) async {
    final question = (preset ?? _question.text).trim();
    if (question.isEmpty || _running) return;
    final l = AppLocalizations.of(context)!;
    final cancel = CancelToken();
    _cancel = cancel;
    setState(() {
      if (preset == null) _question.clear();
      _buf.clear();
      _answer = '';
      _error = '';
      _running = true;
    });
    try {
      // Direct SSE consumption — the main stream sets the same precedent
      // (the controller consumes sse.post itself); parseBtwFrame is the
      // testable part (contract §4 flat frames).
      await for (final frame in ref.read(chatRepoProvider).sse.post(
            '/api/chat/btw',
            body: {
              'agentId': widget.agentId,
              'sessionId': widget.sessionId,
              'question': question,
            },
            cancelToken: cancel,
          )) {
        final parsed = parseBtwFrame(frame.data);
        if (parsed == null) continue;
        switch (parsed) {
          case BtwDelta(:final delta):
            if (mounted) {
              _buf.write(delta);
              _scheduleFlush();
            }
          case BtwDone(:final answer):
            // The full text is authoritative over the accumulated deltas.
            _flushTimer?.cancel();
            _flushTimer = null;
            if (mounted) {
              setState(() {
                _answer = answer;
                _running = false;
              });
            }
          case BtwError(:final error):
            _flushTimer?.cancel();
            _flushTimer = null;
            if (mounted) {
              setState(() {
                _answer = _buf.toString();
                _error = error.isNotEmpty ? error : l.errorNetwork;
                _running = false;
              });
            }
        }
      }
      // Stream closed: a done/error frame settles [_running] above; a
      // closure without one means the stream was cut before completion —
      // failure (contract: 流截断未收到 done = 失败).
      if (!cancel.isCancelled && mounted && _running) {
        _flushTimer?.cancel();
        _flushTimer = null;
        setState(() {
          _answer = _buf.toString();
          _running = false;
          _error = l.btwInterrupted;
        });
      }
    } catch (e) {
      if (cancel.isCancelled || !mounted) return;
      String message;
      if (e is DioException && e.response?.statusCode == 409) {
        message = l.btwBusy;
      } else {
        final body = await sseErrorText(e);
        message = body == null || body.isEmpty ? apiErrorMessage(e, l) : body;
      }
      _flushTimer?.cancel();
      _flushTimer = null;
      if (cancel.isCancelled || !mounted) return;
      setState(() {
        _answer = _buf.toString();
        _running = false;
        _error = message;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final scheme = Theme.of(context).colorScheme;
    // Rendering-time split — the raw answer (```options block included)
    // stays in [_answer] so copy/cache stay lossless, same as the
    // main transcript's entry.text.
    final reply = splitReplyOptions(_answer);
    final viewInset = MediaQuery.of(context).viewInsets.bottom;
    // A tall, fixed-height window (~75% of the visible area): the question
    // and its answer are authored inside it, instead of the sheet starting
    // small and growing upward as content arrives. Subtract viewInset so
    // the keyboard never pushes the header off the top of the screen.
    final sheetHeight =
        (MediaQuery.of(context).size.height - viewInset) * 0.75;
    return SafeArea(
      child: Padding(
        // The keyboard pushes the sheet up; without this the input row
        // hides under it.
        padding: EdgeInsets.only(bottom: viewInset),
        child: SizedBox(
          height: sheetHeight,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 8, 8),
                child: Row(
                  children: [
                    Icon(Icons.question_mark,
                        size: 16, color: scheme.primary),
                    const SizedBox(width: AppSpace.sm),
                    Expanded(
                      child: Text(l.btwTitle,
                          style: Theme.of(context).textTheme.titleMedium),
                    ),
                    IconButton(
                      icon: const Icon(LucideIcons.x, size: 18),
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                  ],
                ),
              ),
              Flexible(
                child: _answer.isEmpty && _error.isEmpty && !_running
                    ? const SizedBox.shrink()
                    : SingleChildScrollView(
                        padding:
                            const EdgeInsets.fromLTRB(20, 0, 20, AppSpace.sm),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            // Quick-reply chips (```options fenced block)
                            // split at render time — the same protocol as
                            // the main transcript (message_list.dart, web
                            // chat-screen.tsx:3111); sheet state stays raw.
                            // A chip tap fires the label as the next side
                            // question; caveat inherent to btw: the next
                            // run reads committed session history, not
                            // this answer (btw persists nothing).
                            if (reply.text.isNotEmpty)
                              transcriptMarkdown(context, reply.text),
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
                                        onPressed:
                                            _running ? null : () => _ask(opt),
                                      ),
                                  ],
                                ),
                              ),
                            if (_running)
                              const Padding(
                                padding: EdgeInsets.only(top: AppSpace.sm),
                                child: TypingDots(size: 4),
                              ),
                            if (_error.isNotEmpty)
                              Padding(
                                padding:
                                    const EdgeInsets.only(top: AppSpace.xs),
                                child: Text(
                                  _error,
                                  style: Theme.of(context)
                                      .textTheme
                                      .bodySmall
                                      ?.copyWith(color: scheme.error),
                                ),
                              ),
                          ],
                        ),
                      ),
              ),
              Padding(
                // Extra bottom breathing room so the input row doesn't
                // sit flush against the sheet's lower edge.
                padding: const EdgeInsets.fromLTRB(
                    AppSpace.md, AppSpace.xs, AppSpace.md, AppSpace.xl),
                child: Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _question,
                        // One question at a time (the server 409s a second
                        // concurrent btw for the session anyway).
                        enabled: !_running,
                        onSubmitted: (_) => _ask(),
                        minLines: 1,
                        maxLines: 4,
                        textInputAction: TextInputAction.send,
                        // Composer half (transcript size, 1.5) — the
                        // sibling of the main composer's input face.
                        style: const TextStyle(
                            fontSize: AppType.transcript, height: 1.5),
                        decoration: InputDecoration(
                          hintText: l.btwInputHint,
                        ),
                      ),
                    ),
                    const SizedBox(width: AppSpace.sm),
                    // Same face as the composer's send button
                    // (_ActionButton): 36px rounded square, primary fill
                    // when live — a filledTonal circle read as a foreign
                    // element next to the real composer.
                    ValueListenableBuilder(
                      valueListenable: _question,
                      builder: (context, value, _) {
                        final enabled =
                            value.text.trim().isNotEmpty && !_running;
                        return Tooltip(
                          message: l.chatSend,
                          child: TactileScale(
                            enabled: enabled,
                            child: InkWell(
                              onTap: enabled ? _ask : null,
                              borderRadius: AppRadius.controlBorder,
                              child: Padding(
                                padding: const EdgeInsets.all(4),
                                child: Container(
                                  width: 36,
                                  height: 36,
                                  decoration: BoxDecoration(
                                    borderRadius: AppRadius.controlBorder,
                                    color: enabled
                                        ? scheme.primary
                                        : scheme.secondaryContainer,
                                  ),
                                  child: Icon(
                                    LucideIcons.send,
                                    size: 16,
                                    color: enabled
                                        ? scheme.onPrimary
                                        : scheme.outline,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Agent workspace files (where a turn's attachments land): list +
/// delete, per GET/DELETE /api/agents/{id}/files. The phone surface is a
/// modal sheet over the shared [WorkspaceFilesView]; the tablet split
/// layout docks the same view in the chat page's right panel instead.
Future<void> showFilesSheet(BuildContext context) {
  return showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    barrierColor: AppTheme.scrimColor,
    builder: (_) => const _FilesSheet(),
  );
}

class _FilesSheet extends ConsumerWidget {
  const _FilesSheet();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context)!;
    final activeKey = ref.watch(chatStoreProvider.select((s) => s.activeKey));
    final agentId = ref.watch(agentsProvider.select((a) => a.selectedId));
    // The open chat's session — files scope to that conversation's
    // workspace subtree, not the whole agent (fileScopeForRequest). No
    // session open → empty state rather than the agent-wide listing.
    final sessionId = splitSessionKey(activeKey)?.sessionId ?? '';
    return SafeArea(
      child: ConstrainedBox(
        constraints:
            BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.7),
        child: agentId == null || sessionId.isEmpty
            ? EmptyState(icon: LucideIcons.folderOpen, message: l.kbEmpty)
            : WorkspaceFilesView(
                agentId: agentId,
                sessionId: sessionId,
                hug: true,
                // Tap previews route through the shared workspace
                // previewer (same path as chat-message file links).
                onOpen: (f) => openWorkspaceFilePreview(context, ref,
                    agentId: agentId,
                    path: f.path,
                    sessionId: sessionId,
                    displayName: f.name),
              ),
      ),
    );
  }
}
