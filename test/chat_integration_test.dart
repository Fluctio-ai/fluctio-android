import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

import 'package:fluctio_android/api/api_client.dart';
import 'package:fluctio_android/auth/auth_controller.dart';
import 'package:fluctio_android/chat/chat_controller.dart';
import 'package:fluctio_android/chat/chat_engine.dart';
import 'package:fluctio_android/chat/chat_repo.dart';
import 'package:fluctio_android/chat/rewind.dart';
import 'package:fluctio_android/core/config_store.dart';

/// In-memory ConfigStore — keeps the test off platform channels so no
/// binding is needed and real sockets stay available. The wrapped
/// SharedPreferencesAsync is never called: every method is overridden.
class _MemConfigStore extends ConfigStore {
  _MemConfigStore() : super(SharedPreferencesAsync());

  final Map<String, Object> values = {};

  @override
  Future<String> baseUrl() async => values['server.baseUrl'] as String? ?? '';

  @override
  Future<bool> allowSelfSigned() async => values['server.allowSelfSigned'] as bool? ?? false;

  @override
  Future<void> setServer(String baseUrl, {required bool allowSelfSigned}) async {
    values['server.baseUrl'] = baseUrl;
    values['server.allowSelfSigned'] = allowSelfSigned;
  }

  @override
  Future<void> clearServer() async => values.remove('server.baseUrl');

  @override
  Future<String?> chatAgentId() async => values['chat.agentId'] as String?;

  @override
  Future<void> setChatAgentId(String id) async => values['chat.agentId'] = id;

  @override
  Future<String> chatSession(String agentId) async =>
      values['chat.session.$agentId'] as String? ?? '';

  @override
  Future<void> setChatSession(String agentId, String sessionId) async =>
      values['chat.session.$agentId'] = sessionId;
}

