import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/api_client.dart';
import 'research_models.dart';

/// Gateway client for the research module (docs/api/API.md §8).
/// Server 4xx bodies carry `{ok:false,error}`; [ApiException] surfaces
/// that text to the UI instead of the generic network message.
final researchRepoProvider =
    Provider<ResearchRepo>((ref) => ResearchRepo(ref.watch(apiClientProvider)));

final researchesProvider =
    FutureProvider.autoDispose.family<List<ResearchSummary>, String>((ref, agentId) {
  return ref.watch(researchRepoProvider).list(agentId);
});

/// Key: (agentId, researchId). Auto-dispose; the detail page watches it.
final researchTreeProvider =
    FutureProvider.autoDispose.family<ResearchTree, (String, String)>((ref, key) {
  return ref.watch(researchRepoProvider).tree(key.$1, key.$2);
});

class ResearchRepo {
  ResearchRepo(this._dio);

  final Dio _dio;

  String _base(String agentId) => '/api/agents/$agentId/research';

  Future<List<ResearchSummary>> list(String agentId) => _guard(() async {
        final data = _ok(await _dio.get(_base(agentId)));
        final rows = data['researches'];
        return [
          for (final r in rows is List ? rows : const [])
            if (r is Map) ResearchSummary.fromJson(Map<String, dynamic>.from(r)),
        ];
      });

  Future<ResearchSummary> create(String agentId, String question) => _guard(() async {
        final data = _ok(await _dio.post(_base(agentId), data: {'question': question}));
        final r = data['research'];
        if (r is! Map) throw const ApiException('research missing in response');
        return ResearchSummary.fromJson(Map<String, dynamic>.from(r));
      });

  Future<ResearchTree> tree(String agentId, String rid) => _guard(() async {
        final data = _ok(await _dio.get('${_base(agentId)}/$rid'));
        return ResearchTree.fromJson(data);
      });

  Future<void> delete(String agentId, String rid) => _guard(() async {
        _ok(await _dio.delete('${_base(agentId)}/$rid'));
      });

  /// Returns the new node id (the turn runs async server-side).
  Future<String> createNode(
    String agentId,
    String rid,
    String parentId,
    String question,
  ) =>
      _guard(() async {
        final data = _ok(await _dio.post('${_base(agentId)}/$rid/nodes',
            data: {'parentId': parentId, 'question': question}));
        return data['nodeId']?.toString() ?? '';
      });

  Future<void> stop(String agentId, String rid, String nodeId) => _guard(() async {
        _ok(await _dio.post('${_base(agentId)}/$rid/nodes/$nodeId/stop'));
      });

  Future<void> retry(String agentId, String rid, String nodeId) => _guard(() async {
        _ok(await _dio.post('${_base(agentId)}/$rid/nodes/$nodeId/retry'));
      });

  /// Synchronous organize-and-save turn (server cap 10min) — the default
  /// 30s receive timeout would kill it mid-write. Returns the model's
  /// report text.
  Future<String> compose(
    String agentId,
    String rid,
    List<String> nodeIds,
    String instruction,
  ) =>
      _guard(() async {
        final data = _ok(await _dio.post(
          '${_base(agentId)}/$rid/compose',
          data: {'nodeIds': nodeIds, 'instruction': instruction},
          options: Options(receiveTimeout: const Duration(minutes: 11)),
        ));
        return data['summary']?.toString() ?? '';
      });

  Future<T> _guard<T>(Future<T> Function() run) async {
    try {
      return await run();
    } on DioException catch (e) {
      final body = e.response?.data;
      final msg = body is Map ? body['error']?.toString() : null;
      if (msg != null && msg.isNotEmpty) throw ApiException(msg);
      rethrow;
    }
  }

  Map<String, dynamic> _ok(Response<dynamic> res) {
    final body = res.data;
    if (body is! Map) throw const ApiException('unexpected response');
    final map = Map<String, dynamic>.from(body);
    if (map['ok'] == false) {
      throw ApiException(map['error']?.toString() ?? 'request failed');
    }
    return map;
  }
}
