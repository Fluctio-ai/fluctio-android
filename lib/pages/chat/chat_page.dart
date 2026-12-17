import 'dart:async';
import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:flutter_image_compress/flutter_image_compress.dart';

import '../../api/api_client.dart';
import '../../chat/chat_controller.dart';
import '../../chat/chat_engine.dart';
import '../../chat/models.dart';
import '../../chat/rewind.dart';
import '../../chat/slash_commands.dart';
import '../../l10n/app_localizations.dart';
import '../../ui/breakpoints.dart';
import '../../ui/fling_detector.dart';
import '../../ui/pane_divider.dart';
import '../../ui/load_states.dart';
import '../../theme/app_theme.dart';
import '../../theme/tokens.dart';
import '../app_drawer.dart';
import '../../router.dart';
import '../../share/share_receiver.dart';
import 'chat_dashboard.dart';
import 'composer.dart';
import 'message_list.dart';
import 'panels.dart';
import 'typing_dots.dart';
import 'workspace_panel.dart';

/// Attachment source picked in the composer's paperclip sheet.
enum _AttachSource { files, images, camera }

/// Chat tab: agent picker in the app bar, transcript, composer, and the
/// sessions / todo sheets. The transcript state lives in
/// [chatStoreProvider]; this page only owns input-ephemeral state (text
/// field, pending images).
class ChatPage extends ConsumerStatefulWidget {
  const ChatPage({super.key, this.openSid = '', this.jumpSeq});

  /// Session to open on entry (the /c/:sid route parameter; '' = keep
  /// whatever the store holds). Consumed once — later rebuilds of the
  /// same element don't re-open.
  final String openSid;

  /// #seq-N anchor handed to the transcript (diary deep links).
  final int? jumpSeq;

  @override
  ConsumerState<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends ConsumerState<ChatPage>
    with WidgetsBindingObserver, RouteAware {
  final _input = TextEditingController();

  /// Handed to the Composer: a 重发 refill raises the keyboard through it
  /// without hunting down the field's context.
  final _inputFocus = FocusNode();
  final List<String> _pendingImages = [];
  final List<PendingAttachment> _pendingFiles = [];

  /// Title-tap "back to top" signal (WeChat parity): bumped on every
  /// header-title tap; MessageList listens and rolls the transcript to
  /// the oldest end of the currently loaded list.
  final _scrollToTopSignal = ValueNotifier<int>(0);

  /// Shared cap for the vision images + workspace files strips.
  static const _maxAttachments = 8;

  /// One-file ceiling. The multipart upload itself streams, but the
  /// picked file lives in memory as bytes + a base64 data URL until the
  /// send fires — 50MB is where that peaks near 200MB of heap.
  static const _maxFileBytes = 50 * 1024 * 1024;

  /// Whole-strip ceiling (approximated from data-URL length) — keeps the
  /// combined in-memory payload from ballooning across many files.
  static const _maxTotalBytes = 110 * 1024 * 1024;
  bool _routeSessionOpened = false;

  int get _attachCount => _pendingImages.length + _pendingFiles.length;

  bool get _attachFull => _attachCount >= _maxAttachments;

  /// Rewind target armed by "重发" (contract §5 rewind): the user turn the
  /// next send cuts back to. null = the composer sends normally. That
  /// turn's text, images and attachments are already sitting in the
  /// composer, so arming only has to carry the destination.
  UserEntry? _resendTarget;

  /// Conversation [_resendTarget] points into (`<agentId>|<sessionId>`) —
  /// a rewind only means something on the conversation it belongs to.
  String? _resendSession;

  /// A rewind send is in flight (history probe + cut + send).
  bool _resending = false;

  /// This page's route — the reveal listener hangs off its
  /// secondaryAnimation so a share stamped while the picker covered the
  /// page gets absorbed once the destination page surfaces.
  PageRoute<void>? _shareRoute;

  /// Docked workspace panel width (tablet split layout). Right-anchored;
  /// the drag handle adjusts it. A ValueNotifier keeps per-frame drag
  /// rebuilds scoped to the panel box — the transcript/composer subtree
  /// doesn't rebuild per pointer-move.
  final ValueNotifier<double> _panelWidth = ValueNotifier(380);

  void _onPanelDrag(double dx) {
    // Right-ANCHORED panel: the divider is its left edge, so dragging
    // right (positive dx) narrows it — the mirror of the left-anchored
    // master-detail lists.
    final size = MediaQuery.sizeOf(context);
    final maxW = (size.width * 0.5).clamp(300.0, 640.0);
    _panelWidth.value = (_panelWidth.value - dx).clamp(300.0, maxW);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didUpdateWidget(ChatPage old) {
    super.didUpdateWidget(old);
    // Same-route param change (/c/a → /c/b, e.g. a notification tap while
    // a conversation is open): go_router keys the page by the route
    // pattern, so this State is REUSED — re-arm the routed-session latch
    // or the tapped conversation never opens and the transcript stays on
    // the old session.
    if (old.openSid != widget.openSid) _routeSessionOpened = false;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // RouteAware registration needs the route, which only exists here.
    final route = ModalRoute.of(context) as PageRoute<void>;
    routeObserver.subscribe(this, route);
    // A destination stamped while the picker covers this page is
    // absorbed only after the page surfaces (see _absorbShare). go()
    // swaps or reuses routes without a fresh didChangeDependencies, so
    // watch the route's own reveal and retry once the frame settles.
    if (!identical(_shareRoute, route)) {
      _shareRoute?.secondaryAnimation?.removeStatusListener(_onShareRouteRevealed);
      _shareRoute = route;
      route.secondaryAnimation?.addStatusListener(_onShareRouteRevealed);
    }
    // Catch up on a share that arrived while this page wasn't listening
    // (build's ref.listen only fires on changes, never replays current
    // state). Deferred past the frame — absorbing writes provider state,
    // which Riverpod rejects inside a widget lifecycle.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _checkPendingShare();
    });
  }

