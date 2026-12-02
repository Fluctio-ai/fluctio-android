import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../api/api_client.dart';
import '../../chat/chat_controller.dart';
import '../../chat/markdown.dart';
import '../../l10n/app_localizations.dart';
import '../../research/research_models.dart';
import '../../research/research_repo.dart';
import '../../theme/tokens.dart';
import '../../ui/dialogs.dart';
import '../../ui/load_states.dart';
import '../../ui/row_meta.dart';
import '../../util/open_url.dart';

/// Native research outline (web `research-outline.tsx`, below-xl form):
/// a focused level carousel — the focused parent on top, its children as
/// cards, the active card's children on the bottom strip. Node turns run
/// async; the page polls every 2s while any node is running.
class ResearchDetailPage extends ConsumerStatefulWidget {
  const ResearchDetailPage({super.key, required this.rid});

  final String rid;

  @override
  ConsumerState<ResearchDetailPage> createState() => _ResearchDetailPageState();
}

class _ResearchDetailPageState extends ConsumerState<ResearchDetailPage>
    with WidgetsBindingObserver {
  /// Parent chain above the current level. Until the user navigates, the
  /// initial view focuses the single root (its children are the level).
  List<String> _path = const [];
  bool _pathSeeded = false;
  String? _activeId;
  String? _expandedId;
  final Set<String> _checked = {};
  bool _spawning = false;
  bool _composing = false;

  Timer? _poll;
  (String, String)? _pollKey;

  final _followUp = TextEditingController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _poll?.cancel();
    _followUp.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      _poll?.cancel();
      _poll = null;
      _pollKey = null;
    } else if (state == AppLifecycleState.resumed) {
      _refresh();
    }
  }

  (String, String)? _currentKey() {
    final agentId = ref.read(agentsProvider).selectedId;
    if (agentId == null || agentId.isEmpty) return null;
    return (agentId, widget.rid);
  }

  void _refresh() {
    final key = _currentKey();
    if (key != null) ref.invalidate(researchTreeProvider(key));
  }

  void _syncPolling((String, String) key, ResearchTree? tree) {
    final running = tree?.anyRunning ?? false;
    if (_poll != null && _pollKey != key) {
      _poll!.cancel();
      _poll = null;
    }
    if (running && _poll == null) {
      _pollKey = key;
      _poll = Timer.periodic(const Duration(seconds: 2), (_) {
        final t = ref.read(researchTreeProvider(key)).value;
        if (t == null || !t.anyRunning) {
          _poll?.cancel();
          _poll = null;
          _pollKey = null;
          return;
        }
        ref.invalidate(researchTreeProvider(key));
      });
    } else if (!running && _poll != null) {
      _poll!.cancel();
      _poll = null;
      _pollKey = null;
    }
  }

  List<String> _effectivePath(ResearchTree tree) {
    final roots = tree.childrenOf(null);
    final single = roots.length == 1 ? roots.single : null;
    final base = _pathSeeded ? _path : (single != null ? [single.id] : const <String>[]);
    return [for (final id in base) if (tree.byId.containsKey(id)) id];
  }

  void _goUp(List<String> path) {
    if (path.isEmpty) return;
    final cameFrom = path.last;
    setState(() {
      _pathSeeded = true;
      _path = path.sublist(0, path.length - 1);
      _activeId = cameFrom;
      _expandedId = null;
    });
  }

  void _enter(ResearchNode node, List<String> path, ResearchTree tree) {
    final kids = tree.childrenOf(node.id);
    if (kids.isEmpty) return;
    setState(() {
      _pathSeeded = true;
      _path = [...path, node.id];
      _activeId = kids.first.id;
      _expandedId = null;
    });
  }

  void _toggle(ResearchNode node) {
    setState(() {
      _activeId = node.id;
      if (!node.isDone) return;
      if (_expandedId == node.id) {
        _expandedId = null;
      } else {
        _expandedId = node.id;
        _followUp.clear();
      }
    });
  }

  void _toggleCheck(ResearchNode node) {
    setState(() {
      if (!_checked.remove(node.id)) _checked.add(node.id);
    });
  }

  Future<void> _stop((String, String) key, ResearchNode node) async {
    try {
      await ref.read(researchRepoProvider).stop(key.$1, key.$2, node.id);
    } catch (e) {
      if (mounted) showApiError(context, e);
    }
    ref.invalidate(researchTreeProvider(key));
  }

  Future<void> _retry((String, String) key, ResearchNode node) async {
    try {
      await ref.read(researchRepoProvider).retry(key.$1, key.$2, node.id);
    } catch (e) {
      if (mounted) showApiError(context, e);
    }
    ref.invalidate(researchTreeProvider(key));
  }

  Future<void> _spawn(
    (String, String) key,
    List<String> path,
    ResearchNode parent,
    String question,
  ) async {
    final q = question.trim();
    if (q.isEmpty || _spawning) return;
    setState(() => _spawning = true);
    try {
      final nodeId =
          await ref.read(researchRepoProvider).createNode(key.$1, key.$2, parent.id, q);
      if (!mounted) return;
      _followUp.clear();
      setState(() {
        _spawning = false;
        // Web parity: spawning under a card enters it so the new running
        // child is visible immediately.
        _pathSeeded = true;
        _path = [...path, parent.id];
        _activeId = nodeId.isEmpty ? null : nodeId;
        _expandedId = null;
      });
      ref.invalidate(researchTreeProvider(key));
    } catch (e) {
      if (!mounted) return;
      setState(() => _spawning = false);
      showApiError(context, e);
    }
  }

  Future<void> _compose((String, String) key) async {
    if (_checked.isEmpty || _composing) return;
    final l = AppLocalizations.of(context)!;
    final count = _checked.length;
    final instruction = TextEditingController();
    final text = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l.researchComposeTitle),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(l.researchComposeDesc(count)),
            const SizedBox(height: AppSpace.md),
            TextField(
              controller: instruction,
              maxLines: 3,
              decoration: InputDecoration(
                hintText: l.researchComposeInstructionPh,
              ),
            ),
          ],
        ),
        actionsPadding: EdgeInsets.zero,
        actions: [
          dialogActionsBar(
            dialogContext,
            onCancel: () => Navigator.of(dialogContext).pop(),
            confirmLabel: l.researchComposeRun,
            onConfirm: () => Navigator.of(dialogContext).pop(instruction.text.trim()),
          ),
        ],
      ),
    );
    instruction.dispose();
    if (text == null || !mounted) return;

    final nav = Navigator.of(context, rootNavigator: true);
    setState(() => _composing = true);
    var progressShown = true;
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => PopScope(
        canPop: false,
        child: AlertDialog(
          content: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(
                  width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)),
              const SizedBox(width: AppSpace.md),
              Flexible(child: Text(l.researchComposeRunning)),
            ],
          ),
        ),
      ),
    );
    try {
      final summary = await ref
          .read(researchRepoProvider)
          .compose(key.$1, key.$2, _checked.toList(), text);
      if (progressShown) {
        progressShown = false;
        try {
          nav.pop();
        } catch (_) {}
      }
      if (!mounted) return;
      setState(() {
        _composing = false;
        _checked.clear();
      });
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(l.researchComposeDone),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(l.researchComposeDoneDesc(count)),
                const SizedBox(height: AppSpace.sm),
                transcriptMarkdown(context, summary),
              ],
            ),
          ),
          actionsPadding: EdgeInsets.zero,
          actions: [
            dialogActionsBar(dialogContext,
                onCancel: () => Navigator.of(dialogContext).pop()),
          ],
        ),
      );
    } catch (e) {
      if (progressShown) {
        progressShown = false;
        try {
          nav.pop();
        } catch (_) {}
      }
      if (!mounted) return;
      setState(() => _composing = false);
      showApiError(context, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final agentId = ref.watch(agentsProvider.select((a) => a.selectedId ?? ''));
    if (agentId.isEmpty) {
      return Scaffold(
        appBar: AppBar(title: Text(l.navResearch)),
        body: Center(child: Text(l.chatNoAgent)),
      );
    }
    final key = (agentId, widget.rid);
    final async = ref.watch(researchTreeProvider(key));
    final tree = async.value;
    _syncPolling(key, tree);
    final title = tree?.research.title ?? '';

    return Scaffold(
      appBar: AppBar(
        title: Text(
          title.isEmpty ? l.navResearch : title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          if (_checked.isNotEmpty)
            IconButton(
              tooltip: l.researchCompose,
              onPressed: _composing ? null : () => _compose(key),
              icon: Badge.count(
                count: _checked.length,
                backgroundColor: Theme.of(context).colorScheme.primary,
                textColor: Theme.of(context).colorScheme.onPrimary,
                child: const Icon(LucideIcons.notebookPen),
              ),
            ),
        ],
      ),
      body: tree == null
          ? (async.hasError
              ? ErrorPane(
                  message: async.error is ApiException &&
                          (async.error as ApiException)
                              .message
                              .toLowerCase()
                              .contains('not found')
                      ? l.researchNotFound
                      : l.researchListError,
                  onRetry: () => ref.invalidate(researchTreeProvider(key)),
                  retryLabel: l.chatLoadAgents,
                )
              : const SkeletonListView())
          : _buildTree(context, key, tree),
    );
  }

  Widget _buildTree(BuildContext context, (String, String) key, ResearchTree tree) {
    final l = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final spine = scheme.outline.withValues(alpha: 0.4);
    final path = _effectivePath(tree);
    final parent = path.isEmpty ? null : tree.byId[path.last];
    final level = parent == null ? tree.childrenOf(null) : tree.childrenOf(parent.id);
    final active = level.where((n) => n.id == _activeId).firstOrNull ?? level.firstOrNull;
    final activeKids = active == null ? const <ResearchNode>[] : tree.childrenOf(active.id);

    Widget connector() => Align(
          alignment: Alignment.centerLeft,
          child: Padding(
            padding: const EdgeInsets.only(left: 28),
            child: Container(width: 1, height: 16, color: spine),
          ),
        );

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
              AppSpace.md, AppSpace.sm, AppSpace.md, 0),
          child: _PrevStrip(
            parent: parent,
            onTap: path.isEmpty ? null : () => _goUp(path),
          ),
        ),
        // Web outline spine: a hairline runs from the parent strip through
        // the level's card gaps down to the next-level strip. Cards are
        // opaque, so it only shows in the gaps and the empty area.
        connector(),
        Expanded(
          child: Stack(
            children: [
              if (level.isNotEmpty)
                Positioned(
                  left: 28,
                  top: 0,
                  bottom: 0,
                  child: Container(width: 1, color: spine),
                ),
              level.isEmpty
                  ? Center(
                      child: Text(
                        parent == null ? l.researchEmpty : l.researchNoChildren,
                        style: theme.textTheme.bodyMedium
                            ?.copyWith(color: scheme.outline),
                      ),
                    )
                  : ListView.builder(
                      padding: const EdgeInsets.fromLTRB(
                          AppSpace.md, 0, AppSpace.md, AppSpace.sm),
                      itemCount: level.length,
                      itemBuilder: (context, i) {
                        final node = level[i];
                        return Padding(
                          padding: const EdgeInsets.only(bottom: AppSpace.sm),
                          child: _ResearchCard(
                            node: node,
                            active: active?.id == node.id,
                            expanded: _expandedId == node.id,
                            checked: _checked.contains(node.id),
                            spawning: _spawning,
                            childCount: tree.childrenOf(node.id).length,
                            followUp: _followUp,
                            onTap: () => _toggle(node),
                            onToggleCheck: () => _toggleCheck(node),
                            onStop: () => _stop(key, node),
                            onRetry: () => _retry(key, node),
                            onEnter: () => _enter(node, path, tree),
                            onSpawn: (q) => _spawn(key, path, node, q),
                          ),
                        );
                      },
                    ),
            ],
          ),
        ),
        connector(),
        Padding(
          padding: const EdgeInsets.fromLTRB(
              AppSpace.md, 0, AppSpace.md, AppSpace.sm),
          child: _NextStrip(
            active: active,
            childCount: activeKids.length,
            firstChild: activeKids.firstOrNull,
            onTap: active == null || activeKids.isEmpty
                ? null
                : () => _enter(active, path, tree),
          ),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Outline parts

class _PrevStrip extends StatelessWidget {
  const _PrevStrip({required this.parent, required this.onTap});

  final ResearchNode? parent;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    if (parent == null) {
      return _StripShell(
        icon: LucideIcons.chevronUp,
        label: l.researchTopLevel,
      );
    }
    final preview = parent!.preview.isNotEmpty
        ? parent!.preview
        : (parent!.isRunning ? l.researchNodeRunning : parent!.error);
    return _StripShell(
      icon: LucideIcons.chevronUp,
      label: l.researchPrevLevel,
      question: parent!.question,
      preview: preview,
      onTap: onTap,
    );
  }
}

