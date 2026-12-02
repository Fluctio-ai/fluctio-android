import 'dart:convert';

/// One research entry (`GET /api/agents/{id}/research`), mirroring
/// store.Research in handlers_research.go.
class ResearchSummary {
  const ResearchSummary({
    required this.id,
    required this.agentId,
    required this.title,
    required this.question,
    required this.nodeCount,
    required this.createdAt,
    required this.updatedAt,
  });

  final String id;
  final String agentId;
  final String title;
  final String question;
  final int nodeCount;

  /// ISO strings — RowMetaTime.iso parses them at render time.
  final String createdAt;
  final String updatedAt;

  factory ResearchSummary.fromJson(Map<String, dynamic> j) => ResearchSummary(
        id: j['id']?.toString() ?? '',
        agentId: j['agent_id']?.toString() ?? '',
        title: j['title']?.toString() ?? '',
        question: j['question']?.toString() ?? '',
        nodeCount: switch (j['node_count']) {
          final int v => v,
          final num v => v.toInt(),
          _ => 0,
        },
        createdAt: j['created_at']?.toString() ?? '',
        updatedAt: j['updated_at']?.toString() ?? '',
      );
}

enum ResearchNodeStatus { running, done, failed }

/// One gated citation (sources_json element: url/domain/tier/independent).
class ResearchSource {
  const ResearchSource({
    required this.url,
    required this.domain,
    required this.tier,
    required this.independent,
  });

  final String url;
  final String domain;
  final int tier;
  final bool independent;

  factory ResearchSource.fromJson(Map<String, dynamic> j) => ResearchSource(
        url: j['url']?.toString() ?? '',
        domain: j['domain']?.toString() ?? '',
        tier: switch (j['tier']) {
          final int v => v,
          final num v => v.toInt(),
          _ => 0,
        },
        independent: j['independent'] == true,
      );
}

/// One Q&A vertex (`ResearchNode` in handlers_research.go). `summary` is
/// the model-written 1–2 sentence bottom line; older rows / servers may
/// omit it, so [preview] falls back to a flattened answer excerpt.
class ResearchNode {
  const ResearchNode({
    required this.id,
    required this.researchId,
    required this.agentId,
    required this.parentId,
    required this.question,
    required this.answerMd,
    required this.summary,
    required this.optionsJson,
    required this.sourcesJson,
    required this.status,
    required this.error,
    required this.createdAt,
    required this.updatedAt,
  });

  final String id;
  final String researchId;
  final String agentId;

  /// '' = root.
  final String parentId;
  final String question;
  final String answerMd;
  final String summary;
  final String optionsJson;
  final String sourcesJson;
  final ResearchNodeStatus status;
  final String error;
  final String createdAt;
  final String updatedAt;

  bool get isRunning => status == ResearchNodeStatus.running;
  bool get isDone => status == ResearchNodeStatus.done;
  bool get isFailed => status == ResearchNodeStatus.failed;

  /// Collapsed-card text: the model's summary, else a plain-text answer
  /// excerpt (same precedence as the web outline).
  String get preview =>
      summary.trim().isNotEmpty ? summary.trim() : (isDone ? answerPreview(answerMd) : '');

  List<String> get options => _decodeStringList(optionsJson);

  List<ResearchSource> get sources {
    final raw = sourcesJson.trim();
    if (raw.isEmpty) return const [];
    try {
      var v = jsonDecode(raw);
      // Defensive: tolerate a double-encoded JSON string.
      if (v is String) v = jsonDecode(v);
      if (v is! List) return const [];
      return [
        for (final e in v)
          if (e is Map) ResearchSource.fromJson(Map<String, dynamic>.from(e)),
      ];
    } catch (_) {
      return const [];
    }
  }

  factory ResearchNode.fromJson(Map<String, dynamic> j) {
    final status = switch (j['status']?.toString()) {
      'running' => ResearchNodeStatus.running,
      'failed' => ResearchNodeStatus.failed,
      _ => ResearchNodeStatus.done,
    };
    return ResearchNode(
      id: j['id']?.toString() ?? '',
      researchId: j['research_id']?.toString() ?? '',
      agentId: j['agent_id']?.toString() ?? '',
      parentId: j['parent_id']?.toString() ?? '',
      question: j['question']?.toString() ?? '',
      answerMd: j['answer_md']?.toString() ?? '',
      summary: j['summary']?.toString() ?? '',
      optionsJson: j['options_json']?.toString() ?? '',
      sourcesJson: j['sources_json']?.toString() ?? '',
      status: status,
      error: j['error']?.toString() ?? '',
      createdAt: j['created_at']?.toString() ?? '',
      updatedAt: j['updated_at']?.toString() ?? '',
    );
  }
}

/// Research header + every node; the outline builds the tree client-side.
class ResearchTree {
  const ResearchTree({required this.research, required this.nodes});

  final ResearchSummary research;
  final List<ResearchNode> nodes;

  Map<String, ResearchNode> get byId => {for (final n in nodes) n.id: n};

  List<ResearchNode> childrenOf(String? parentId) {
    final id = parentId ?? '';
    return [for (final n in nodes) if (n.parentId == id) n];
  }

  bool get anyRunning => nodes.any((n) => n.isRunning);

  factory ResearchTree.fromJson(Map<String, dynamic> j) => ResearchTree(
        research: ResearchSummary.fromJson(
            j['research'] is Map ? Map<String, dynamic>.from(j['research'] as Map) : const {}),
        nodes: [
          for (final n in (j['nodes'] is List ? j['nodes'] as List : const []))
            if (n is Map) ResearchNode.fromJson(Map<String, dynamic>.from(n)),
        ],
      );
}

/// `[n](url)` citations become plain `[n]` — the web pipeline strips the
/// links (no click-through, eyeball matching against the source chips).
String flattenCitations(String md) => md.replaceAllMapped(
    RegExp(r'\[(\d+)\]\([^)]*\)'), (m) => '[${m[1]}]');

/// One plain-text line for collapsed rows: strip code fences, images,
/// links, citation markers, headings, quotes, list markers and emphasis.
String answerPreview(String md) => md
    .replaceAll(RegExp(r'```[\s\S]*?```'), ' ')
    .replaceAll(RegExp(r'!\[[^\]]*\]\([^)]*\)'), '')
    .replaceAllMapped(RegExp(r'\[([^\]]*)\]\([^)]*\)'), (m) => m[1] ?? '')
    .replaceAll(RegExp(r'\[\d+\]'), '')
    .replaceAll(RegExp(r'^#{1,6}\s+', multiLine: true), '')
    .replaceAll(RegExp(r'^\s*>\s?', multiLine: true), '')
    .replaceAll(RegExp(r'^\s*[-*+]\s+', multiLine: true), '')
    .replaceAll(RegExp(r'[*_~`]+'), '')
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();

List<String> _decodeStringList(String raw) {
  final s = raw.trim();
  if (s.isEmpty) return const [];
  try {
    var v = jsonDecode(s);
    if (v is String) v = jsonDecode(v);
    if (v is! List) return const [];
    return [for (final e in v) if (e != null) e.toString()];
  } catch (_) {
    return const [];
  }
}