  /// The route above fully cleared (picker popped, destination arrived):
  /// a targeted share that was waiting for this page can land now.
  void _onShareRouteRevealed(AnimationStatus status) {
    if (status != AnimationStatus.dismissed || !mounted) return;
    final share = ref.read(pendingShareProvider);
    if (share?.targetKey != null) _absorbShare(share);
  }

  /// Gatekeeper for inbound shares: one still awaiting a choice goes to
  /// the picker; one targeted at the open session is absorbed into the
  /// composer here (exactly once). Only fires on a genuine entry to this
  /// page — a go_router rebuild re-creates a stale ChatPage beneath a
  /// pushed route, and that instance must not push the picker again.
  void _checkPendingShare() {
    final route = ModalRoute.of(context);
    if (route == null || !route.isCurrent) return;
    final share = ref.read(pendingShareProvider);
    if (share == null) return;
    if (share.targetKey == null) {
      // Awaiting a destination (e.g. login just completed under a share
      // that arrived while logged out) — hand it to the picker. The root
      // state listener may have pushed it in this same frame, before the
      // Navigator applied the route; go_router's own state already knows.
      if (GoRouter.maybeOf(context)?.state.matchedLocation == '/share-target') {
        return;
      }
      context.push('/share-target');
      return;
    }
    _absorbShare(share);
  }

  @override
  void dispose() {
    _shareRoute?.secondaryAnimation?.removeStatusListener(_onShareRouteRevealed);
    routeObserver.unsubscribe(this);
    WidgetsBinding.instance.removeObserver(this);
    _input.dispose();
    _inputFocus.dispose();
    _panelWidth.dispose();
    _scrollToTopSignal.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Backgrounding kills the subscribe socket; the chat store reconnects
    // on resume so live events (and anything missed) flow again without a
    // restart.
    if (state == AppLifecycleState.resumed) {
      ref.read(chatStoreProvider.notifier).onAppResumed();
    }
  }

  /// Popped back onto the chat surface (todos / wiki / any pushed page
  /// above) — a turn that was still streaming gets its subscribe
  /// connection re-anchored; a settled transcript re-enters as-is.
  @override
  void didPopNext() => ref.read(chatStoreProvider.notifier).resumeIfTurning();

  /// Chat-only local overrides (web chatOnlyLocal parity): the chip is
  /// flippable on a brand-new chat before any session row exists; the
  /// override rides params.chatOnly on the first send and the sync
  /// method below persists it once the row lands.
  final Map<String, bool> _chatOnlyLocal = {};

  /// Per-send thinking switch (web thinkingEnabled parity,
  /// chat-screen.tsx:1581): page-level component state only — unlike
  /// chatOnly it never touches the session row or local storage, so a
  /// reload/session-switch returns to the default ON.
  bool _thinkingEnabled = true;

  /// Chat-only toggle inside the composer — optimistic flip, any time.
  Future<void> _toggleChatOnly(BuildContext context, bool on) async {
    final key = ref.read(chatStoreProvider).activeKey;
    if (key == null) return;
    final sessionId = key.substring(key.indexOf('|') + 1);
    setState(() => _chatOnlyLocal[sessionId] = on);
    _syncChatOnly();
  }

  /// Single writer (web parity): whenever a local override meets its
  /// persisted session row, push it once and drop the override —
  /// overrides for chats with no row yet just wait; they ride
  /// params.chatOnly on send. A failed push drops the override too,
  /// reverting the chip to the row's truth.
  void _syncChatOnly() {
    for (final e in _chatOnlyLocal.entries.toList()) {
      final row = ref
          .read(sessionsProvider)
          .value
          ?.where((s) => s.id == e.key)
          .firstOrNull;
      if (row == null) continue;
      void drop() {
        if (mounted) setState(() => _chatOnlyLocal.remove(e.key));
      }

      if (row.chatOnly == e.value) {
        drop(); // already persisted (params channel) — just clear
        continue;
      }
      () async {
        try {
          await ref.read(sessionsProvider.notifier).setChatOnly(e.key, e.value);
        } catch (_) {}
        drop();
      }();
    }
  }

  /// Image extensions route into the vision `images` channel; the rest
  /// become workspace `attachments`. Aligned with the web picker, which
  /// has no accept filter at all (chat-screen.tsx:3398).
  static const _imageExtensions = {'jpg', 'jpeg', 'png', 'webp', 'gif', 'heic', 'heif', 'bmp'};

