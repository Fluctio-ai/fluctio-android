import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart' show PointerScrollEvent;
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../chat/markdown.dart';
import '../../l10n/app_localizations.dart';
import '../../research/research_canvas_layout.dart';
import '../../research/research_models.dart';
import '../../theme/tokens.dart';
import '../../ui/row_meta.dart';
import '../../util/open_url.dart';
import 'research_widgets.dart';

/// Native infinite research canvas (web `research-canvas.tsx`, ≥xl form):
/// answer cards laid out left→right by depth over a pannable / pinch-
/// zoomable backdrop, follow-up pills and custom-question slots in the
/// next column, and a docked detail panel for the selected node.
class ResearchCanvasView extends StatefulWidget {
  const ResearchCanvasView({
    super.key,
    required this.tree,
    required this.selectedId,
    required this.checkedIds,
    required this.spawning,
    required this.followUp,
    required this.onSelect,
    required this.onDeselect,
    required this.onToggleCheck,
    required this.onStop,
    required this.onRetry,
    required this.onSpawn,
  });

  final ResearchTree tree;
  final String? selectedId;
  final Set<String> checkedIds;
  final bool spawning;
  final TextEditingController followUp;
  final ValueChanged<ResearchNode> onSelect;
  final VoidCallback onDeselect;
  final ValueChanged<ResearchNode> onToggleCheck;
  final ValueChanged<ResearchNode> onStop;
  final ValueChanged<ResearchNode> onRetry;
  final void Function(String parentId, String question) onSpawn;

  @override
  State<ResearchCanvasView> createState() => _ResearchCanvasViewState();
}

@immutable
class _CanvasView {
  const _CanvasView({required this.offset, required this.scale});

  final Offset offset;
  final double scale;

  Matrix4 get matrix => Matrix4.identity()
    ..translateByDouble(offset.dx, offset.dy, 0, 1)
    ..scaleByDouble(scale, scale, 1, 1);

  @override
  bool operator ==(Object other) =>
      other is _CanvasView && other.offset == offset && other.scale == scale;

  @override
  int get hashCode => Object.hash(offset, scale);
}

const _minCanvasScale = 0.4;
const _maxCanvasScale = 1.6;

class _ResearchCanvasViewState extends State<ResearchCanvasView> {
  static const _initialView =
      _CanvasView(offset: Offset(24, 56), scale: 1);

  final ValueNotifier<_CanvasView> _view = ValueNotifier(_initialView);
  _CanvasView? _baseView;
  Offset? _gestureFocal;
  Size _viewport = Size.zero;
  final Map<String, TextEditingController> _drafts = {};

  @override
  void dispose() {
    _view.dispose();
    for (final c in _drafts.values) {
      c.dispose();
    }
    super.dispose();
  }

  // ---- view transform ----

  /// Same offset with zoom re-anchored at [focal] (screen coordinates).
  _CanvasView _zoomed(_CanvasView base, Offset focal, double nextScale) {
    final s2 =
        nextScale.clamp(_minCanvasScale, _maxCanvasScale).toDouble();
    final k = s2 / base.scale;
    return _CanvasView(
      offset: Offset(
        focal.dx - (focal.dx - base.offset.dx) * k,
        focal.dy - (focal.dy - base.offset.dy) * k,
      ),
      scale: s2,
    );
  }

  void _zoomAt(Offset focal, double factor) {
    final cur = _view.value;
    final next = _zoomed(cur, focal, cur.scale * factor);
    if (next != cur) _view.value = next;
  }

  void _onScaleStart(ScaleStartDetails d) {
    _baseView = _view.value;
    _gestureFocal = d.localFocalPoint;
  }

  void _onScaleUpdate(ScaleUpdateDetails d) {
    final base = _baseView;
    final f0 = _gestureFocal;
    if (base == null || f0 == null) return;
    final zoomed = _zoomed(base, f0, base.scale * d.scale);
    final pan = d.localFocalPoint - f0;
    _view.value = _CanvasView(offset: zoomed.offset + pan, scale: zoomed.scale);
  }

  void _onScaleEnd(ScaleEndDetails d) {
    _baseView = null;
    _gestureFocal = null;
  }

  // ---- drafts ----

  TextEditingController _draftFor(String parentId) =>
      _drafts.putIfAbsent(parentId, TextEditingController.new);

