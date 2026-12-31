import 'package:flutter_test/flutter_test.dart';

import 'package:fluctio_android/research/research_canvas_layout.dart';
import 'package:fluctio_android/research/research_models.dart';

ResearchNode _node({
  required String id,
  String parent = '',
  String question = 'Q',
  String answer = '',
  String status = 'done',
  List<String> options = const [],
}) =>
    ResearchNode.fromJson({
      'id': id,
      'research_id': 'res_1',
      'agent_id': 'agt',
      'parent_id': parent,
      'question': question,
      'answer_md': answer,
      'summary': '',
      'options_json': options.isEmpty ? '' : '["${options.join('","')}"]',
      'sources_json': '',
      'status': status,
      'error': '',
      'created_at': '2026-12-02T07:00:00Z',
      'updated_at': '2026-12-02T07:05:00Z',
    });

ResearchTree _tree(List<ResearchNode> nodes) => ResearchTree(
      research: ResearchSummary.fromJson({
        'id': 'res_1',
        'agent_id': 'agt',
        'title': 'T',
        'question': 'Root?',
        'node_count': nodes.length,
        'created_at': '2026-12-02T07:00:00Z',
        'updated_at': '2026-12-02T07:05:00Z',
      }),
      nodes: nodes,
    );

ResearchCanvasItem _cardOf(ResearchCanvasLayout layout, String id) =>
    layout.items
        .where((i) =>
            i.kind == ResearchCanvasItemKind.card && i.node!.id == id)
        .single;

void main() {
  test('lays cards out by depth, top-aligned with the parent', () {
    final layout = computeResearchCanvasLayout(_tree([
      _node(id: 'root', question: 'Root?'),
      _node(id: 'a', parent: 'root', question: 'A?'),
      _node(id: 'b', parent: 'root', question: 'B?'),
      _node(id: 'a1', parent: 'a', question: 'A1?'),
    ]), cardW: 380);

    final root = _cardOf(layout, 'root');
    final a = _cardOf(layout, 'a');
    final b = _cardOf(layout, 'b');
    final a1 = _cardOf(layout, 'a1');

    expect(root.x, 0);
    expect(a.x, 380 + ResearchCanvasMetrics.colGap);
    expect(b.x, a.x);
    expect(a1.x, 2 * (380 + ResearchCanvasMetrics.colGap));

    // Children top-align with the parent card; siblings never overlap.
    expect(a.y, root.y);
    expect(b.y, greaterThan(a.y + a.h));
    expect(a1.y, a.y);

    // Every done node gets a permanent input slot in the next column.
    final inputs = layout.items
        .where((i) => i.kind == ResearchCanvasItemKind.input)
        .map((i) => i.parentId)
        .toSet();
    expect(inputs, {'root', 'a', 'b', 'a1'});
  });

  test('renders unexpanded follow-ups as pills after real children', () {
    final layout = computeResearchCanvasLayout(_tree([
      _node(id: 'root', question: 'Root?', options: ['A?', 'New angle?']),
      _node(id: 'a', parent: 'root', question: 'A?'),
    ]), cardW: 380);

    final pills =
        layout.items.where((i) => i.kind == ResearchCanvasItemKind.pill);
    // 'A?' already has a child, so only 'New angle?' becomes a pill.
    expect(pills.map((p) => p.question), ['New angle?']);
    final a = _cardOf(layout, 'a');
    final pill = pills.single;
    expect(pill.x, a.x);
    expect(pill.y, greaterThan(a.y + a.h));
  });

  test('orphans and unreached cycles fall back safely', () {
    final layout = computeResearchCanvasLayout(_tree([
      _node(id: 'root', question: 'Root?'),
      _node(id: 'orphan', parent: 'missing', question: 'Orphan?'),
      _node(id: 'c1', parent: 'c2', question: 'C1?'),
      _node(id: 'c2', parent: 'c1', question: 'C2?'),
    ]), cardW: 380);

    expect(_cardOf(layout, 'orphan').x, 0);
    // Cycle nodes land in the trailing fallback column.
    expect(_cardOf(layout, 'c1').x, greaterThan(0));
    expect(_cardOf(layout, 'c2').x, greaterThan(0));
  });
}
