import 'dart:math' as math;

import 'research_models.dart';

/// Canvas layout constants, mirrored from the web research canvas
/// (`web/src/components/research-canvas.tsx`): cards grow left→right by
/// depth, children top-align with the parent card's top edge, and the
/// question row above each card is reserved in the column cursor.
abstract final class ResearchCanvasMetrics {
  static const double cardW = 380;
  static const double cardWMin = 220;
  static const double colGap = 72;
  static const double rowGap = 16;
  static const double qRowH = 28;
  static const double edgeDy = 27;
  static const double pillH = 44;
}

enum ResearchCanvasItemKind { card, pill, input }

/// One positioned canvas item: an answer card, an unexpanded follow-up
/// pill, or the permanent custom-question input slot under a done card.
class ResearchCanvasItem {
  const ResearchCanvasItem({
    required this.kind,
    required this.parentId,
    required this.question,
    required this.x,
    required this.y,
    required this.h,
    this.node,
  });

  final ResearchCanvasItemKind kind;

  /// Parent card id; for cards this is the node's own parentId ('' root).
  final String parentId;
  final String question;
  final double x;
  final double y;
  final double h;

  /// Present for cards only.
  final ResearchNode? node;
}

class ResearchCanvasLayout {
  const ResearchCanvasLayout({
    required this.items,
    required this.width,
    required this.height,
    required this.cardW,
  });

  final List<ResearchCanvasItem> items;
  final double width;
  final double height;
  final double cardW;
}

/// Web parity: rough char-based height estimate so the pure layout pass
/// can position the next row before the card renders. Rendered cards are
/// fixed to this height and clip their content.
double estimateResearchCardHeight(ResearchNode node, double cardW) {
  if (node.isRunning) return 56;
  final charsPerLine =
      math.max(16, ((cardW - 32) / 10).floor()).toDouble();
  if (node.isFailed) {
    final lines = math.max(1, (node.error.length / charsPerLine).ceil());
    return 32 + math.min(4, lines) * 20.0;
  }
  final lines = math.max(2, (node.answerMd.length / charsPerLine).ceil());
  return math.min(600.0, math.max(140.0, 32 + lines * 21.0 + 36));
}

/// Deterministic tree layout (web `layoutTree` parity). Nodes are grouped
/// by parent; orphans (missing parent) become roots, and any node left
/// unreached by BFS (a cycle) falls back to a trailing column.
ResearchCanvasLayout computeResearchCanvasLayout(
  ResearchTree tree, {
  double cardW = ResearchCanvasMetrics.cardW,
}) {
  final nodes = tree.nodes;
  final byId = {for (final n in nodes) n.id: n};
  final childrenOf = <String, List<ResearchNode>>{};
  final roots = <ResearchNode>[];
  for (final n in nodes) {
    if (n.parentId.isNotEmpty && byId.containsKey(n.parentId)) {
      childrenOf.putIfAbsent(n.parentId, () => []).add(n);
    } else {
      roots.add(n);
    }
  }

  // Depth via BFS from the roots, preserving node order.
  final depth = <String, int>{};
  final order = <ResearchNode>[];
  final queue = <ResearchNode>[...roots];
  for (final r in roots) {
    depth[r.id] = 0;
  }
  var head = 0;
  while (head < queue.length) {
    final n = queue[head++];
    order.add(n);
    for (final c in childrenOf[n.id] ?? const <ResearchNode>[]) {
      if (!depth.containsKey(c.id)) {
        depth[c.id] = (depth[n.id] ?? 0) + 1;
        queue.add(c);
      }
    }
  }
  var maxDepth = 0;
  for (final d in depth.values) {
    maxDepth = math.max(maxDepth, d);
  }
  final fallbackD = maxDepth + 1;
  for (final n in nodes) {
    if (!depth.containsKey(n.id)) {
      depth[n.id] = fallbackD;
      order.add(n);
    }
  }

  final colCursor = <int, double>{};
  final topOf = <String, double>{};
  final placed = <String>{};
  final out = <ResearchCanvasItem>[];
  double colX(int d) => d * (cardW + ResearchCanvasMetrics.colGap);

  void placeCard(ResearchNode n, double parentTop) {
    if (placed.contains(n.id)) return;
    placed.add(n.id);
    final d = depth[n.id] ?? fallbackD;
    final h = estimateResearchCardHeight(n, cardW);
    // Top-align with the parent card; the column cursor only pushes down.
    final y = math.max(colCursor[d] ?? 0.0, parentTop);
    colCursor[d] =
        y + ResearchCanvasMetrics.qRowH + h + ResearchCanvasMetrics.rowGap;
    topOf[n.id] = y;
    out.add(ResearchCanvasItem(
      kind: ResearchCanvasItemKind.card,
      node: n,
      parentId: n.parentId,
      question: n.question,
      x: colX(d),
      y: y,
      h: h,
    ));
  }

  for (final n in order) {
    if (!placed.contains(n.id)) placeCard(n, 0);
    final d = depth[n.id] ?? fallbackD;
    final myTop = topOf[n.id] ?? 0.0;
    final kids = childrenOf[n.id] ?? const <ResearchNode>[];
    for (final c in kids) {
      placeCard(c, myTop);
    }
    if (n.isDone) {
      final childQuestions = {for (final c in kids) c.question};
      for (final o in n.options) {
        if (o.isEmpty || childQuestions.contains(o)) continue;
        final y = math.max(colCursor[d + 1] ?? 0.0, myTop);
        colCursor[d + 1] = y +
            ResearchCanvasMetrics.qRowH +
            ResearchCanvasMetrics.pillH +
            ResearchCanvasMetrics.rowGap;
        out.add(ResearchCanvasItem(
          kind: ResearchCanvasItemKind.pill,
          parentId: n.id,
          question: o,
          x: colX(d + 1),
          y: y,
          h: ResearchCanvasMetrics.pillH,
        ));
      }
      final iy = math.max(colCursor[d + 1] ?? 0.0, myTop);
      colCursor[d + 1] = iy +
          ResearchCanvasMetrics.qRowH +
          ResearchCanvasMetrics.pillH +
          ResearchCanvasMetrics.rowGap;
      out.add(ResearchCanvasItem(
        kind: ResearchCanvasItemKind.input,
        parentId: n.id,
        question: '',
        x: colX(d + 1),
        y: iy,
        h: ResearchCanvasMetrics.pillH,
      ));
    }
  }

  var width = 0.0;
  var height = 0.0;
  for (final p in out) {
    width = math.max(width, p.x + cardW);
    height = math.max(height, p.y + p.h);
  }
  return ResearchCanvasLayout(
    items: out,
    width: width,
    height: height,
    cardW: cardW,
  );
}