  void _submitDraft(String parentId) {
    final c = _draftFor(parentId);
    final q = c.text.trim();
    if (q.isEmpty || widget.spawning) return;
    c.clear();
    widget.onSpawn(parentId, q);
  }

  // ---- build ----

  Set<String>? _activeIds() {
    final selectedId = widget.selectedId;
    if (selectedId == null) return null;
    final byId = widget.tree.byId;
    final cur = byId[selectedId];
    if (cur == null) return null;
    final set = <String>{};
    ResearchNode? n = cur;
    while (n != null) {
      if (!set.add(n.id)) break;
      n = n.parentId.isEmpty ? null : byId[n.parentId];
    }
    return set;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final selected = widget.selectedId == null
        ? null
        : widget.tree.byId[widget.selectedId];

    return LayoutBuilder(builder: (context, constraints) {
      _viewport = constraints.biggest;
      final cardW = (constraints.maxWidth - 32)
          .clamp(ResearchCanvasMetrics.cardWMin, ResearchCanvasMetrics.cardW)
          .toDouble();
      final layout = computeResearchCanvasLayout(widget.tree, cardW: cardW);
      final activeIds = _activeIds();
      final cardPos = <String, Offset>{
        for (final item in layout.items)
          if (item.kind == ResearchCanvasItemKind.card)
            item.node!.id: Offset(item.x, item.y),
      };

      final world = layout.items.isEmpty
          ? const SizedBox.shrink()
          : SizedBox(
              width: layout.width,
              height: layout.height,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  Positioned(
                    left: 0,
                    top: 0,
                    width: layout.width,
                    height: layout.height,
                    child: CustomPaint(
                      painter: _EdgePainter(
                        items: layout.items,
                        cardPos: cardPos,
                        cardW: cardW,
                        activeIds: activeIds,
                        color: scheme.outline,
                      ),
                    ),
                  ),
                  for (final item in layout.items) _itemWidget(
                    context,
                    item,
                    cardW: cardW,
                    activeIds: activeIds,
                    selectedId: widget.selectedId,
                  ),
                ],
              ),
            );

      final panelW = (constraints.maxWidth * 0.42).clamp(300.0, 400.0);

      return ClipRect(
        child: Listener(
          onPointerSignal: (event) {
            if (event is PointerScrollEvent) {
              final factor =
                  event.scrollDelta.dy < 0 ? 1.12 : 1 / 1.12;
              _zoomAt(event.localPosition, factor);
            }
          },
          child: Stack(
            children: [
              if (layout.items.isEmpty)
                Center(
                  child: Text(
                    AppLocalizations.of(context)!.researchEmpty,
                    style: theme.textTheme.bodyMedium
                        ?.copyWith(color: scheme.outline),
                  ),
                )
              else
                Positioned.fill(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: widget.onDeselect,
                    onScaleStart: _onScaleStart,
                    onScaleUpdate: _onScaleUpdate,
                    onScaleEnd: _onScaleEnd,
                    child: ValueListenableBuilder<_CanvasView>(
                      valueListenable: _view,
                      child: world,
                      builder: (context, view, child) => Transform(
                        transform: view.matrix,
                        alignment: Alignment.topLeft,
                        child: child,
                      ),
                    ),
                  ),
                ),
              Positioned(
                right: (selected == null ? 0 : panelW) + AppSpace.md,
                bottom: AppSpace.md,
                child: _zoomControls(context),
              ),
              if (selected != null)
                Positioned(
                  top: 0,
                  bottom: 0,
                  right: 0,
                  width: panelW,
                  child: _nodePanel(context, selected),
                ),
            ],
          ),
        ),
      );
    });
  }

  Widget _zoomControls(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    Widget button(IconData icon, String tooltip, VoidCallback onPressed) =>
        IconButton(
          tooltip: tooltip,
          onPressed: onPressed,
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints.tightFor(width: 44, height: 44),
          icon: Icon(icon, size: 16, color: scheme.onSurface),
        );
    return Material(
      color: scheme.surface,
      shape: RoundedRectangleBorder(
        borderRadius: AppRadius.controlBorder,
        side: BorderSide(color: scheme.outlineVariant),
      ),
      clipBehavior: Clip.antiAlias,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          button(
            LucideIcons.minus,
            l.researchCanvasZoomOut,
            () => _zoomAt(_viewport.center(Offset.zero), 1 / 1.2),
          ),
          ValueListenableBuilder<_CanvasView>(
            valueListenable: _view,
            builder: (context, view, _) => SizedBox(
              width: 46,
              child: Text(
                '${(view.scale * 100).round()}%',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.outline,
                  fontFamily: codeMonoFamily,
                  fontFeatures: const [ui.FontFeature.tabularFigures()],
                ),
              ),
            ),
          ),
          button(
            LucideIcons.plus,
            l.researchCanvasZoomIn,
            () => _zoomAt(_viewport.center(Offset.zero), 1.2),
          ),
          Container(width: 1, height: 24, color: scheme.outlineVariant),
          button(
            LucideIcons.rotateCcw,
            l.researchCanvasReset,
            () => _view.value = _initialView,
          ),
        ],
      ),
    );
  }

  Widget _itemWidget(
    BuildContext context,
    ResearchCanvasItem item, {
    required double cardW,
    required Set<String>? activeIds,
    required String? selectedId,
  }) {
    switch (item.kind) {
      case ResearchCanvasItemKind.card:
        return _cardWidget(context, item, cardW, activeIds, selectedId);
      case ResearchCanvasItemKind.pill:
        return _pillWidget(context, item, cardW);
      case ResearchCanvasItemKind.input:
        return _inputWidget(context, item, cardW);
    }
  }

  Widget _cardWidget(
    BuildContext context,
    ResearchCanvasItem item,
    double cardW,
    Set<String>? activeIds,
    String? selectedId,
  ) {
    final node = item.node!;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dimmed = activeIds != null && !activeIds.contains(node.id);
    final selected = selectedId == node.id;

    return Positioned(
      key: ValueKey('canvas-card-${node.id}'),
      left: item.x,
      top: item.y - ResearchCanvasMetrics.qRowH,
      width: cardW,
      child: Opacity(
        opacity: dimmed ? 0.6 : 1,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () =>
                  selected ? widget.onDeselect() : widget.onSelect(node),
              child: SizedBox(
                height: ResearchCanvasMetrics.qRowH,
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        node.question,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall
                            ?.copyWith(color: scheme.outline),
                      ),
                    ),
                    const SizedBox(width: AppSpace.sm),
                    RowMetaTime.iso(node.updatedAt),
                  ],
                ),
              ),
            ),
            SizedBox(
              height: item.h,
              child: _cardBody(context, node, selected),
            ),
          ],
        ),
      ),
    );
  }

  Widget _cardBody(BuildContext context, ResearchNode node, bool selected) {
    final l = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final side = node.isFailed && !selected
        ? BorderSide(color: scheme.error.withValues(alpha: 0.45))
        : selected
            ? BorderSide(color: scheme.primary, width: 1.5)
            : BorderSide(color: scheme.outlineVariant);

    Widget content;
    if (node.isRunning) {
      content = Center(
        child: Row(
          children: [
            const SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(strokeWidth: 1.5)),
            const SizedBox(width: AppSpace.sm),
            Expanded(
              child: Text(
                l.researchNodeRunning,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(color: scheme.outline),
              ),
            ),
            OutlinedButton(
              onPressed: () => widget.onStop(node),
              style: researchCompactButton,
              child: Text(l.researchStop),
            ),
          ],
        ),
      );
    } else if (node.isFailed) {
      content = Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Text(
              node.error,
              maxLines: 4,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall
                  ?.copyWith(color: scheme.error, height: 1.5),
            ),
          ),
          const SizedBox(width: AppSpace.sm),
          OutlinedButton(
            onPressed: () => widget.onRetry(node),
            style: researchCompactButton,
            child: Text(l.researchRetry),
          ),
        ],
      );
    } else {
      final sources = node.sources;
      final domains = sources.map((s) => s.domain).toSet().length;
      final bestTier = sources.isEmpty
          ? 0
          : sources.map((s) => s.tier).reduce((a, b) => a < b ? a : b);
      content = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Stack(
              clipBehavior: Clip.hardEdge,
              children: [
                Positioned(
                  left: 0,
                  right: 0,
                  top: 0,
                  child: transcriptMarkdown(
                    context,
                    flattenCitations(node.answerMd),
                    onTapLink: (href) => openExternalUrl(href),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: AppSpace.sm),
          Row(
            children: [
              Transform.scale(
                scale: 0.85,
                child: Checkbox(
                  value: widget.checkedIds.contains(node.id),
                  onChanged: (_) => widget.onToggleCheck(node),
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  visualDensity: VisualDensity.compact,
                ),
              ),
              if (sources.isNotEmpty) ...[
                const SizedBox(width: 2),
                ResearchTierDot(tier: bestTier),
                const SizedBox(width: 4),
                Expanded(
                  child: InkWell(
                    onTap: () => showResearchSourcesSheet(context, sources),
                    child: Text(
                      '${l.researchSourcesCount(sources.length)} · '
                      '${l.researchDomainsCount(domains)}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.outline,
                        fontSize: AppType.caption,
                      ),
                    ),
                  ),
                ),
              ] else
                const Spacer(),
              TextButton(
                onPressed: () => widget.onSelect(node),
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: AppSpace.sm),
                  minimumSize: const Size(0, 32),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  visualDensity: VisualDensity.compact,
                  textStyle: const TextStyle(fontSize: AppType.caption),
                ),
                child: Text(l.researchDetail),
              ),
            ],
          ),
        ],
      );
    }

    return Material(
      color: scheme.surface,
      shape: RoundedRectangleBorder(borderRadius: AppRadius.cardBorder, side: side),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => selected
            ? widget.onDeselect()
            : widget.onSelect(node),
        child: Padding(
          padding: node.isDone
              ? const EdgeInsets.all(AppSpace.md)
              : const EdgeInsets.symmetric(
                  horizontal: AppSpace.md, vertical: AppSpace.sm),
          child: content,
        ),
      ),
    );
  }

  Widget _pillWidget(
      BuildContext context, ResearchCanvasItem item, double cardW) {
    final l = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Positioned(
      key: ValueKey('canvas-pill-${item.parentId}-${item.question}'),
      left: item.x,
      top: item.y,
      width: cardW,
      height: ResearchCanvasMetrics.pillH,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {},
        child: Material(
          color: scheme.surface.withValues(alpha: 0.75),
          shape: RoundedRectangleBorder(
            borderRadius: AppRadius.cardBorder,
            side: BorderSide(color: scheme.outlineVariant),
          ),
          clipBehavior: Clip.antiAlias,
          child: Row(
            children: [
              const SizedBox(width: AppSpace.md),
              Expanded(
                child: Text(
                  item.question,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontSize: AppType.secondary,
                    color: scheme.outline,
                  ),
                ),
              ),
              IconButton(
                tooltip: l.researchSpawn,
                onPressed: widget.spawning
                    ? null
                    : () => widget.onSpawn(item.parentId, item.question),
                padding: EdgeInsets.zero,
                constraints:
                    const BoxConstraints.tightFor(width: 44, height: 44),
                icon: Icon(LucideIcons.chevronsRight,
                    size: 18, color: scheme.outline),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _inputWidget(
      BuildContext context, ResearchCanvasItem item, double cardW) {
    final l = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final controller = _draftFor(item.parentId);
    return Positioned(
      key: ValueKey('canvas-input-${item.parentId}'),
      left: item.x,
      top: item.y,
      width: cardW,
      height: ResearchCanvasMetrics.pillH,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {},
        child: Material(
          color: scheme.surface.withValues(alpha: 0.75),
          shape: RoundedRectangleBorder(
            borderRadius: AppRadius.cardBorder,
            side: BorderSide(color: scheme.outlineVariant),
          ),
          clipBehavior: Clip.antiAlias,
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: controller,
                  textInputAction: TextInputAction.send,
                  style: const TextStyle(fontSize: AppType.secondary),
                  onSubmitted: (_) => _submitDraft(item.parentId),
                  decoration: InputDecoration(
                    hintText: l.researchFollowUpPlaceholder,
                    hintStyle: TextStyle(
                      fontSize: AppType.secondary,
                      color: scheme.outline,
                    ),
                    border: InputBorder.none,
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(
                        horizontal: AppSpace.md, vertical: 10),
                  ),
                ),
              ),
              ValueListenableBuilder<TextEditingValue>(
                valueListenable: controller,
                builder: (context, value, _) {
                  final hasText = value.text.trim().isNotEmpty;
                  return IconButton(
                    tooltip: l.chatSend,
                    onPressed: widget.spawning || !hasText
                        ? null
                        : () => _submitDraft(item.parentId),
                    padding: EdgeInsets.zero,
                    constraints:
                        const BoxConstraints.tightFor(width: 44, height: 44),
                    icon: Icon(
                      LucideIcons.send,
                      size: 16,
                      color: hasText ? scheme.primary : scheme.outline,
                    ),
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _nodePanel(BuildContext context, ResearchNode node) {
    final l = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {},
      child: Material(
        color: scheme.surface,
        child: Container(
          decoration: BoxDecoration(
            border: Border(
                left: BorderSide(color: scheme.outlineVariant)),
          ),
          child: SafeArea(
            top: false,
            left: false,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                      AppSpace.md, AppSpace.sm, AppSpace.xs, AppSpace.sm),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      ResearchStatusDot(status: node.status),
                      const SizedBox(width: AppSpace.sm),
                      Expanded(
                        child: Text(
                          node.question,
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                            height: 1.4,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: MaterialLocalizations.of(context)
                            .closeButtonTooltip,
                        onPressed: widget.onDeselect,
                        icon: const Icon(LucideIcons.x, size: 18),
                      ),
                    ],
                  ),
                ),
                Divider(height: 1, color: scheme.outlineVariant),
                Expanded(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(AppSpace.md),
                    child: _panelBody(context, node, l),
                  ),
                ),
                if (node.isDone)
                  Container(
                    decoration: BoxDecoration(
                      border: Border(
                          top: BorderSide(color: scheme.outlineVariant)),
                    ),
                    padding: const EdgeInsets.all(AppSpace.md),
                    child: ResearchFollowUp(
                      options: node.options,
                      controller: widget.followUp,
                      spawning: widget.spawning,
                      onSpawn: (q) => widget.onSpawn(node.id, q),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _panelBody(
      BuildContext context, ResearchNode node, AppLocalizations l) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    if (node.isRunning) {
      return Row(
        children: [
          const SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(strokeWidth: 1.5)),
          const SizedBox(width: AppSpace.sm),
          Expanded(
            child: Text(
              l.researchNodeRunning,
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.outline),
            ),
          ),
          OutlinedButton(
            onPressed: () => widget.onStop(node),
            style: researchCompactButton,
            child: Text(l.researchStop),
          ),
        ],
      );
    }
    if (node.isFailed) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            node.error,
            style: theme.textTheme.bodySmall
                ?.copyWith(color: scheme.error, height: 1.5),
          ),
          const SizedBox(height: AppSpace.sm),
          OutlinedButton(
            onPressed: () => widget.onRetry(node),
            style: researchCompactButton,
            child: Text(l.researchRetry),
          ),
        ],
      );
    }
    final sources = node.sources;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (sources.isNotEmpty) ...[
          ResearchSourcesBlock(sources: sources),
          const SizedBox(height: AppSpace.md),
        ],
        transcriptMarkdown(
          context,
          flattenCitations(node.answerMd),
          onTapLink: (href) => openExternalUrl(href),
        ),
      ],
    );
  }
}

class _EdgePainter extends CustomPainter {
  const _EdgePainter({
    required this.items,
    required this.cardPos,
    required this.cardW,
    required this.activeIds,
    required this.color,
  });

  final List<ResearchCanvasItem> items;
  final Map<String, Offset> cardPos;
  final double cardW;
  final Set<String>? activeIds;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    for (final item in items) {
      final parentId = item.kind == ResearchCanvasItemKind.card
          ? item.node!.parentId
          : item.parentId;
      final parent = cardPos[parentId];
      if (parent == null) continue;
      final x1 = parent.dx + cardW;
      final y1 = parent.dy + ResearchCanvasMetrics.edgeDy;
      final x2 = item.x;
      final y2 = item.kind == ResearchCanvasItemKind.card
          ? item.y + ResearchCanvasMetrics.edgeDy
          : item.y + ResearchCanvasMetrics.pillH / 2;
      final off = math.max(28.0, (x2 - x1) / 2);
      final dimmed = activeIds != null &&
          item.kind == ResearchCanvasItemKind.card &&
          !activeIds!.contains(item.node!.id);
      paint.color = color.withValues(alpha: dimmed ? 0.15 : 0.30);
      final path = Path()
        ..moveTo(x1, y1)
        ..cubicTo(x1 + off, y1, x2 - off, y2, x2, y2);
      canvas.drawPath(path, paint);
    }
  }

  @override
  bool shouldRepaint(_EdgePainter oldDelegate) =>
      oldDelegate.items != items ||
      oldDelegate.cardPos != cardPos ||
      oldDelegate.cardW != cardW ||
      oldDelegate.activeIds != activeIds ||
      oldDelegate.color != color;
}
