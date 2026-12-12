import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/api_client.dart';
import '../api/sse.dart';
import 'models.dart';

final chatRepoProvider = Provider<ChatRepo>((ref) => ChatRepo(ref.watch(apiClientProvider)));

/// Thin typed wrappers over the chat surface (docs/api/API.md §4–6).
/// Session keys travel as path segments, so they are URL-encoded.
class ChatRepo {
  ChatRepo(this._dio);
  final Dio _dio;

  SseClient get sse => SseClient(_dio);

  Future<List<AgentInfo>> agents() async =>
      parseRows((await _dio.get('/api/agents')).data, key: 'agents', fromJson: AgentInfo.fromJson);

  Future<List<ChatSessionInfo>> sessions(String agentId) async => parseRows(
      (await _dio.get('/api/chat/sessions', queryParameters: {'agentId': agentId})).data,
      key: 'sessions',
      fromJson: ChatSessionInfo.fromJson);

  Future<List<ProjectInfo>> projects(String agentId) async => parseRows(
      (await _dio.get('/api/agents/$agentId/projects')).data,
      key: 'projects',
      fromJson: ProjectInfo.fromJson);

  /// Global skill catalog (`GET /api/skills`, bare-array payload).
  Future<List<SkillInfo>> globalSkills() async =>
      parseRows((await _dio.get('/api/skills')).data, fromJson: SkillInfo.fromJson);

  /// Skills installed in the agent's own home (`GET /api/agents/{id}/skills`).
  /// Owner-only endpoint — callers degrade to the global list on failure.
  Future<List<SkillInfo>> agentSkills(String agentId) async => parseRows(
      (await _dio.get('/api/agents/$agentId/skills')).data,
      fromJson: SkillInfo.fromJson);

  Future<void> createProject(String agentId, String name, {String description = ''}) =>
      _dio.post('/api/agents/$agentId/projects',
          data: {'name': name, if (description.isNotEmpty) 'description': description});

  Future<void> updateProject(String agentId, String projectId,
          {required String name, String description = ''}) =>
      _dio.patch('/api/agents/$agentId/projects/$projectId',
          data: {'name': name, if (description.isNotEmpty) 'description': description});

  /// 409 when the project still owns chats; [sessionCount] from the error
  /// body (0 = none/absent). Other failures rethrow.
  Future<int> deleteProject(String agentId, String projectId) async {
    try {
      await _dio.delete('/api/agents/$agentId/projects/$projectId');
      return 0;
    } on DioException catch (e) {
      if (e.response?.statusCode == 409) {
        final body = e.response?.data;
        return body is Map ? (body['sessionCount'] as num?)?.toInt() ?? -1 : -1;
      }
      rethrow;
    }
  }

  Future<HistoryPage> history(String agentId, String sessionId, {int before = 0, int limit = 50}) async {
    final res = await _dio.get('/api/chat/history', queryParameters: {
      'agentId': agentId,
      'sessionId': sessionId,
      if (before > 0) 'before': before,
      'limit': limit,
    });
    return parseObject(res.data, HistoryPage.fromJson) ??
        const HistoryPage(messages: [], earliestSeq: 0, hasMore: false);
  }

  Future<TodoData> todo(String agentId, String sessionId) async =>
      parseObject(
          (await _dio.get('/api/chat/todo',
                  queryParameters: {'agentId': agentId, 'sessionId': sessionId}))
              .data,
          TodoData.fromJson) ??
      TodoData.empty;

  /// Clear the session todo (contract §5, web progress-panel dismiss):
  /// the server archives todo.md to a dated snapshot and empties the live
  /// file. Idempotent; rethrows so the caller can re-read on failure.
  Future<void> clearTodo(String agentId, String sessionId) => _dio.delete('/api/chat/todo',
      queryParameters: {'agentId': agentId, 'sessionId': sessionId});

  /// Explicit stop (handlers.go:1261). True = a turn was cancelled;
  /// false = 409, nothing in flight. Other failures rethrow.
  Future<bool> stop(String agentId, String sessionId) async {
    try {
      await _dio.post('/api/chat/stop', data: {'agentId': agentId, 'sessionId': sessionId});
      return true;
    } on DioException catch (e) {
      if (e.response?.statusCode == 409) return false;
      rethrow;
    }
  }

  /// Steer an in-flight turn (handlers.go:1181). True = buffered into the
  /// running turn; false = 409, no active turn. Other failures rethrow.
  Future<bool> steer(String agentId, String sessionId, String message) async {
    try {
      await _dio.post('/api/chat/steer',
          data: {'agentId': agentId, 'sessionId': sessionId, 'message': message});
      return true;
    } on DioException catch (e) {
      if (e.response?.statusCode == 409) return false;
      rethrow;
    }
  }

  /// Two-step attachment upload (web parity, api.ts:1454 → handlers.go:
  /// handleAgentFileUpload): multipart files land in the workspace dir the
  /// session's sandbox mounts (`projects/<pid>/` for project chats,
  /// `sessions/<sid>/` otherwise) before the message fires — the chat request
  /// then carries only breadcrumb text, so file size is bounded by the
  /// server's multipart handling, not by a base64-inflated JSON body.
  Future<void> uploadAttachments(
    String agentId,
    String sessionId,
    List<PendingAttachment> files, {
    String? projectId,
    CancelToken? cancelToken,
  }) async {
    final form = FormData();
    for (final f in files) {
      final (mime, bytes) = _parseDataUrl(f.url);
      form.files.add(MapEntry(
        'file',
        MultipartFile.fromBytes(bytes, filename: f.name, contentType: DioMediaType.parse(mime)),
      ));
    }
    await _dio.post(
      '/api/agents/$agentId/files',
      queryParameters: {
        if (sessionId.isNotEmpty) 'sessionId': sessionId,
        if (projectId != null && projectId.isNotEmpty) 'projectId': projectId,
      },
      data: form,
      cancelToken: cancelToken,
    );
  }