class _NextStrip extends StatelessWidget {
  const _NextStrip({
    required this.active,
    required this.childCount,
    required this.firstChild,
    required this.onTap,
  });

  final ResearchNode? active;
  final int childCount;
  final ResearchNode? firstChild;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    if (active == null || firstChild == null) {
      return _StripShell(
        icon: LucideIcons.chevronDown,
        label: l.researchNextLevel,
        question: l.researchNoNextLevel,
      );
    }
    final preview = firstChild!.preview.isNotEmpty
        ? firstChild!.preview
        : (firstChild!.isRunning ? l.researchNodeRunning : firstChild!.error);
    return _StripShell(
      icon: LucideIcons.chevronDown,
      label: l.researchNextLevel,
      question: firstChild!.question,
      trailing: l.researchChildrenCount(childCount),
      preview: preview,
      onTap: onTap,
    );
  }
}

class _StripShell extends StatelessWidget {
  const _StripShell({
    required this.icon,
    required this.label,
    this.question,
    this.trailing,
    this.preview,
    this.onTap,
  });

  final IconData icon;
  final String label;
  final String? question;
  final String? trailing;
  final String? preview;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final content = Padding(
      padding: const EdgeInsets.symmetric(
          horizontal: AppSpace.md, vertical: AppSpace.sm),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Icon(icon, size: 16, color: scheme.outline),
          ),
          const SizedBox(width: AppSpace.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  children: [
                    Text(label,
                        style: theme.textTheme.bodySmall
                            ?.copyWith(color: scheme.outline)),
                    if (question != null) ...[
                      const SizedBox(width: AppSpace.sm),
                      Expanded(
                        child: Text(
                          question!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontSize: AppType.transcript,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ],
                    if (trailing != null) ...[
                      const SizedBox(width: AppSpace.sm),
                      Text(trailing!,
                          style: theme.textTheme.bodySmall
                              ?.copyWith(color: scheme.outline)),
                    ],
                  ],
                ),
                if (preview != null && preview!.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      preview!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall
                          ?.copyWith(color: scheme.outline),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
    return Material(
      color: onTap == null ? scheme.secondaryContainer.withValues(alpha: 0.2) : scheme.surface,
      shape: RoundedRectangleBorder(
        borderRadius: AppRadius.cardBorder,
        side: BorderSide(color: scheme.outlineVariant),
      ),
      clipBehavior: Clip.antiAlias,
      child: onTap == null
          ? content
          : InkWell(onTap: onTap, child: content),
    );
  }
}

class _ResearchCard extends StatelessWidget {
  const _ResearchCard({
    required this.node,
    required this.active,
    required this.expanded,
    required this.checked,
    required this.spawning,
    required this.childCount,
    required this.followUp,
    required this.onTap,
    required this.onToggleCheck,
    required this.onStop,
    required this.onRetry,
    required this.onEnter,
    required this.onSpawn,
  });

  final ResearchNode node;
  final bool active;
  final bool expanded;
  final bool checked;
  final bool spawning;
  final int childCount;
  final TextEditingController followUp;
  final VoidCallback onTap;
  final VoidCallback onToggleCheck;
  final VoidCallback onStop;
  final VoidCallback onRetry;
  final VoidCallback onEnter;
  final ValueChanged<String> onSpawn;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final sources = node.sources;
    final domains = sources.map((s) => s.domain).toSet().length;
    final bestTier = sources.isEmpty
        ? 0
        : sources.map((s) => s.tier).reduce((a, b) => a < b ? a : b);

    final side = node.isFailed && !expanded
        ? BorderSide(color: scheme.error.withValues(alpha: 0.5))
        : expanded
            ? BorderSide(color: scheme.primary, width: 1.5)
            : active
                ? BorderSide(color: scheme.primary.withValues(alpha: 0.5))
                : BorderSide(color: scheme.outlineVariant);

    return Material(
      color: scheme.surface,
      shape: RoundedRectangleBorder(
          borderRadius: AppRadius.cardBorder, side: side),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(AppSpace.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _StatusDot(status: node.status),
                  const SizedBox(width: AppSpace.sm),
                  Expanded(
                    child: Text(
                      node.question,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontSize: AppType.transcript,
                        fontWeight: FontWeight.w500,
                        height: 1.45,
                      ),
                    ),
                  ),
                  const SizedBox(width: AppSpace.sm),
                  RowMetaTime.iso(node.updatedAt),
                ],
              ),
              if (node.isRunning) ...[
                if (node.preview.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: AppSpace.xs),
                    child: Text(
                      node.preview,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall
                          ?.copyWith(color: scheme.outline, height: 1.5),
                    ),
                  ),
                const SizedBox(height: AppSpace.sm),
                Row(
                  children: [
                    const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 1.5)),
                    const SizedBox(width: AppSpace.sm),
                    Expanded(
                      child: Text(l.researchNodeRunning,
                          style: theme.textTheme.bodySmall
                              ?.copyWith(color: scheme.outline)),
                    ),
                    OutlinedButton(
                      onPressed: onStop,
                      style: _compactButton,
                      child: Text(l.researchStop),
                    ),
                  ],
                ),
              ] else if (node.isFailed) ...[
                const SizedBox(height: AppSpace.sm),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Text(
                        node.error,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall
                            ?.copyWith(color: scheme.error, height: 1.5),
                      ),
                    ),
                    const SizedBox(width: AppSpace.sm),
                    OutlinedButton(
                      onPressed: onRetry,
                      style: _compactButton,
                      child: Text(l.researchRetry),
                    ),
                  ],
                ),
              ] else ...[
                if (expanded) ...[
                  if (sources.isNotEmpty) ...[
                    const SizedBox(height: AppSpace.sm),
                    _SourcesBlock(sources: sources),
                  ],
                  const SizedBox(height: AppSpace.sm),
                  transcriptMarkdown(
                    context,
                    node.answerMd,
                    onTapLink: (href) => openExternalUrl(href),
                  ),
                  const SizedBox(height: AppSpace.md),
                  _FollowUp(
                    options: node.options,
                    controller: followUp,
                    spawning: spawning,
                    onSpawn: onSpawn,
                  ),
                ] else if (node.preview.isNotEmpty) ...[
                  Padding(
                    padding: const EdgeInsets.only(top: AppSpace.xs),
                    child: Text(
                      node.preview,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall
                          ?.copyWith(color: scheme.outline, height: 1.5),
                    ),
                  ),
                ],
                const SizedBox(height: AppSpace.sm),
                Row(
                  children: [
                    Tooltip(
                      message: l.researchComposeCheck,
                      child: Checkbox(
                        value: checked,
                        onChanged: (_) => onToggleCheck(),
                        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        visualDensity: VisualDensity.compact,
                      ),
                    ),
                    if (!expanded && sources.isNotEmpty) ...[
                      const SizedBox(width: 2),
                      _TierDot(tier: bestTier),
                      const SizedBox(width: 4),
                      Flexible(
                        child: InkWell(
                          onTap: () => _showSources(context, sources),
                          child: Text(
                            '${l.researchSourcesCount(sources.length)} · '
                            '${l.researchDomainsCount(domains)}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(
                                color: scheme.outline,
                                fontSize: AppType.caption),
                          ),
                        ),
                      ),
                    ],
                    const Spacer(),
                    if (childCount > 0)
                      InkWell(
                        onTap: onEnter,
                        borderRadius: AppRadius.controlBorder,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 4, vertical: 4),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(l.researchChildrenCount(childCount),
                                  style: theme.textTheme.bodySmall?.copyWith(
                                      color: scheme.outline,
                                      fontSize: AppType.caption)),
                              Icon(LucideIcons.chevronRight,
                                  size: 14, color: scheme.outline),
                            ],
                          ),
                        ),
                      )
                    else
                      Icon(LucideIcons.chevronRight,
                          size: 14, color: scheme.outlineVariant),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _StatusDot extends StatelessWidget {
  const _StatusDot({required this.status});

  final ResearchNodeStatus status;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = switch (status) {
      ResearchNodeStatus.running => scheme.primary,
      ResearchNodeStatus.failed => scheme.error,
      ResearchNodeStatus.done => scheme.outline,
    };
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Container(
        width: 8,
        height: 8,
        decoration: BoxDecoration(color: color, shape: BoxShape.circle),
      ),
    );
  }
}