/// End-to-end drive of ChatStoreController against a real local HTTP/SSE
/// server: agents → history → send over POST /api/chat/stream → entries
/// published. Reproduces the device symptom class (sends that never
/// render) without any device in the loop.
void main() {
  SharedPreferencesAsyncPlatform.instance = InMemorySharedPreferencesAsync.empty();

  late HttpServer server;
  late ProviderContainer container;
  final postedBodies = <Map<String, dynamic>>[];
  // 'ok' — stream frames normally. 'fail-first' — kill the next
  // failKillsLeft POSTs at the socket level (network-class death before
  // any frame). 'http-error' — 500 with an error body; 'http-plain' —
  // 502 with a body that has no error field (unreadable for
  // sseErrorText, but still an HTTP-layer rejection).
  var postMode = 'ok';
  var failKillsLeft = 0;
  // Mutable history response — refreshLatest tests rewrite it mid-test
  // to simulate the server settling a turn the client never saw.
  late Map<String, dynamic> historyPayload;
  // Rewind route (contract §5): recorded request bodies, the next answer
  // ('ok' / 'busy' = 409 turn_in_flight), and what the capability probe's
  // GET is answered with.
  final rewindBodies = <Map<String, dynamic>>[];
  var rewindMode = 'ok';
  var probeStatus = 404;
  // Stream frame ids: three per turn, counting up so a second turn in the
  // same test isn't deduped as a replay of the first.
  var streamSeq = 11;
  // DELETE /api/chat/todo (contract §5): query params of each dismiss.
  final todoDeletes = <Map<String, String?>>[];

  Future<void> until(String label, bool Function() cond, {Duration timeout = const Duration(seconds: 5)}) async {
    final deadline = DateTime.now().add(timeout);
    while (!cond()) {
      if (DateTime.now().isAfter(deadline)) {
        fail('[$label] not met within $timeout; '
            'agents=${container.read(agentsProvider)} '
            'store=${container.read(chatStoreProvider)} '
            'posted=${postedBodies.length}');
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  /// Boots the container into an open session the way ChatPage's first
  /// frame does (chat store alive before agents load) and returns the
  /// active session key.
  Future<String> boot() async {
    container.read(chatStoreProvider.notifier);
    await container.read(agentsProvider.notifier).load();
    await until('agents', () => container.read(agentsProvider).selectedId == 'agt_test');
    await until('activeKey', () => container.read(chatStoreProvider).activeKey != null);
    final key = container.read(chatStoreProvider).activeKey!;
    await until('history', () => !container.read(chatStoreProvider).chats[key]!.historyLoading);
    return key;
  }

  setUp(() async {
    postedBodies.clear();
    postMode = 'ok';
    failKillsLeft = 0;
    historyPayload = {'history': [], 'earliestSeq': 0, 'hasMore': false, 'latestEventSeq': 10};
    rewindBodies.clear();
    rewindMode = 'ok';
    probeStatus = 404;
    streamSeq = 11;
    todoDeletes.clear();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);

    server.listen((req) async {
      final path = req.uri.path;
      if (path == '/api/agents' && req.method == 'GET') {
        _json(req, {
          'agents': [
            {'id': 'agt_test', 'name': 'Test', 'model': 'm1'}
          ]
        });
      } else if (path == '/api/chat/sessions' && req.method == 'GET') {
        _json(req, {'sessions': []});
      } else if (path == '/api/chat/history' && req.method == 'GET') {
        _json(req, historyPayload);
      } else if (path == '/api/chat/stream' && req.method == 'POST') {
        final body = jsonDecode(await utf8.decoder.bind(req).join());
        postedBodies.add(Map<String, dynamic>.from(body as Map));
        if (postMode == 'fail-first' && failKillsLeft-- > 0) {
          // Abrupt socket death, zero response bytes: a network-class
          // DioException with no HTTP response at all.
          final socket = await req.response.detachSocket();
          socket.destroy();
          return;
        }
        if (postMode == 'http-error') {
          _json(req, {'error': 'server says no'}, status: 500);
          return;
        }
        if (postMode == 'http-plain') {
          _json(req, {'oops': 'no error field'}, status: 502);
          return;
        }
        req.response.headers.set('Content-Type', 'text/event-stream');
        await req.response.flush();
        await _sseFrame(req.response, streamSeq, {
          'seq': streamSeq,
          'type': 'content_delta',
          'data': {'delta': 'Hel'}
        });
        streamSeq++;
        await _sseFrame(req.response, streamSeq, {'seq': streamSeq, 'type': 'content', 'data': {'content': 'Hello!'}});
        streamSeq++;
        await _sseFrame(req.response, streamSeq, {'seq': streamSeq, 'type': 'done'});
        streamSeq++;
        await req.response.close();
      } else if (path.startsWith('/api/chat/sessions/') && path.endsWith('/rewind')) {
        if (req.method == 'GET') {
          // Capability probe: the gateway's method-mismatch answer.
          req.response.statusCode = probeStatus;
          await req.response.close();
          return;
        }
        rewindBodies.add(Map<String, dynamic>.from(jsonDecode(await utf8.decoder.bind(req).join()) as Map));
        if (rewindMode == 'busy') {
          _json(req, {'ok': false, 'error': 'turn in flight', 'code': 'turn_in_flight'}, status: 409);
          return;
        }
        _json(req, {'ok': true, 'removed': 2});
      } else if (path == '/api/chat/todo' && req.method == 'DELETE') {
        todoDeletes.add(req.uri.queryParameters);
        _json(req, {'ok': true, 'archived': true});
      } else if (path == '/api/chat/subscribe' && req.method == 'GET') {
        req.response.headers.set('Content-Type', 'text/event-stream');
        req.response.write(': ok\n\n');
        await req.response.flush();
        // Hold open until the client goes away.
        await req.response.done.whenComplete(() {});
        unawaited(req.response.close());
      } else {
        _json(req, {'error': 'no route $path'}, status: 404);
      }
    });

    container = ProviderContainer(overrides: [
      apiClientProvider.overrideWithValue(
        Dio(BaseOptions(baseUrl: 'http://127.0.0.1:${server.port}')),
      ),
      configStoreProvider.overrideWithValue(_MemConfigStore()),
    ]);
    addTearDown(container.dispose);
    addTearDown(() => server.close(force: true));
  });

  test('send streams through POST /api/chat/stream into the transcript',
      () async {
    // Real-app ordering: the chat store is alive (ChatPage's first frame)
    // before agents load, so build()'s listener catches the transition.
    final key = await boot();
    expect(key.startsWith('agt_test|'), isTrue);

    await container.read(chatStoreProvider.notifier).send('hi');
    await until('assistant', () {
      final s = container.read(chatStoreProvider).chats[key]!;
      return s.entries.any((e) => e is AssistantEntry && e.text == 'Hello!');
    });

    final s = container.read(chatStoreProvider).chats[key]!;
    expect(s.phase, TurnPhase.idle);
    expect(s.lastSeq, 13);
    final user = s.entries.whereType<UserEntry>().single;
    expect(user.text, 'hi');
    expect(postedBodies.single['message'], 'hi');
    expect(postedBodies.single['agentId'], 'agt_test');
    expect(postedBodies.single['sessionId'], key.split('|')[1]);
  }, timeout: const Timeout(Duration(seconds: 20)));

  test('thinking switch off rides params.thinking=false', () async {
    // Web parity: only an explicit OFF puts the key on the wire.
    final key = await boot();
    await container.read(chatStoreProvider.notifier).send('hi', thinking: false);
    await until('assistant', () {
      final s = container.read(chatStoreProvider).chats[key]!;
      return s.entries.any((e) => e is AssistantEntry && e.text == 'Hello!');
    });
    final params = postedBodies.single['params'] as Map<String, dynamic>;
    expect(params['thinking'], false);
  }, timeout: const Timeout(Duration(seconds: 20)));

  test('thinking on omits the params key (server default is on)', () async {
    final key = await boot();
    await container.read(chatStoreProvider.notifier).send('hi', thinking: true);
    await until('assistant', () {
      final s = container.read(chatStoreProvider).chats[key]!;
      return s.entries.any((e) => e is AssistantEntry && e.text == 'Hello!');
    });
    final params = postedBodies.single['params'] as Map<String, dynamic>;
    expect(params.containsKey('thinking'), isFalse);
  }, timeout: const Timeout(Duration(seconds: 20)));

  test('network death before the first frame auto-retries with rollback instead of failing',
      () async {
    // Phantom-failure symptom on mobile: the POST dies before any frame
    // (lock-screen blip, WiFi↔cellular switch) while the server may
    // already hold the message. The controller must retry once with
    // rollbackPendingUser — not mark the bubble failed.
    postMode = 'fail-first';
    failKillsLeft = 1;
    final key = await boot();

    await container.read(chatStoreProvider.notifier).send('hi');
    await until('retried', () => postedBodies.length == 2);
    expect(postedBodies[1]['rollbackPendingUser'], isTrue);
    await until('assistant', () {
      final s = container.read(chatStoreProvider).chats[key]!;
      return s.entries.any((e) => e is AssistantEntry && e.text == 'Hello!');
    });

    final s = container.read(chatStoreProvider).chats[key]!;
    expect(s.phase, TurnPhase.idle);
    // Exactly one user bubble, not failed — the retry superseded the mark.
    final users = s.entries.whereType<UserEntry>().toList();
    expect(users, hasLength(1));
    expect(users.single.failed, isFalse);
  }, timeout: const Timeout(Duration(seconds: 20)));

  test('HTTP error before the first frame marks failed without retrying',
      () async {
    postMode = 'http-error';
    final key = await boot();

    await container.read(chatStoreProvider.notifier).send('hi');
    await until('failed', () {
      final s = container.read(chatStoreProvider).chats[key]!;
      return s.entries.whereType<UserEntry>().any((e) => e.failed);
    });
    // A real server rejection is not retried.
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(postedBodies, hasLength(1));
  }, timeout: const Timeout(Duration(seconds: 20)));

  test('HTTP rejection with an unreadable body is still not retried',
      () async {
    // 502 without a parseable {"error": ...} field: sseErrorText returns
    // null, but the response object proves an HTTP-layer rejection —
    // the retry gate keys on that, not on body readability.
    postMode = 'http-plain';
    final key = await boot();

    await container.read(chatStoreProvider.notifier).send('hi');
    await until('failed', () {
      final s = container.read(chatStoreProvider).chats[key]!;
      return s.entries.whereType<UserEntry>().any((e) => e.failed);
    });
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(postedBodies, hasLength(1));
  }, timeout: const Timeout(Duration(seconds: 20)));

  test('resend after a server rejection also auto-retries on network death',
      () async {
    // resendFailed passes rollback:true on its FIRST attempt, so the
    // retry gate must not lean on rollback as its generation marker.
    postMode = 'http-error';
    final key = await boot();
    await container.read(chatStoreProvider.notifier).send('hi');
    await until('failed', () {
      final s = container.read(chatStoreProvider).chats[key]!;
      return s.entries.whereType<UserEntry>().any((e) => e.failed);
    });

    postMode = 'fail-first';
    failKillsLeft = 1;
    await container.read(chatStoreProvider.notifier).resendFailed();
    await until('assistant', () {
      final s = container.read(chatStoreProvider).chats[key]!;
      return s.entries.any((e) => e is AssistantEntry && e.text == 'Hello!');
    });

    final s = container.read(chatStoreProvider).chats[key]!;
    expect(s.phase, TurnPhase.idle);
    expect(postedBodies, hasLength(3));
    expect(postedBodies[2]['rollbackPendingUser'], isTrue);
    final users = s.entries.whereType<UserEntry>().toList();
    expect(users, hasLength(1));
    expect(users.single.failed, isFalse);
  }, timeout: const Timeout(Duration(seconds: 20)));

  test('refreshLatest re-syncs a settled turn even when latestEventSeq is gone',
      () async {
    // The reported bug: the gate used to trust latestEventSeq (the
    // session_events cursor), but that table prunes backwards and sits
    // at -1 after a failed turn — a server that HAS the late reply
    // reports "nothing new" and the refresh no-ops until app restart.
    // The gate now compares message-space seqs, so the fresh assistant
    // row at seq 7 must resync regardless of the event cursor.
    final key = await boot();
    expect(container.read(chatStoreProvider).chats[key]!.entries, isEmpty);

    historyPayload = {
      'history': [
        {'role': 'user', 'content': 'old', 'timestamp': 1, 'seq': 5},
        {'role': 'user', 'content': 'hi', 'timestamp': 2, 'seq': 6},
        {'role': 'assistant', 'content': 'Late reply', 'timestamp': 3, 'seq': 7},
      ],
      'earliestSeq': 5,
      'hasMore': false,
      // Event cursor pruned / failed turn — deliberately useless.
      'latestEventSeq': -1,
    };
    await container.read(chatStoreProvider.notifier).refreshLatest();
    await until('late reply', () {
      final s = container.read(chatStoreProvider).chats[key]!;
      return s.entries.any((e) => e is AssistantEntry && e.text == 'Late reply');
    });

    final s = container.read(chatStoreProvider).chats[key]!;
    // The fresh-session boot skips history (no server row exists), so the
    // late reply's own seq is the high-water mark; a re-sync never walks
    // it back.
    expect(s.lastSeq, 7);
    expect(s.phase, TurnPhase.idle);
  }, timeout: const Timeout(Duration(seconds: 20)));

  test('refreshLatest keeps the transcript when the server holds the same turn',
      () async {
    // Both sides already hold the settled turn (live entries carry no
    // seq, so the message-space gate re-syncs once against the server's
    // persisted rows): the rebuilt transcript must be exactly the same
    // messages — no loss, no duplication.
    final key = await boot();
    await container.read(chatStoreProvider.notifier).send('hi');
    await until('assistant', () {
      final s = container.read(chatStoreProvider).chats[key]!;
      return s.entries.any((e) => e is AssistantEntry && e.text == 'Hello!');
    });
    // The rows the real gateway would have persisted for that turn.
    historyPayload = {
      'history': [
        {'role': 'user', 'content': 'hi', 'timestamp': 1, 'seq': 11},
        {'role': 'assistant', 'content': 'Hello!', 'timestamp': 2, 'seq': 12},
      ],
      'earliestSeq': 11,
      'hasMore': false,
      'latestEventSeq': 13,
    };

    await container.read(chatStoreProvider.notifier).refreshLatest();
    await Future<void>.delayed(const Duration(milliseconds: 300));

    final s = container.read(chatStoreProvider).chats[key]!;
    expect(
      s.entries.map((e) => switch (e) {
            UserEntry u => 'u:${u.text}',
            AssistantEntry a => 'a:${a.text}',
            _ => '?',
          }),
      ['u:hi', 'a:Hello!'],
    );
    expect(s.phase, TurnPhase.idle);
  }, timeout: const Timeout(Duration(seconds: 20)));

  // ---- resend from an earlier turn (contract §5 rewind) ----

  Future<void> settleTurn(String key, String q) async {
    await container.read(chatStoreProvider.notifier).send(q);
    await until('$q idle',
        () => container.read(chatStoreProvider).chats[key]!.phase == TurnPhase.idle);
  }

  List<String> transcript(String key) => [
        for (final e in container.read(chatStoreProvider).chats[key]!.entries)
          switch (e) {
            UserEntry u => 'u:${u.text}',
            AssistantEntry a => 'a:${a.text}',
            _ => '?',
          },
      ];

  Map<String, dynamic> row(String role, String content, int seq) =>
      {'role': role, 'content': content, 'timestamp': seq, 'seq': seq};

  /// Two turns typed and answered on this device — live, seq-less
  /// entries — with the rows the gateway would have archived for them.
  Future<({String key, List<UserEntry> users})> twoTurns() async {
    final key = await boot();
    await settleTurn(key, 'q1');
    await settleTurn(key, 'q2');
    historyPayload = {
      'history': [
        row('user', 'q1', 0),
        row('assistant', 'Hello!', 1),
        row('user', 'q2', 2),
        row('assistant', 'Hello!', 3),
      ],
      'earliestSeq': 0,
      'hasMore': false,
      'latestEventSeq': 16,
    };
    return (
      key: key,
      users: container.read(chatStoreProvider).chats[key]!.entries.whereType<UserEntry>().toList(),
    );
  }

  test('resend from an earlier turn cuts the transcript and re-sends in place', () async {
    final t = await twoTurns();
    expect(transcript(t.key), ['u:q1', 'a:Hello!', 'u:q2', 'a:Hello!']);
    final notifier = container.read(chatStoreProvider.notifier);

    expect(await notifier.resendFrom(t.users.last, 'q2, reworded'), isTrue);
    await until('fresh reply',
        () => transcript(t.key).length == 4 && container.read(chatStoreProvider).chats[t.key]!.phase == TurnPhase.idle);

    // The live (seq-less) entry was placed on its archived row.
    expect(rewindBodies.single, {'agentId': 'agt_test', 'beforeSeq': 2});
    // Everything from the target on is gone; the edited text is the new
    // tail — no duplicate question, no forked session.
    expect(transcript(t.key), ['u:q1', 'a:Hello!', 'u:q2, reworded', 'a:Hello!']);
    expect(postedBodies.last['message'], 'q2, reworded');
    expect(postedBodies.last['sessionId'], t.key.split('|')[1]);
  }, timeout: const Timeout(Duration(seconds: 20)));

  test('resending the first turn empties the transcript before the fresh send', () async {
    final t = await twoTurns();
    final notifier = container.read(chatStoreProvider.notifier);

    expect(await notifier.resendFrom(t.users.first, 'q1 again'), isTrue);
    await until('fresh reply',
        () => transcript(t.key).length == 2 && container.read(chatStoreProvider).chats[t.key]!.phase == TurnPhase.idle);

    expect(rewindBodies.single['beforeSeq'], 0);
    expect(transcript(t.key), ['u:q1 again', 'a:Hello!']);
  }, timeout: const Timeout(Duration(seconds: 20)));

  test('a refused rewind (409) cuts nothing and sends nothing', () async {
    rewindMode = 'busy';
    final t = await twoTurns();
    final notifier = container.read(chatStoreProvider.notifier);
    final before = transcript(t.key);

    await expectLater(
        notifier.resendFrom(t.users.last, 'x'),
        throwsA(isA<RewindRejectedException>()
            .having((e) => e.code, 'code', 'turn_in_flight')));

    expect(rewindBodies, hasLength(1));
    expect(transcript(t.key), before);
    expect(postedBodies, hasLength(2), reason: 'nothing leaves after a refused rewind');
  }, timeout: const Timeout(Duration(seconds: 20)));

  test('a target the history cannot place fails before any rewind request', () async {
    final t = await twoTurns();
    historyPayload = {
      'history': [row('user', 'something else', 0)],
      'earliestSeq': 0,
      'hasMore': false,
    };
    final notifier = container.read(chatStoreProvider.notifier);
    final before = transcript(t.key);

    await expectLater(notifier.resendFrom(t.users.last, 'x'), throwsA(isA<RewindLocateException>()));

    expect(rewindBodies, isEmpty);
    expect(transcript(t.key), before);
    expect(postedBodies, hasLength(2));
  }, timeout: const Timeout(Duration(seconds: 20)));

  test('supportsRewind reads 405 as support and anything else as none', () async {
    final repo = ChatRepo(Dio(BaseOptions(baseUrl: 'http://127.0.0.1:${server.port}')));
    probeStatus = 404;
    expect(await repo.supportsRewind(), isFalse);
    probeStatus = 405;
    expect(await repo.supportsRewind(), isTrue);
    probeStatus = 200;
    expect(await repo.supportsRewind(), isFalse);
  });

  test('clearTodo archives through DELETE /api/chat/todo', () async {
    final repo = ChatRepo(Dio(BaseOptions(baseUrl: 'http://127.0.0.1:${server.port}')));
    await repo.clearTodo('agt_test', 's-1');
    expect(todoDeletes.single, {'agentId': 'agt_test', 'sessionId': 's-1'});
  });
}

void _json(HttpRequest req, Map<String, dynamic> body, {int status = 200}) {
  req.response.statusCode = status;
  req.response.headers.contentType = ContentType.json;
  req.response.write(jsonEncode(body));
  req.response.close();
}

Future<void> _sseFrame(HttpResponse res, int id, Map<String, dynamic> payload) async {
  res.write('id: $id\n');
  res.write('data: ${jsonEncode(payload)}\n\n');
  await res.flush();
}

