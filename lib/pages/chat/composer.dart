import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../auth/auth_controller.dart';
import '../../chat/chat_engine.dart';
import '../../chat/models.dart';
import '../../chat/slash_commands.dart';
import '../../l10n/app_localizations.dart';
import '../../theme/tokens.dart';
import '../../ui/press_scale.dart';
import 'chat_image.dart';

/// Composer card per the web chat screen: multi-line field on top, tool
/// row underneath — paperclip and the chat-only chip on the left, the
/// round-cornered send/stop action on the right (lucide icons like the
/// web). Action semantics follow the web composer: idle → send;
/// streaming with empty input → stop (filled square); streaming with
/// text → steer. With a rewind target armed ([resendArmed]) the hint row
/// sits above the field and the next send rewinds instead of appending.
class Composer extends StatelessWidget {
  const Composer({
    super.key,
    required this.controller,
    required this.state,
    required this.pendingImages,
    required this.pendingFiles,
    required this.chatOnly,
    required this.thinkingEnabled,
    required this.readOnly,
    required this.readOnlyChannel,
    required this.onToggleChatOnly,
    required this.onToggleThinking,
    required this.onChanged,
    required this.onPickAttachments,
    required this.onRemoveImage,
    required this.onRemoveFile,
    this.onBtw,
    this.focusNode,
    this.resendArmed = false,
    this.onCancelResend,
    required this.onSend,
    required this.onSteer,
    required this.onStop,
  });

  final TextEditingController controller;
  final ChatUiState state;
  final List<String> pendingImages;
  final List<PendingAttachment> pendingFiles;

  /// Owned by the page: a composer refill (重发) raises the keyboard
  /// through it without hunting down the field's context.
  final FocusNode? focusNode;

  /// A rewind target is armed — the next send cuts the conversation back
  /// to an earlier user turn (contract §5 rewind) instead of appending.
  /// The hint row above the field spells that out; [onCancelResend] drops
  /// the target and keeps the text, turning the next send into a plain
  /// append.
  final bool resendArmed;
  final VoidCallback? onCancelResend;

  /// Pure-conversation mode of the open session (no tools sent to the
  /// LLM); toggled in-place like the web composer.
  final bool chatOnly;

  /// Per-send thinking switch (web thinkingEnabled parity,
  /// chat-screen.tsx:1581): page-level state owned by ChatPage, default
  /// ON, never persisted — a reload/session-switch returns to the
  /// default. Only an explicit OFF rides the wire (params.thinking=false).
  final bool thinkingEnabled;

  /// Open session runs on a non-web channel (IM, heartbeat, …) — the
  /// app can't deliver into the originating channel, so input/attach/
  /// toggle go inert and only the read-only-safe slash commands still
  /// send (web parity, chat-screen.tsx:1549). This card alone carries
  /// the notice (its hint text plus inert controls); a dedicated banner
  /// above it was dropped as redundant (user feedback).
  final bool readOnly;

  /// Owning channel of the read-only session — names the hint ("此对话
  /// 来自 WeChat 渠道"). Ignored when [readOnly] is false.
  final String readOnlyChannel;
  final ValueChanged<bool> onToggleChatOnly;
  final ValueChanged<bool> onToggleThinking;
  final VoidCallback onChanged;
  final VoidCallback onPickAttachments;
  final void Function(int index) onRemoveImage;
  final void Function(int index) onRemoveFile;

  /// Opens the side-question sheet (POST /api/chat/btw) for the open
  /// conversation. Pure read, so it stays enabled mid-turn (that is the
  /// point: ask while the turn runs) and on read-only sessions — the
  /// web panel's streaming-only mount is a layout artifact, not an
  /// endpoint precondition (contract §4).
  final VoidCallback? onBtw;
  final VoidCallback onSend;
  final VoidCallback onSteer;
  final VoidCallback onStop;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l = AppLocalizations.of(context)!;
    final turnActive = state.turnActive;
    // The brain chip pulses only while a turn waits for its first delta
    // AND thinking is on — off means "suppress thinking", so there is
    // nothing to announce (web thinking-blink parity).
    final thinkingBlinking =
        turnActive && state.awaitingFirstDelta && thinkingEnabled;
    final hasInput =
        controller.text.trim().isNotEmpty ||
        pendingImages.isNotEmpty ||
        pendingFiles.isNotEmpty;