class _TierDot extends StatelessWidget {
  const _TierDot({required this.tier});

  final int tier;

  @override
  Widget build(BuildContext context) {
    final palette = paletteOf(context);
    final scheme = Theme.of(context).colorScheme;
    final color = tier == 1
        ? palette.success
        : tier == 2
            ? palette.warning
            : scheme.outline;
    return Container(
      width: 6,
      height: 6,
      decoration: BoxDecoration(color: color, shape: BoxShape.circle),
    );
  }
}

class _SourcesBlock extends StatelessWidget {
  const _SourcesBlock({required this.sources});

  final List<ResearchSource> sources;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(l.researchSourcesCount(sources.length),
            style: theme.textTheme.bodySmall?.copyWith(color: scheme.outline)),
        const SizedBox(height: AppSpace.xs),
        Wrap(
          spacing: AppSpace.xs,
          runSpacing: AppSpace.xs,
          children: [
            for (var i = 0; i < sources.length; i++)
              InkWell(
                onTap: () => openExternalUrl(sources[i].url),
                borderRadius: AppRadius.controlBorder,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    borderRadius: AppRadius.controlBorder,
                    border: Border.all(color: scheme.outlineVariant),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _TierDot(tier: sources[i].tier),
                      const SizedBox(width: 4),
                      Text(
                        '${i + 1}. ${sources[i].domain}',
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontSize: 11,
                          color: scheme.onSurface,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ],
    );
  }
}

class _FollowUp extends StatelessWidget {
  const _FollowUp({
    required this.options,
    required this.controller,
    required this.spawning,
    required this.onSpawn,
  });