  /// Re-encoded to fit the vision budget (raw camera files are huge);
  /// formats where a jpeg re-encode loses animation/alpha ship as-is.
  static const _reencodeExtensions = {'jpg', 'jpeg', 'heic', 'heif', 'bmp'};

  /// Common non-image types so data URLs carry a real content type; the
  /// server mostly keys off the filename, so the fallback is harmless.
  static const _mimeByExt = {
    'pdf': 'application/pdf',
    'txt': 'text/plain',
    'md': 'text/markdown',
    'csv': 'text/csv',
    'json': 'application/json',
    'xml': 'application/xml',
    'html': 'text/html',
    'zip': 'application/zip',
    'doc': 'application/msword',
    'docx': 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
    'xls': 'application/vnd.ms-excel',
    'xlsx': 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
    'ppt': 'application/vnd.ms-powerpoint',
    'pptx': 'application/vnd.openxmlformats-officedocument.presentationml.presentation',
    'mp3': 'audio/mpeg',
    'wav': 'audio/wav',
    'mp4': 'video/mp4',
  };

  /// Data-URL MIME for an image pick. The extension list names the
  /// common formats; an image-filtered pick can still surface others
  /// (avif, tiff), so fall back to `image/<ext>`.
  static String _imageMime(String ext) =>
      'image/${ext == 'jpg' || ext.isEmpty ? 'jpeg' : ext}';

  /// Append one image to the composer strip as a data URL.
  void _addPendingImage(String mime, Uint8List bytes) {
    setState(() => _pendingImages.add('data:$mime;base64,${base64Encode(bytes)}'));
  }