    return SafeArea(
      top: false,
      child: Container(
        // Margins match the transcript's 12px list padding, so the card's
        // edges line up with the message bubbles above (user feedback).
        margin: const EdgeInsets.fromLTRB(12, 8, 12, 8),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: theme.colorScheme.surface,
          borderRadius: AppRadius.cardBorder,
          border: Border.all(color: theme.colorScheme.outlineVariant),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (resendArmed) ...[
              _ResendHint(message: l.chatResendHint, onCancel: onCancelResend),
              Divider(height: 1, color: theme.colorScheme.outlineVariant),
              const SizedBox(height: 8),
            ],
            if (pendingImages.isNotEmpty || pendingFiles.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(0, 0, 0, 8),
                child: SizedBox(
                  height: 88,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    children: [
                      for (var i = 0; i < pendingImages.length; i++)
                        Padding(
                          padding: EdgeInsets.only(
                            right:
                                i == pendingImages.length - 1 &&
                                    pendingFiles.isEmpty
                                ? 0
                                : 8,
                          ),
                          child: _PendingThumb(
                            url: pendingImages[i],
                            onRemove: () => onRemoveImage(i),
                          ),
                        ),
                      for (var i = 0; i < pendingFiles.length; i++)
                        Padding(
                          padding: EdgeInsets.only(
                            right: i == pendingFiles.length - 1 ? 0 : 8,
                          ),
                          child: _PendingFileChip(
                            name: pendingFiles[i].name,
                            onRemove: () => onRemoveFile(i),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            TextField(
              controller: controller,
              focusNode: focusNode,
              onChanged: (_) => onChanged(),
              readOnly: readOnly,
              // IM/readonly sessions: no cursor, no keyboard — tapping the
              // field must not summon a focus round-trip that goes nowhere.
              canRequestFocus: !readOnly,
              minLines: 1,
              maxLines: 6,
              keyboardType: TextInputType.multiline,
              textCapitalization: TextCapitalization.sentences,
              // Transcript size, not body: the composer is the chat
              // surface's other half — bubble text and typed text must
              // match (user call 2026-11-19).
              style: const TextStyle(fontSize: AppType.transcript, height: 1.5),
              decoration: InputDecoration(
                hintText: readOnly
                    ? l.chatImReadOnlyHint(channelLabel(readOnlyChannel))
                    : l.chatEmpty,
                border: InputBorder.none,
                isDense: true,
                // Web composer rhythm (px-4 py-3, min-height 24px text):
                // a comfortable touch row, not a sliver. Horizontal
                // matches the 10px vertical — borderless inputs default
                // to 0 and the text hugs the card edge.
                contentPadding: const EdgeInsets.all(10),
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                _ToolButton(
                  icon: LucideIcons.paperclip,
                  tooltip: l.chatAttach,
                  onTap: (turnActive || readOnly) ? null : onPickAttachments,
                ),
                const SizedBox(width: 8),
                _ToolButton(
                  icon: LucideIcons.messageCircle,
                  tooltip: l.chatOnlyMode,
                  toggled: chatOnly,
                  onTap: readOnly ? null : () => onToggleChatOnly(!chatOnly),
                ),
                const SizedBox(width: 8),
                // Always-on thinking switch (was a status-only badge
                // shown only while awaiting the first delta). Tappable
                // mid-turn too — the flip lands on the NEXT send.
                _ToolButton(
                  icon: LucideIcons.brain,
                  tooltip: thinkingBlinking ? l.chatThinking : l.chatThinkingHint,
                  toggled: thinkingEnabled,
                  blinking: thinkingBlinking,
                  onTap: readOnly
                      ? null
                      : () => onToggleThinking(!thinkingEnabled),
                ),
                const SizedBox(width: 8),
                _ToolButton(
                  // Bare question mark (user call): the bubble-shaped
                  // variants all collide with the chat-only toggle next
                  // door. lucide 3.1.20 has no bare question-mark glyph —
                  // Material's is the same linear weight (same pragmatic
                  // mix as Icons.stop in _ActionButton).
                  icon: Icons.question_mark,
                  tooltip: l.btwTitle,
                  onTap: onBtw,
                ),
                const Spacer(),
                _ActionButton(
                  turnActive: turnActive,
                  stopping: state.phase == TurnPhase.stopping,
                  hasInput: hasInput,
                  sendAllowed:
                      !readOnly || isReadOnlySafeSlashCommand(controller.text),
                  tooltip: turnActive
                      ? (hasInput ? l.chatSteer : l.chatStop)
                      : l.chatSend,
                  onSend: onSend,
                  onSteer: onSteer,
                  onStop: onStop,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// 36px rounded-square outline button / chip (web tool-row style).
class _ToolButton extends StatefulWidget {
  const _ToolButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.toggled = false,
    this.blinking = false,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;
  final bool toggled;

  /// Breathing pulse on the 1.4s typing loop — the whole chip fades
  /// 0.35↔1.0 (the old _ThinkingBadge animation, moved here when the
  /// badge became a toggle; user call 2026-11-24: a chip-wide pulse is
  /// visible at a glance). Reduced motion rests at full opacity.
  final bool blinking;

  @override
  State<_ToolButton> createState() => _ToolButtonState();
}

class _ToolButtonState extends State<_ToolButton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c =
      AnimationController(vsync: this, duration: AppMotion.typing);
  late final Animation<double> _fade = Tween<double>(begin: 0.35, end: 1.0)
      .animate(CurvedAnimation(parent: _c, curve: AppMotion.flowCurve));

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final reduce = MediaQuery.disableAnimationsOf(context);
    if (widget.blinking && !reduce) {
      if (!_c.isAnimating) _c.repeat(reverse: true);
    } else if (_c.isAnimating) {
      _c.stop();
    }
    final color = widget.toggled
        ? theme.colorScheme.primary
        : theme.colorScheme.outline;
    final chip = Opacity(
      // Disabled must read inert — a full-strength control that does
      // nothing looks broken (paperclip mid-turn).
      opacity: widget.onTap == null ? 0.4 : 1.0,
      child: TactileScale(
        enabled: widget.onTap != null,
        child: InkWell(
          onTap: widget.onTap,
          borderRadius: AppRadius.controlBorder,
          // Hit area ≥44 tall around the 36px visual — the tool row is
          // a thumb-quick zone. The pad lives inside the InkWell's
          // child so the gesture box covers it.
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 2),
            child: Container(
              height: 36,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              decoration: BoxDecoration(
                borderRadius: AppRadius.controlBorder,
                border: Border.all(color: theme.colorScheme.outlineVariant),
                color:
                    widget.toggled ? theme.colorScheme.primaryContainer : null,
              ),
              child: Icon(widget.icon, size: 16, color: color),
            ),
          ),
        ),
      ),
    );
    return Tooltip(
      message: widget.tooltip,
      // Only a blinking chip pays for the transition wrapper — a static
      // chip rests at full opacity with no controller in the tree.
      child: widget.blinking
          ? FadeTransition(
              opacity:
                  reduce ? const AlwaysStoppedAnimation(1.0) : _fade,
              child: chip,
            )
          : chip,
    );
  }
}

class _ActionButton extends StatelessWidget {
  const _ActionButton({
    required this.turnActive,
    required this.stopping,
    required this.hasInput,
    required this.sendAllowed,
    required this.tooltip,
    required this.onSend,
    required this.onSteer,
    required this.onStop,
  });

  final bool turnActive;
  final bool stopping;
  final bool hasInput;

  /// Idle-send gate for read-only (IM channel) sessions — false unless
  /// the current text is a read-only-safe slash command. Steering/stopping
  /// an in-flight turn stays available (server-side turn control).
  final bool sendAllowed;
  final String tooltip;
  final VoidCallback onSend;
  final VoidCallback onSteer;
  final VoidCallback onStop;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final bool enabled;
    final IconData icon;
    final VoidCallback? onPressed;

    if (turnActive) {
      if (stopping) {
        enabled = false;
        icon = Icons.stop;
        onPressed = null;
      } else if (hasInput) {
        enabled = true;
        icon = LucideIcons.send;
        onPressed = onSteer;
      } else {
        enabled = true;
        // Filled stop square — lucide is an outline-only font, so the
        // previous fill:1.0 on LucideIcons.square silently did nothing.
        icon = Icons.stop;
        onPressed = onStop;
      }
    } else {
      icon = LucideIcons.send;
      enabled = hasInput && sendAllowed;
      onPressed = enabled ? onSend : null;
    }

    return Tooltip(
      message: tooltip,
      child: TactileScale(
        enabled: onPressed != null,
        child: InkWell(
          onTap: onPressed,
          borderRadius: AppRadius.controlBorder,
          // 44×44 hit box around the 36px visual — the send/stop is the
          // highest-frequency thumb target in the app. The pad lives
          // inside the InkWell's child so the gesture box covers it.
          child: Padding(
            padding: const EdgeInsets.all(4),
            child: Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                borderRadius: AppRadius.controlBorder,
                color: enabled
                    ? theme.colorScheme.primary
                    : theme.colorScheme.secondaryContainer,
              ),
              child: Icon(
                icon,
                // Material's stop square is a bare filled square — at
                // the shared 16px it reads undersized against the 36px
                // button; 25px ≈ 0.7 of it balances the glyph (user
                // feedback, twice).
                size: icon == Icons.stop ? 25 : 16,
                color: enabled
                    ? theme.colorScheme.onPrimary
                    : theme.colorScheme.outline,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Rewind banner above the field (重发 armed): one line naming what
/// sending will do, plus the cancel affordance. Flat on the card — a
/// tinted box inside the composer would be a box in a box (DESIGN.md).
class _ResendHint extends StatelessWidget {
  const _ResendHint({required this.message, required this.onCancel});

  final String message;
  final VoidCallback? onCancel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l = AppLocalizations.of(context)!;
    return Row(
      children: [
        Icon(LucideIcons.rotateCcw, size: 14, color: theme.colorScheme.primary),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            message,
            style: theme.textTheme.labelSmall
                ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
        ),
        // 44×44 hit box around the 16px glyph — the same thumb budget as
        // the tool row below.
        IconButton(
          tooltip: l.chatResendCancel,
          onPressed: onCancel,
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints.tightFor(width: 44, height: 44),
          icon: const Icon(LucideIcons.x, size: 16),
        ),
      ],
    );
  }
}

/// Pending-image chip for the composer strip. Resolves through
/// [chatImageProvider] like the bubbles do: freshly picked images are
/// data URLs, but a 重发 refill hands back the gateway URLs history
/// carries (cookie-gated, sometimes root-relative) — a bare
/// Image.network shows those as broken.
class _PendingThumb extends ConsumerWidget {
  const _PendingThumb({required this.url, required this.onRemove});

  final String url;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final auth = ref.watch(authControllerProvider);
    return Stack(
      // None — the remove hit box bleeds past the thumb's corner.
      clipBehavior: Clip.none,
      children: [
        ClipRRect(
          borderRadius: AppRadius.controlBorder,
          child: Image(
            image: chatImageProvider(url, baseUrl: auth.baseUrl, cookie: auth.sid),
            width: 88,
            height: 88,
            fit: BoxFit.cover,
            gaplessPlayback: true,
            errorBuilder: (_, _, _) => Container(
              width: 88,
              height: 88,
              color: scheme.secondaryContainer,
              child: Icon(
                LucideIcons.imageOff,
                size: 20,
                color: scheme.outline,
              ),
            ),
          ),
        ),
        _RemoveBadge(onTap: onRemove),
      ],
    );
  }
}

/// Pending non-image file chip for the composer strip — same 88px row
/// height as the image thumbs so mixed strips stay aligned.
class _PendingFileChip extends StatelessWidget {
  const _PendingFileChip({required this.name, required this.onRemove});

  final String name;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Container(
          height: 88,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            color: scheme.secondaryContainer,
            borderRadius: AppRadius.controlBorder,
            border: Border.all(color: scheme.outlineVariant),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                LucideIcons.fileText,
                size: 20,
                color: scheme.onSecondaryContainer,
              ),
              const SizedBox(height: 4),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 104),
                child: Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: AppType.caption,
                    color: scheme.onSecondaryContainer,
                  ),
                ),
              ),
            ],
          ),
        ),
        _RemoveBadge(onTap: onRemove),
      ],
    );
  }
}

/// Corner remove ✕ shared by the pending-image thumb and the pending
/// file chip: a 28px hit box around the 20px scrim chip, bleeding past
/// the host Stack's corner (both host Stacks clip none).
class _RemoveBadge extends StatelessWidget {
  const _RemoveBadge({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Positioned(
      top: -4,
      right: -4,
      child: InkWell(
        onTap: onTap,
        child: SizedBox(
          width: 28,
          height: 28,
          child: Center(
            child: Container(
              decoration: BoxDecoration(
                color: scheme.scrim,
                shape: BoxShape.circle,
              ),
              padding: const EdgeInsets.all(3),
              child: Icon(
                LucideIcons.x,
                size: 14,
                color: scheme.onInverseSurface,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