  final List<String> options;
  final TextEditingController controller;
  final bool spawning;
  final ValueChanged<String> onSpawn;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (options.isNotEmpty) ...[
          Wrap(
            spacing: AppSpace.xs,
            runSpacing: AppSpace.xs,
            children: [
              for (final o in options)
                OutlinedButton(
                  onPressed: spawning ? null : () => onSpawn(o),
                  style: _compactButton,
                  child: Text(o),
                ),
            ],
          ),
          const SizedBox(height: AppSpace.sm),
        ],
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: controller,
                textInputAction: TextInputAction.send,
                onSubmitted: (v) {
                  if (!spawning) onSpawn(v);
                },
                decoration: InputDecoration(
                  hintText: l.researchFollowUpPlaceholder,
                  isDense: true,
                ),
              ),
            ),
            const SizedBox(width: AppSpace.xs),
            ValueListenableBuilder<TextEditingValue>(
              valueListenable: controller,
              builder: (context, value, _) => IconButton(
                tooltip: l.chatSend,
                onPressed: spawning || value.text.trim().isEmpty
                    ? null
                    : () => onSpawn(value.text),
                icon: const Icon(LucideIcons.send, size: 18),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

final _compactButton = ButtonStyle(
  visualDensity: VisualDensity.compact,
  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
  textStyle: WidgetStatePropertyAll(TextStyle(fontSize: AppType.secondary)),
);

void _showSources(BuildContext context, List<ResearchSource> sources) {
  final l = AppLocalizations.of(context)!;
  showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    builder: (sheetContext) {
      final theme = Theme.of(sheetContext);
      return SafeArea(
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.only(bottom: AppSpace.md),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(
                  AppSpace.lg, 0, AppSpace.lg, AppSpace.sm),
              child: Text(l.researchSourcesTitle,
                  style: theme.textTheme.titleSmall),
            ),
            for (var i = 0; i < sources.length; i++)
              ListTile(
                dense: true,
                leading: SizedBox(
                  width: 24,
                  height: 24,
                  child: Center(child: _TierDot(tier: sources[i].tier)),
                ),
                title: Text('${i + 1}. ${sources[i].domain}'),
                subtitle: Text(sources[i].url,
                    maxLines: 1, overflow: TextOverflow.ellipsis),
                onTap: () => openExternalUrl(sources[i].url),
              ),
          ],
        ),
      );
    },
  );
}