  Future<void> _pickAttachments({bool imagesOnly = false}) async {
    final l = AppLocalizations.of(context);
    try {
      // 10.x API — 11.x drops .platform but assumes the host enables
      // AGP built-in Kotlin, which this project deliberately doesn't
      // (gradle.properties android.builtInKotlin=false).
      final result = await FilePicker.platform.pickFiles(
        type: imagesOnly ? FileType.image : FileType.any,
        allowMultiple: true,
        withData: true,
      );
      if (result == null) return; // user dismissed the picker
      String? notice;
      for (final f in result.files) {
        final bytes = f.bytes;
        if (bytes == null) continue;
        if (_attachFull) {
          notice = l?.chatAttachLimit;
          break;
        }
        if (f.size > _maxFileBytes) {
          notice = l?.chatFileTooLarge(f.name);
          continue;
        }
        if (_pendingBytes() + f.size > _maxTotalBytes) {
          notice = l?.chatAttachTotalTooLarge;
          continue;
        }
        final ext = f.extension?.toLowerCase() ?? '';
        // An image-only pick routes every result to the vision channel —
        // the image filter can surface formats the extension list omits
        // (avif, tiff).
        if (imagesOnly || _imageExtensions.contains(ext)) {
          var payload = bytes;
          var mime = _imageMime(ext);
          if (_reencodeExtensions.contains(ext)) {
            final out = await _reencode(f.path);
            if (out != null) {
              payload = out;
              mime = 'image/jpeg';
            }
          }
          _addPendingImage(mime, payload);
        } else {
          setState(() => _pendingFiles.add(PendingAttachment(
            name: f.name,
            url: 'data:${_mimeByExt[ext] ?? 'application/octet-stream'};base64,${base64Encode(bytes)}',
          )));
        }
      }
      if (notice != null && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(notice)));
      }
    } catch (_) {
      if (mounted && l != null) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(l.chatPickAttachmentError)));
      }
    }
  }

  /// Camera shot for the vision channel — re-encoded to the same 1568px
  /// budget the file picker uses (raw camera files are huge).
  Future<void> _pickFromCamera() async {
    final l = AppLocalizations.of(context);
    try {
      final shot = await ImagePicker().pickImage(source: ImageSource.camera);
      if (shot == null || !mounted) return;
      if (_attachFull) {
        if (l != null) {
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text(l.chatAttachLimit)));
        }
        return;
      }
      // Compress first — the raw shot is only read when the codec refuses
      // the path (an uncompressed camera file is several MB otherwise).
      final out = await _reencode(shot.path);
      final bytes = out ?? await shot.readAsBytes();
      if (!mounted) return;
      _addPendingImage(
          out != null ? 'image/jpeg' : (shot.mimeType ?? 'image/jpeg'), bytes);
    } catch (_) {
      if (mounted && l != null) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(l.chatCameraError)));
      }
    }
  }

  /// Attachment source chooser: all files (the old default), a
  /// photos-only pick, or the camera.
  Future<void> _showAttachMenu() async {
    final source = await showModalBottomSheet<_AttachSource>(
      context: context,
      showDragHandle: true,
      barrierColor: AppTheme.scrimColor,
      builder: (sheetContext) {
        final l = AppLocalizations.of(sheetContext)!;
        final theme = Theme.of(sheetContext);
        final entries = [
          (LucideIcons.folderOpen, l.chatAttachFiles, _AttachSource.files),
          (LucideIcons.image, l.chatAttachImages, _AttachSource.images),
          (LucideIcons.camera, l.chatAttachCamera, _AttachSource.camera),
        ];
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 0, 24, 4),
                child: Text(l.chatAttach, style: theme.textTheme.labelLarge),
              ),
              for (final (icon, label, value) in entries)
                ListTile(
                  leading: Icon(icon, size: 20),
                  title: Text(label),
                  onTap: () => Navigator.of(sheetContext).pop(value),
                ),
            ],
          ),
        );
      },
    );
    if (!mounted) return;
    switch (source) {
      case null:
        return;
      case _AttachSource.files:
        await _pickAttachments();
      case _AttachSource.images:
        await _pickAttachments(imagesOnly: true);
      case _AttachSource.camera:
        await _pickFromCamera();
    }
  }

  /// Inbound share from another app (share_receiver): images/files join
  /// the pending strip under the same caps as the file picker, text
  /// joins the input. Matches on the share's own [PendingShare.targetKey]
  /// against the currently-open session; the picker drives openSession
  /// itself, so by absorb time the active session is already the target.
  void _absorbShare(PendingShare? share) {
    if (!mounted || share == null || share.targetKey == null) return;
    if (share.targetKey != ref.read(chatStoreProvider).activeKey) return;
    // Never absorb into a page the user can't see: a share stamped while
    // the picker covers this page must land on the page that survives the
    // go() to the destination — otherwise the draft dies with the stale
    // page and the share is lost (the picker's openSession has already
    // made activeKey match here). secondaryAnimation is > 0 while any
    // route sits on top, including the picker's exit animation; the
    // reveal listener retries once the route clears.
    final route = ModalRoute.of(context);
    if (route != null && (route.secondaryAnimation?.value ?? 0) > 0) return;
    ref.read(pendingShareProvider.notifier).clear();
    // The store's activeKey is this share's target — latch so a reused
    // element with a stale widget.openSid doesn't re-open a different
    // session on the next build (keeps the transcript in sync with the
    // just-absorbed share).
    _routeSessionOpened = true;
    final l = AppLocalizations.of(context);
    String? notice;
    setState(() {
      for (final img in share.images) {
        if (_attachFull) {
          notice = l?.chatAttachLimit;
          break;
        }
        _pendingImages.add(img);
      }
      for (final f in share.files) {
        if (_attachFull) {
          notice = l?.chatAttachLimit;
          break;
        }
        if (f.url.length * 3 ~/ 4 > _maxFileBytes) {
          notice = l?.chatFileTooLarge(f.name);
          continue;
        }
        if (_pendingBytes() + f.url.length * 3 ~/ 4 > _maxTotalBytes) {
          notice = l?.chatAttachTotalTooLarge;
          continue;
        }
        _pendingFiles.add(f);
      }
      if (share.text.isNotEmpty) {
        _input.text = _input.text.isEmpty ? share.text : '${_input.text}\n${share.text}';
      }
    });
    if (notice != null && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(notice!)));
    }
  }

  /// Approximate bytes held by the pending file strip (base64 length ×
  /// 3/4 — the constant inflation ratio makes it exact enough for a cap).
  int _pendingBytes() =>
      _pendingFiles.fold(0, (sum, a) => sum + a.url.length * 3 ~/ 4);

  /// Shrink a picked photo for the vision channel (1568px box, q70 — the
  /// knobs the old image_picker path used). Null = codec refused the
  /// file, caller keeps the original bytes.
  Future<Uint8List?> _reencode(String? path) async {
    if (path == null) return null;
    try {
      return await FlutterImageCompress.compressWithFile(
        path,
        minWidth: 1568,
        minHeight: 1568,
        quality: 70,
        format: CompressFormat.jpeg,
      );
    } catch (_) {
      return null;
    }
  }

  void _send() {
    final text = _input.text.trim();
    if (text.isEmpty && _pendingImages.isEmpty && _pendingFiles.isEmpty) return;
    // One rewind at a time — a second tap would race the first.
    if (_resending) return;
    HapticFeedback.lightImpact();
    // A rewind target turns this send into "cut back to that turn, then
    // send" (contract §5 rewind) instead of a plain append.
    final target = _resendTarget;
    if (target != null) {
      _sendRewind(target, text);
      return;
    }
    // Ride the local chat-only override on the first send (the
    // row doesn't exist yet for a PATCH; the server persists params.chatOnly).
    final key = ref.read(chatStoreProvider).activeKey;
    final pendingOnly =
        key == null ? null : _chatOnlyLocal[key.substring(key.indexOf('|') + 1)];
    ref.read(chatStoreProvider.notifier).send(text,
        images: List.of(_pendingImages),
        attachments: List.of(_pendingFiles),
        chatOnly: pendingOnly,
        thinking: _thinkingEnabled);
    _input.clear();
    setState(() {
      _pendingImages.clear();
      _pendingFiles.clear();
    });
  }

  /// "重发" on a user turn: that turn's text, images and still-data
  /// attachments drop back into the composer for review (web handleRetry
  /// parity) and the hint row names what sending will do. Nothing leaves
  /// the device until the user taps send.
  void _armResend(UserEntry entry) {
    if (entry.pendingSteer || entry.failed) return;
    setState(() {
      _resendTarget = entry;
      _resendSession = ref.read(chatStoreProvider).activeKey;
      // The composer becomes that message — typed-but-unsent text gives
      // way, exactly like the web's refill.
      _input.text = entry.text;
      _pendingImages
        ..clear()
        ..addAll(entry.imageUrls);
      _pendingFiles
        ..clear()
        ..addAll(entry.attachments.where((a) => a.url.isNotEmpty));
    });
    _input.selection = TextSelection.collapsed(offset: _input.text.length);
    _inputFocus.requestFocus();
  }

  /// Send with a rewind target armed (contract §5 rewind): the turn and
  /// everything after it get cut server-side, the transcript mirrors the
  /// cut, then this text goes out as the fresh turn. The draft clears
  /// optimistically and comes back whole — target included — whenever
  /// nothing was sent (a local guard, an unplaceable target, a 409).
  Future<void> _sendRewind(UserEntry target, String text) async {
    final key = ref.read(chatStoreProvider).activeKey;
    final pendingOnly =
        key == null ? null : _chatOnlyLocal[key.substring(key.indexOf('|') + 1)];
    final draftText = _input.text;
    final images = List.of(_pendingImages);
    final files = List.of(_pendingFiles);
    setState(() {
      _input.clear();
      _pendingImages.clear();
      _pendingFiles.clear();
      _resendTarget = null;
      _resending = true;
    });
    var sent = false;
    try {
      sent = await ref.read(chatStoreProvider.notifier).resendFrom(target, text,
          images: images,
          attachments: files,
          chatOnly: pendingOnly,
          thinking: _thinkingEnabled);
    } catch (e) {
      if (!mounted) return;
      _showResendError(e);
    } finally {
      if (mounted) {
        // Only the conversation the target belongs to gets its draft back;
        // the user has switched away otherwise, and it would land in the
        // wrong chat.
        final keepDraft = ref.read(chatStoreProvider).activeKey == key;
        setState(() {
          _resending = false;
          if (!sent && keepDraft) {
            _resendTarget = target;
            _resendSession = key;
            _input.text = draftText;
            _pendingImages.addAll(images);
            _pendingFiles.addAll(files);
          }
        });
      }
    }
  }

  /// Rewind failures in the product's own words; everything else reads
  /// through the generic API error copy.
  void _showResendError(Object e) {
    final l = AppLocalizations.of(context)!;
    final String? message = switch (e) {
      RewindLocateException() => l.chatResendLocateFailed,
      RewindRejectedException(code: 'turn_in_flight') => l.chatRewindBusy,
      RewindRejectedException(code: 'has_fork_children') => l.chatRewindForked,
      _ => null,
    };
    if (message != null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
    } else {
      showApiError(context, e);
    }
  }

  void _steer() {
    final text = _input.text.trim();
    if (text.isEmpty) return;
    ref.read(chatStoreProvider.notifier).steer(text);
    _input.clear();
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final agents = ref.watch(agentsProvider);
    final active = ref.watch(chatStoreProvider).active;
    // Shares resolved to a session land in its composer. A reused element
    // (same route) absorbs here; a freshly-built one (page swap) covers it
    // in didChangeDependencies — together they catch both paths.
    ref.listen(pendingShareProvider, (_, next) => _absorbShare(next));
    // Session rows landing (first send persisted) drive the chat-only
    // override sync — the listener pattern from the Riverpod race notes.
    ref.listen(sessionsProvider, (_, _) => _syncChatOnly());

    if (!agents.loaded) {
      return Scaffold(appBar: AppBar(title: Text(l.navChat)), body: const SkeletonListView());
    }
    // /c/:sid entry (deep links, session list): open the routed session
    // once agents are resolvable. Post-frame — openSession writes store
    // state synchronously and this frame is still mid-build.
    if (!_routeSessionOpened && widget.openSid.isNotEmpty && agents.selectedId != null) {
      _routeSessionOpened = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          ref.read(chatStoreProvider.notifier).openSession(agents.selectedId!, widget.openSid);
        }
      });
    }
    if (agents.agents.isEmpty) {
      return Scaffold(
        appBar: AppBar(title: Text(l.navChat)),
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(LucideIcons.bot, size: 40, color: theme.colorScheme.outline),
              const SizedBox(height: 12),
              Text(l.chatNoAgent, style: theme.textTheme.bodyMedium),
              const SizedBox(height: 12),
              FilledButton(
                onPressed: () => ref.read(agentsProvider.notifier).load(),
                child: Text(l.chatLoadAgents),
              ),
            ],
          ),
        ),
      );
    }

    final selected = agents.selected!;
    final store = ref.watch(chatStoreProvider);
    // 重发 exists only on a gateway that implements in-place rewind
    // (contract §5 rewind). The probe rides along here so it starts with
    // the first frame — reading it lazily at long-press would hide the
    // entry the first time around.
    final rewindSupported =
        ref.watch(chatRewindSupportedProvider).asData?.value ?? false;
    // A rewind target only means something on the conversation it points
    // into. Switching sessions, or a turn starting there by another path
    // (cron reply, steer echo), disarms it — the composer's send would
    // otherwise steer an unrelated turn while the hint promised a rewind.
    ref.listen(
        chatStoreProvider.select((s) => (s.activeKey, s.active?.turnActive ?? false)),
        (prev, next) {
      if (_resendTarget != null && (next.$1 != _resendSession || next.$2)) {
        setState(() => _resendTarget = null);
      }
    });
    // Slash-menu skill catalog (global + this agent's installs); empty
    // while loading/offline — the palette then shows commands only.
    final slashSkills = ref.watch(slashSkillsProvider).value ?? const <SkillInfo>[];
    final activeSessionId = store.activeKey?.substring(store.activeKey!.indexOf('|') + 1);
    final activeSession = activeSessionId == null
        ? null
        : ref.watch(sessionsProvider).value
            ?.where((s) => s.id == activeSessionId)
            .firstOrNull;
    final sessionTitle = activeSession?.title;
    // Web parity (chat-screen.tsx:1549): a session on any non-web
    // channel (IM, the heartbeat cron channel, …) opens read-only —
    // this app's send path can't deliver into the originating channel,
    // so composing here would write an orphan turn nobody sees. Empty /
    // web compose normally (contract §sessions).
    final readOnly = activeSession?.isReadOnlyChannel ?? false;
    final chatOnly = activeSessionId == null
        ? false
        : (_chatOnlyLocal[activeSessionId] ?? (activeSession?.chatOnly ?? false));
    final titleText = activeSessionId == null
        ? l.chatNew
        : (sessionTitle == null || sessionTitle.isEmpty ? l.chatNew : sessionTitle);
    final subText =
        '${selected.name}${selected.model.isEmpty ? '' : ' · ${selected.model}'}';
    // WeChat-style live working status (web workingLabel parity): shown
    // in the AppBar subtitle whenever a turn is in flight — including
    // after a refresh / scroll-up / rewind resync restored from
    // `turnInFlight` — and in the pinned strip above the composer.
    final runningTool = active?.runningToolName;
    final workingLabel = active == null || !active.turnActive
        ? null
        : active.phase == TurnPhase.reconnecting
            ? (active.statusReason == 'rate_limit'
                ? l.chatRateLimited(active.statusHint)
                : l.chatRetrying(active.statusHint))
            : runningTool != null
                ? l.chatAgentUsingTool(runningTool)
                : l.chatAgentTyping;
    // Tablet landscape (breakpoints.dart): the AppShell mounts the
    // permanent sidebar ABOVE this page (web app-shell parity), so the
    // page only owns its own chrome — modal drawer off, header inline in
    // the chat column, workspace panel docked right of the transcript.
    final wide = hasPermanentSidebar(context);
    final split = isChatSplit(context);
    final panelOpen = ref.watch(workspacePanelProvider.select((s) => s.open));
    // The session title leads (user preference); agent switching lives in
    // the drawer/sidebar header. Title gutters come from the global
    // AppBarTheme. Inline (wide) use: no status-bar padding, no leading
    // (the permanent sidebar replaces the drawer hamburger). Phone use:
    // the leading hamburger opens the shell drawer.
    AppBar chatHeader({required bool inline}) => AppBar(
          primary: !inline,
          automaticallyImplyLeading: !inline,
          leading: inline ? null : const ShellDrawerButton(),
          title: GestureDetector(
            behavior: HitTestBehavior.opaque,
            // Double-tap the title: stage 1 rolls the transcript to the
            // oldest loaded entry, stage 2 (already at the oldest) flips
            // one older page and rolls across it. Single taps stay inert.
            onDoubleTap: () => _scrollToTopSignal.value++,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                // Transcript-size + weight (user call 2026-11-19: 和内容
                // 一样的大小，只是加重 — body 15 still read a step larger
                // than the 13.5 transcript next to it).
                Text(titleText,
                    maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium?.copyWith(
                        fontSize: AppType.transcript, fontWeight: FontWeight.w600)),
                if (workingLabel != null)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 6,
                        height: 6,
                        decoration: BoxDecoration(
                            color: theme.colorScheme.primary, shape: BoxShape.circle),
                      ),
                      const SizedBox(width: AppSpace.xs),
                      Flexible(
                        child: Text(workingLabel,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTheme.chatMetaStyle(theme.colorScheme)
                                .copyWith(color: theme.colorScheme.primary)),
                      ),
                    ],
                  )
                else
                  Text(subText,
                      maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: AppTheme.chatMetaStyle(theme.colorScheme)),
              ],
            ),
          ),
          actions: activeSessionId == null || activeSessionId.isEmpty
              ? null
              : [
                  IconButton(
                    tooltip: l.chatFiles,
                    // Split layout: toggle the docked panel (highlighted
                    // while open); elsewhere: the modal sheet.
                    isSelected: split && panelOpen,
                    onPressed: () => split
                        ? ref.read(workspacePanelProvider.notifier).toggle()
                        : showFilesSheet(context),
                    icon: const Icon(LucideIcons.folderOpen),
                  ),
                  IconButton(
                    tooltip: l.chatTodo,
                    onPressed: () => showTodoSheet(context),
                    icon: const Icon(LucideIcons.listTodo),
                  ),
                ],
        );
    Widget chatBody() {
      if (active == null) return const SkeletonListView(itemCount: 4);
      return Row(
                children: [
                  Expanded(
                    child: Column(
                children: [
                  if (wide) chatHeader(inline: true),
                  if (active.phase == TurnPhase.reconnecting) _ReconnectBanner(hint: active.statusHint),
                  Expanded(
                    // Keyed by session: entrance-animation bookkeeping lives
                    // in MessageList's state and must reset on switch.
                    //
                    // Tapping anywhere in the transcript drops the
                    // composer's focus (user feedback 2026-11-21: the
                    // keyboard otherwise never yields). opaque so blank
                    // areas hit too; deeper recognizers (links, image
                    // taps, long-press, scroll drags) still win the
                    // arena — only an unclaimed tap unfocuses.
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => FocusManager.instance.primaryFocus?.unfocus(),
                      child: _input.text.isEmpty &&
                              _pendingImages.isEmpty &&
                              !active.turnActive &&
                              !active.historyLoading &&
                              active.entries.isEmpty
                          ? const ChatDashboard()
                          : MessageList(
                              key: ValueKey(ref.watch(chatStoreProvider).activeKey),
                              state: active,
                              jumpSeq: widget.jumpSeq,
                              scrollToTop: _scrollToTopSignal,
                              onResend:
                                  rewindSupported && !readOnly ? _armResend : null),
                    ),
                  ),
                  // Bottom chrome stack (z: transcript < fade < front
                  // column). The 32px fade band keeps its original seat
                  // straddling the top of this Stack (top: -16); the front
                  // column paints AFTER it, so the working strip's text
                  // floats ON the fade (semi-transparent edge just above
                  // the glyphs, opaque band behind them) instead of being
                  // covered by it. Idle layout (no working strip) is
                  // pixel-identical to the pre-strip composer fade.
                  Stack(
                    clipBehavior: Clip.none,
                    children: [
                      Positioned(
                        top: -16,
                        left: 0,
                        right: 0,
                        height: 32,
                        child: IgnorePointer(
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                colors: [
                                  theme.scaffoldBackgroundColor.withValues(alpha: 0),
                                  theme.scaffoldBackgroundColor,
                                  theme.scaffoldBackgroundColor,
                                ],
                                stops: const [0.0, 0.35, 1.0],
                              ),
                            ),
                          ),
                        ),
                      ),
                      Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _SlashPalette(
                            // Hidden while a rewind is armed: a palette pick
                            // dispatches straight through send(), which would
                            // append instead of rewinding.
                            matches: readOnly || _resendTarget != null
                                ? const []
                                : matchSlashCommands(_input.text, skills: slashSkills),
                            enabled: !active.turnActive || _input.text.trim().isNotEmpty,
                            onPick: (cmd) {
                              // Skills take a prompt after the name — insert
                              // `/<name> ` and keep typing (web selectItem,
                              // chat-screen.tsx:960); built-in commands dispatch
                              // immediately as before.
                              if (cmd.isSkill) {
                                _input.text = '/${cmd.name} ';
                                _input.selection =
                                    TextSelection.collapsed(offset: _input.text.length);
                                setState(() {});
                                return;
                              }
                              _input.clear();
                              setState(() {});
                              ref.read(chatStoreProvider.notifier).send(cmd.invoke);
                            },
                          ),
                          // Upstream retry tier (contract §4 `reconnecting`):
                          // a quiet pill above the composer while the server
                          // rides out a provider hiccup or 429 backoff.
                          if (active.turnActive &&
                              active.phase != TurnPhase.reconnecting &&
                              active.statusHint.isNotEmpty)
                            _RetryPill(
                              attempt: active.statusHint,
                              rateLimited: active.statusReason == 'rate_limit',
                            )
                          else if (workingLabel != null)
                            // Pinned working strip floating on the fade band
                            // above the composer (web parity).
                            _WorkingStrip(label: workingLabel),
                          Composer(
                            controller: _input,
                            focusNode: _inputFocus,
                            state: active,
                            resendArmed: _resendTarget != null,
                            onCancelResend: () => setState(() => _resendTarget = null),
                            pendingImages: _pendingImages,
                            pendingFiles: _pendingFiles,
                            chatOnly: chatOnly,
                            thinkingEnabled: _thinkingEnabled,
                            readOnly: readOnly,
                            readOnlyChannel: activeSession?.channel ?? '',
                            onToggleChatOnly: (on) => _toggleChatOnly(context, on),
                            onToggleThinking: (on) =>
                                setState(() => _thinkingEnabled = on),
                            onChanged: () => setState(() {}),
                            onPickAttachments: _showAttachMenu,
                            onRemoveImage: (i) => setState(() => _pendingImages.removeAt(i)),
                            onRemoveFile: (i) => setState(() => _pendingFiles.removeAt(i)),
                            onBtw: activeSessionId == null
                                ? null
                                : () => showBtwSheet(context,
                                    agentId: selected.id, sessionId: activeSessionId),
                            onSend: _send,
                            onSteer: _steer,
                            onStop: () => ref.read(chatStoreProvider.notifier).stop(),
                          ),
                        ],
                      ),
                    ],
                  ),
                ],
                    ),
                  ),
                  if (split && panelOpen) ...[
                    PaneDivider(onDrag: _onPanelDrag),
                    ValueListenableBuilder<double>(
                      valueListenable: _panelWidth,
                      // The panel builds once; only the sizing box
                      // re-layouts around it per drag frame.
                      child: WorkspacePanel(
                          agentId: selected.id,
                          sessionId: activeSessionId ?? ''),
                      builder: (context, w, child) =>
                          SizedBox(width: w, child: child),
                    ),
                  ],
                ],
              );
    }

    // Double-back-to-exit lives on the AppShell now: with the ShellRoute,
    // a back at the inner navigator's bottom routes to the ROOT navigator,
    // so a PopScope here is never consulted (it silently stopped working
    // when the shell landed).
    return Scaffold(
        // Drawer: hosted by the AppShell on phones (side-by-side dock,
        // ShellDrawerButton in the header) and the permanent sidebar on
        // wide layouts. Edge drags + flings land in the shell too.
        // Wide: no global appBar — the header renders inside the chat
        // column (chatHeader below) so it never spans the sidebar/panel.
        appBar: wide ? null : chatHeader(inline: false),
        // SafeArea only on wide (no Scaffold appBar to absorb the status
        // bar); the phone path keeps its exact pre-shell layout.
        // SafeArea only on wide (no Scaffold appBar to absorb the status
        // bar); the phone path keeps its exact pre-shell layout.
        body: wide
            ? SafeArea(top: true, bottom: false, child: chatBody())
            : DrawerFling(child: chatBody()),
    );
  }
}

