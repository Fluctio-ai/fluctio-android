import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:fluctio_android/chat/chat_controller.dart';
import 'package:fluctio_android/chat/models.dart';
import 'package:fluctio_android/l10n/app_localizations.dart';
import 'package:fluctio_android/pages/research/research_detail_page.dart';
import 'package:fluctio_android/research/research_models.dart';
import 'package:fluctio_android/research/research_repo.dart';
import 'package:fluctio_android/theme/app_theme.dart';

class _OneAgent extends AgentsController {
  @override
  AgentsState build() => const AgentsState(
        agents: [AgentInfo(id: 'agt', name: 'Agent')],
        selectedId: 'agt',
        loaded: true,
      );
}

ResearchNode _node({
  required String id,
  required String parent,
  required String question,
  String summary = '',
  String answer = '',
  List<String> options = const [],
  String sources = '',
}) =>
    ResearchNode.fromJson({
      'id': id,
      'research_id': 'res_1',
      'agent_id': 'agt',
      'parent_id': parent,
      'question': question,
      'answer_md': answer,
      'summary': summary,
      'options_json': options.isEmpty ? '' : '["${options.join('","')}"]',
      'sources_json': sources,
      'status': 'done',
      'error': '',
      'created_at': '2026-12-02T07:00:00Z',
      'updated_at': '2026-12-02T07:05:00Z',
    });

final _tree = ResearchTree(
  research: ResearchSummary.fromJson({
    'id': 'res_1',
    'agent_id': 'agt',
    'title': 'Research title',
    'question': 'Root question?',
    'node_count': 4,
    'created_at': '2026-12-02T07:00:00Z',
    'updated_at': '2026-12-02T07:05:00Z',
  }),
  nodes: [
    _node(id: 'n0', parent: '', question: 'Root question?', summary: 'Root summary'),
    _node(
      id: 'n1',
      parent: 'n0',
      question: 'Child A question?',
      summary: 'A summary',
      answer: 'A full answer [1](https://a.com).',
      options: ['A follow-up?'],
      sources:
          '[{"url":"https://a.com/x","domain":"a.com","tier":1,"independent":true}]',
    ),
    _node(id: 'n2', parent: 'n0', question: 'Child B question?', summary: 'B summary'),
    _node(id: 'n3', parent: 'n1', question: 'A1 question?', summary: 'A1 summary'),
  ],
);

class _FakeRepo extends ResearchRepo {
  _FakeRepo() : super(Dio());

  @override
  Future<ResearchTree> tree(String agentId, String rid) async => _tree;

  @override
  Future<List<ResearchSummary>> list(String agentId) async => [_tree.research];

  @override
  Future<ResearchSummary> create(String agentId, String question) async =>
      _tree.research;

  @override
  Future<void> delete(String agentId, String rid) async {}

  @override
  Future<String> createNode(
          String agentId, String rid, String parentId, String question) async =>
      'n_new';

  @override
  Future<void> stop(String agentId, String rid, String nodeId) async {}

  @override
  Future<void> retry(String agentId, String rid, String nodeId) async {}

  @override
  Future<String> compose(
          String agentId, String rid, List<String> nodeIds, String instruction) async =>
      'done';
}

void main() {
  testWidgets('outline shows the focused level, expands a card, enters children',
      (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.6;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(ProviderScope(
      overrides: [
        agentsProvider.overrideWith(_OneAgent.new),
        researchRepoProvider.overrideWithValue(_FakeRepo()),
      ],
      child: MaterialApp(
        theme: AppTheme.light(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const ResearchDetailPage(rid: 'res_1'),
      ),
    ));
    await tester.pumpAndSettle();

    // Single root → the initial level is its children; the root is the
    // tappable strip above.
    expect(find.text('Research title'), findsOneWidget);
    expect(find.text('Root question?'), findsOneWidget);
    expect(find.text('Child A question?'), findsOneWidget);
    expect(find.text('Child B question?'), findsOneWidget);
    expect(find.text('A summary'), findsOneWidget);
    expect(find.text('A1 question?'), findsOneWidget); // next-level strip

    // Expand a done card: full answer + options + follow-up form.
    await tester.tap(find.text('Child A question?'));
    await tester.pumpAndSettle();
    expect(find.textContaining('A full answer', findRichText: true), findsOneWidget);
    expect(find.text('A follow-up?'), findsOneWidget);
    expect(find.text('Ask a follow-up on this node…'), findsOneWidget);

    // Select for compose → the app-bar action appears.
    await tester.tap(find.byType(Checkbox).first);
    await tester.pumpAndSettle();
    expect(find.byIcon(LucideIcons.notebookPen), findsOneWidget);

    // Enter the active card's children via the bottom strip.
    await tester.tap(find.text('A1 question?'));
    await tester.pumpAndSettle();
    expect(find.text('A1 summary'), findsOneWidget);
  });

  testWidgets('tablet landscape uses the canvas and opens the detail panel',
      (tester) async {
    tester.view.physicalSize = const Size(2560, 1600);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(ProviderScope(
      overrides: [
        agentsProvider.overrideWith(_OneAgent.new),
        researchRepoProvider.overrideWithValue(_FakeRepo()),
      ],
      child: MaterialApp(
        theme: AppTheme.light(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const ResearchDetailPage(rid: 'res_1'),
      ),
    ));
    await tester.pumpAndSettle();

    // Canvas form: every node is laid out on the canvas, zoom controls
    // are visible, and the outline's next-level strip is gone.
    expect(find.text('Research title'), findsWidgets);
    expect(find.byTooltip('Zoom in'), findsOneWidget);
    expect(find.text('100%'), findsOneWidget);
    expect(find.text('Child B question?'), findsOneWidget);
    expect(find.text('A1 question?'), findsOneWidget);
    expect(find.text('Next level'), findsNothing);

    // Selecting a card opens the docked detail panel with the full answer
    // and follow-up form.
    final details = find.descendant(
      of: find.byKey(const ValueKey('canvas-card-n1')),
      matching: find.text('Details'),
    );
    await tester.tap(details);
    await tester.pumpAndSettle();
    expect(find.text('1 source'), findsOneWidget);
    expect(find.byIcon(LucideIcons.x), findsOneWidget);
    expect(find.text('A follow-up?'), findsNWidgets(2));

    // Close the panel, then switch to the outline fallback.
    await tester.tap(find.byIcon(LucideIcons.x));
    await tester.pumpAndSettle();
    expect(find.byIcon(LucideIcons.x), findsNothing);
    expect(find.text('1 source'), findsNothing);

    await tester.tap(find.byIcon(LucideIcons.listTree));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Zoom in'), findsNothing);
    expect(find.text('Child A question?'), findsOneWidget);
  });
}
