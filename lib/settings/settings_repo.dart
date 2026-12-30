import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/api_client.dart';

/// Settings surface repo (ticket 08/09): agent admin subresources + the
/// system-level blob endpoints. Shapes that are free-form render through
/// the generic JSON form; list endpoints unwrap their known envelope key
/// (falling back to a bare list).
class SettingsRepo {
  SettingsRepo(this._dio);
  final Dio _dio;

  Future<Map<String, dynamic>> agent(String id) async {
    final res = await _dio.get('/api/agents/$id');
    return res.data is Map
        ? Map<String, dynamic>.from((res.data as Map)['agent'] as Map? ?? {})
        : {};
  }

  Future<Map<String, dynamic>> agentConfig(String id) async =>
      parseObject((await _dio.get('/api/agents/$id/config')).data, (m) => m) ?? {};

  /// Field-level patch; only non-null keys are sent.
  Future<void> updateAgent(String id, Map<String, dynamic> patch) =>
      _dio.put('/api/agents/$id', data: patch);

  Future<List<String>> builtinModels() async {
    final data = (await _dio.get('/api/models/builtin')).data;
    if (data is List) return data.whereType<String>().toList();
    // The endpoint answers an object keyed by model id —
    // {modelId: {contextWindow, maxTokens}} (handlers.go:709), not a list.
    if (data is Map) {
      if (data['models'] is List) {
        return (data['models'] as List).whereType<String>().toList();
      }
      return data.keys.whereType<String>().toList();
    }
    return [];
  }

  // ---- scoped blobs (vectorization / privacy / recall-tuning / usage) ----

  Future<Map<String, dynamic>> scopedGet(String path) async =>
      parseObject((await _dio.get(path)).data, (m) => m) ?? {};

  Future<void> scopedPut(String path, Map<String, dynamic> blob) =>
      _dio.put(path, data: blob);

  /// User-level config blobs save via POST (e.g. /api/config).
  Future<void> postBlob(String path, Map<String, dynamic> blob) =>
      _dio.post(path, data: blob);

  // ---- skills ----

  Future<List<Map<String, dynamic>>> skills(String agentId) async => parseRows(
      (await _dio.get('/api/agents/$agentId/skills')).data,
      key: 'skills',
      fromJson: (m) => m);

  Future<void> deleteSkill(String agentId, String name) =>
      _dio.delete('/api/agents/$agentId/skills/${Uri.encodeComponent(name)}');

  Future<void> reloadSkills(String agentId) =>
      _dio.post('/api/agents/$agentId/skills/reload');

  // ---- plugins overlay ----

  Future<List<Map<String, dynamic>>> pluginRegistry() async => parseRows(
      (await _dio.get('/api/plugins')).data,
      key: 'plugins',
      fromJson: (m) => m);

  // ---- providers (模型服务) ----

  /// 显式作用域行 — agent 层传 `('agent', agentId)`（读需拥有该 agent），
  /// system 层传 `('system')`（读开放），见 authorizeScope
  /// (handlers_scoped.go:41)。不要用无参调用：后端按调用者角色回退
  /// 作用域（handlers_scoped.go:144），永远不含 agent 层行。
  Future<List<Map<String, dynamic>>> providersInScope(String scope,
          [String scopeId = '']) async => parseRows(
      (await _dio.get('/api/providers',
              queryParameters: {'scope': scope, 'scopeId': scopeId}))
          .data,
      key: 'providers',
      fromJson: (m) => m);

  /// agent 模型切换器的解析视图：并行拉 system + agent 两层并按 name
  /// 内层整行遮蔽 —— 与后端运行时解析链一致（scope.go:85），下拉里
  /// 每一项都真实可解析。user 层已退役（scope.go:22），不拉。
  Future<List<Map<String, dynamic>>> providersForAgent(String agentId) async {
    final (systemRows, agentRows) = await (
      providersInScope('system'),
      providersInScope('agent', agentId),
    ).wait;
    return mergeScopedProviders(system: systemRows, agent: agentRows);
  }

  Future<void> saveProvider({String? id, required Map<String, dynamic> body}) => id == null
      ? _dio.post('/api/providers',
          data: {'scope': '', 'scopeId': '', ...body})
      : _dio.put('/api/providers/$id', data: body);

  // ---- scheduler (per-agent cron) ----

  Future<List<Map<String, dynamic>>> cronJobs(String agentId) async => parseRows(
      (await _dio.get('/api/agents/$agentId/cron')).data,
      key: 'jobs',
      fromJson: (m) => m);

  Future<void> toggleCron(String agentId, String jobId) =>
      _dio.put('/api/agents/$agentId/cron/$jobId');

  Future<void> deleteCron(String agentId, String jobId) =>
      _dio.delete('/api/agents/$agentId/cron/$jobId');

  // ---- regex hooks ----

  Future<List<Map<String, dynamic>>> regexHooks(String agentId) async => parseRows(
      (await _dio.get('/api/agents/$agentId/regex-hooks')).data,
      key: 'hooks',
      fromJson: (m) => m);

  Future<void> deleteRegexHook(String agentId, String hookId) =>
      _dio.delete('/api/agents/$agentId/regex-hooks/$hookId');

  // ---- channels (read-only binding list) ----

  Future<List<Map<String, dynamic>>> channels(String agentId) async => parseRows(
      (await _dio.get('/api/agents/$agentId/channels')).data,
      key: 'channels',
      fromJson: (m) => m);
}

final settingsRepoProvider =
    Provider<SettingsRepo>((ref) => SettingsRepo(ref.watch(apiClientProvider)));

/// Merge provider rows across scopes the way the runtime resolves them:
/// [agent] rows shadow same-name [system] rows, replacing the entry
/// wholesale (scope.go:13-15, 85). Unnamed rows are dropped.
List<Map<String, dynamic>> mergeScopedProviders({
  required List<Map<String, dynamic>> system,
  required List<Map<String, dynamic>> agent,
}) {
  final byName = <String, Map<String, dynamic>>{};
  for (final p in [...system, ...agent]) {
    final name = '${p['name'] ?? ''}';
    if (name.isEmpty) continue;
    byName[name] = p;
  }
  return byName.values.toList();
}