/// `/` command palette above the composer — the mobile equivalent of the
/// web composer's slash menu; picking an entry sends it directly.
class _SlashPalette extends StatelessWidget {
  const _SlashPalette({required this.matches, required this.enabled, required this.onPick});

  final List<SlashCommand> matches;
  final bool enabled;
  final ValueChanged<SlashCommand> onPick;

  @override
  Widget build(BuildContext context) {
    if (matches.isEmpty || !enabled) return const SizedBox.shrink();
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
      child: Material(
        color: theme.colorScheme.surface,
        elevation: 4,
        borderRadius: AppRadius.cardBorder,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 264),
          child: ListView.builder(
            shrinkWrap: true,
            itemCount: matches.length,
            itemBuilder: (context, i) {
              final cmd = matches[i];
              return InkWell(
                onTap: () => onPick(cmd),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  child: Row(
                    children: [
                      // Skills carry a puzzle glyph + bare name (web
                      // SlashMenu parity); commands keep the `/name`
                      // monospace token.
                      if (cmd.isSkill) ...[
                        Icon(LucideIcons.puzzle,
                            size: 14, color: theme.colorScheme.outline),
                        const SizedBox(width: 8),
                      ],
                      Text(
                        cmd.isSkill ? cmd.name : cmd.invoke,
                        style: theme.textTheme.labelLarge
                            ?.copyWith(fontFamily: 'monospace', color: theme.colorScheme.primary),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          cmd.description,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style:
                              theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

/// Pinned working indicator above the composer: three drifting surge-cyan
/// dots + the current activity label. Unlike a bubble inside the reverse
/// transcript, it never scrolls off-screen when the user reads older
/// history mid-turn.
class _WorkingStrip extends StatelessWidget {
  const _WorkingStrip({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(AppSpace.lg, 0, AppSpace.lg, AppSpace.xs),
      child: Row(
        children: [
          TypingDots(size: 5, color: scheme.primary.withValues(alpha: 0.85)),
          const SizedBox(width: AppSpace.sm),
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelSmall?.copyWith(color: scheme.outline),
            ),
          ),
        ],
      ),
    );
  }
}

class _ReconnectBanner extends StatelessWidget {
  const _ReconnectBanner({required this.hint});

  final String hint;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l = AppLocalizations.of(context)!;
    return Container(
      width: double.infinity,
      color: theme.colorScheme.secondaryContainer,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      child: Row(
        children: [
          Icon(LucideIcons.wifiOff, size: 14, color: theme.colorScheme.outline),
          const SizedBox(width: 8),
          Text(
            hint.isEmpty ? l.chatReconnecting : '${l.chatReconnecting} · $hint',
            style: theme.textTheme.bodySmall
                ?.copyWith(color: theme.colorScheme.onSecondaryContainer),
          ),
        ],
      ),
    );
  }
}

/// The server's upstream retry tier in progress (model provider
/// connection loss, or a 429 throttle with `reason:"rate_limit"`): one
/// quiet pill above the composer, gone on the first progress frame.
/// Web parity for the streaming pill (`chat-screen.tsx:2907`), without
/// the loop animation — this app already runs one loop (typing dots)
/// and DESIGN.md caps a screen at two.
class _RetryPill extends StatelessWidget {
  const _RetryPill({required this.attempt, required this.rateLimited});

  final String attempt;
  final bool rateLimited;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l = AppLocalizations.of(context)!;
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Center(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerHighest.withValues(alpha: 0.6),
            borderRadius: BorderRadius.circular(999),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(rateLimited ? LucideIcons.timer : LucideIcons.refreshCw,
                  size: 14, color: scheme.outline),
              const SizedBox(width: 6),
              Text(
                rateLimited ? l.chatRateLimited(attempt) : l.chatRetrying(attempt),
                style: theme.textTheme.labelSmall
                    ?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