  /// Split a `data:<mime>;base64,<payload>` URL (the shape this app builds)
  /// back into parts for the multipart body.
  static (String, Uint8List) _parseDataUrl(String url) {
    final comma = url.indexOf(',');
    final header = comma > 5 ? url.substring(5, comma) : '';
    final semi = header.indexOf(';');
    final mime = semi > 0 ? header.substring(0, semi) : '';
    return (mime.isEmpty ? 'application/octet-stream' : mime,
        base64Decode(url.substring(comma + 1)));
  }

  Future<void> renameSession(String agentId, String key, String title) =>
      _dio.put('/api/chat/sessions/${Uri.encodeComponent(key)}',
          data: {'agentId': agentId, 'title': title});

  Future<void> deleteSession(String agentId, String key) => _dio.delete(
        '/api/chat/sessions/${Uri.encodeComponent(key)}',
        queryParameters: {'agentId': agentId},
      );

  Future<void> setChatOnly(String agentId, String key, bool on) => _dio.patch(
        '/api/chat/sessions/${Uri.encodeComponent(key)}/chat-only',
        data: {'agentId': agentId, 'chatOnly': on},
      );

  /// Sidebar keep-at-top flag (handlers.go:2112, same gates/body shape as
  /// setChatOnly). List order re-sorts server-side on the next reload.
  Future<void> setPinned(String agentId, String key, bool on) => _dio.patch(
        '/api/chat/sessions/${Uri.encodeComponent(key)}/pin',
        data: {'agentId': agentId, 'pinned': on},
      );

  /// Project pin rides the projects PATCH. Send `pinned` alone — a
  /// pin-only PATCH takes the server's single-column UPDATE path, so
  /// unpin doesn't bump updatedAt and float the project to the top of
  /// the unpinned group (handlers_projects.go:194).
  Future<void> setProjectPinned(String agentId, String projectId, bool on) =>
      _dio.patch('/api/agents/$agentId/projects/$projectId', data: {'pinned': on});

  /// Fork at [forkSeq] (contract §5; web chat-screen.tsx handleFork): the
  /// child session inherits the source archive up to forkSeq as a
  /// read-only prefix. Returns the new session key, or null when the
  /// server didn't create one.
  Future<String?> forkSession(String agentId, String sourceSessionKey, int forkSeq) async {
    final res = await _dio.post('/api/chat/sessions/fork',
        data: {'agentId': agentId, 'sourceSessionKey': sourceSessionKey, 'forkSeq': forkSeq});
    return res.data is Map ? (res.data['sessionKey'] as String?) : null;
  }

  /// In-place rewind (contract §5 rewind — 待后端实现): drops every
  /// archived message with `seq >= beforeSeq`. Rethrows for the caller —
  /// a 409 body carries `code` (`turn_in_flight` / `has_fork_children`).
  Future<void> rewind(String agentId, String sessionKey, int beforeSeq) => _dio.post(
        '/api/chat/sessions/${Uri.encodeComponent(sessionKey)}/rewind',
        data: {'agentId': agentId, 'beforeSeq': beforeSeq},
      );

  /// Capability probe for [rewind] (contract §5 能力探测): a gateway that
  /// registered the POST-only route answers 405 to a GET (ServeMux method
  /// mismatch — never reaches the handler), an older one 404. Anything
  /// else, network death included, reads as "unsupported": the feature
  /// just stays hidden.
  Future<bool> supportsRewind() async {
    try {
      await _dio.get('/api/chat/sessions/_/rewind');
      return false;
    } on DioException catch (e) {
      return e.response?.statusCode == 405;
    } catch (_) {
      return false;
    }
  }
}

/// One parsed /btw side-question frame (contract §4 POST /api/chat/btw):
/// an independent SSE stream of flat JSON — no `id:` line, no seq, no
/// `data` envelope, unlike the main chat stream.
sealed class BtwFrame {
  const BtwFrame();
}

/// Incremental answer text.
class BtwDelta extends BtwFrame {
  const BtwDelta(this.delta);
  final String delta;
}

/// Terminal failure — the server-side run died before answering.
class BtwError extends BtwFrame {
  const BtwError(this.error);
  final String error;
}

/// Terminal success — [answer] is the full text, authoritative over the
/// accumulated deltas.
class BtwDone extends BtwFrame {
  const BtwDone(this.answer);
  final String answer;
}

/// Flat-frame parser for the /btw stream. Null for anything that isn't a
/// delta/error/done frame (malformed JSON, empty delta, unknown type) —
/// callers skip those.
BtwFrame? parseBtwFrame(String data) {
  final Object? json;
  try {
    json = jsonDecode(data);
  } catch (_) {
    return null;
  }
  if (json is! Map) return null;
  switch (json['type']) {
    case 'delta':
      final delta = json['delta'];
      return delta is String && delta.isNotEmpty ? BtwDelta(delta) : null;
    case 'error':
      final error = json['error'];
      return BtwError(error is String ? error : '');
    case 'done':
      final answer = json['answer'];
      return BtwDone(answer is String ? answer : '');
    default:
      return null;
  }
}
