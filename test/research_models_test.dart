import 'package:flutter_test/flutter_test.dart';

import 'package:fluctio_android/research/research_models.dart';

ResearchNode _node(Map<String, Object?> overrides) => ResearchNode.fromJson({
      'id': 'rn_1',
      'research_id': 'res_1',
      'agent_id': 'agt_1',
      'parent_id': '',
      'question': 'Why?',
      'answer_md': '## Head\n\nSee [1](https://a.com/x) and **bold**.',
      'summary': 'Bottom line.',
      'options_json': '["next a","next b"]',
      'sources_json':
          '[{"url":"https://a.com/x","domain":"a.com","tier":1,"independent":true}]',
      'status': 'done',
      'error': '',
      'created_at': '2026-12-02T07:00:00Z',
      'updated_at': '2026-12-02T07:05:00Z',
      ...overrides,
    });

void main() {
  test('node parses summary/options/sources and prefers the summary preview', () {
    final n = _node({});
    expect(n.question, 'Why?');
    expect(n.isDone, isTrue);
    expect(n.preview, 'Bottom line.');
    expect(n.options, ['next a', 'next b']);
    expect(n.sources, hasLength(1));
    expect(n.sources.single.domain, 'a.com');
    expect(n.sources.single.tier, 1);
    expect(n.sources.single.independent, isTrue);
  });

  test('older rows without a summary fall back to the flattened answer', () {
    final n = _node({'summary': '', 'answer_md': '## Head\n\n[link](https://x) and **bold**.'});
    expect(n.preview, 'Head link and bold.');
  });

  test('malformed options/sources JSON degrades to empty lists', () {
    final n = _node({'options_json': 'not json', 'sources_json': '{"x":1}'});
    expect(n.options, isEmpty);
    expect(n.sources, isEmpty);
  });

  test('citations flatten to plain [n] markers', () {
    expect(flattenCitations('a [1](https://x) b [22](https://y)'),
        'a [1] b [22]');
    expect(flattenCitations('bare [3] stays'), 'bare [3] stays');
  });

  test('tree nests by parent_id and reports running nodes', () {
    final tree = ResearchTree(
      research: ResearchSummary.fromJson({
        'id': 'res_1',
        'agent_id': 'agt_1',
        'title': 'T',
        'question': 'Q?',
        'node_count': 2,
        'created_at': '2026-12-02T07:00:00Z',
        'updated_at': '2026-12-02T07:05:00Z',
      }),
      nodes: [
        _node({}),
        _node({'id': 'rn_2', 'parent_id': 'rn_1', 'status': 'running', 'summary': ''}),
      ],
    );
    expect(tree.childrenOf(null).map((n) => n.id), ['rn_1']);
    expect(tree.childrenOf('rn_1').map((n) => n.id), ['rn_2']);
    expect(tree.anyRunning, isTrue);
    expect(tree.byId['rn_2']!.isRunning, isTrue);
  });
}
