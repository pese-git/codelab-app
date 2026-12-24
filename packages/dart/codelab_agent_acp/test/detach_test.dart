import 'dart:async';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart'
    show JsonRpcNotification, JsonRpcRequest, JsonRpcResponse;
import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:test/test.dart';

import 'support/layered_config_source.dart';
import 'support/server_harness.dart';

/// agent-acp-server «Отсоединение, переподключение и завершение» (задача
/// 8.1; §13.5, шаги 3b, 8, 9; §13.10; D7; PERM-4).
void main() {
  late ServerHarness h;

  tearDown(() => h.dispose());

  final writeCall = {
    'reply': [
      {
        'toolCall': {
          'id': 'call_5',
          'name': 'write',
          'arguments': {'path': 'a.txt', 'content': 'a'},
        },
      },
    ],
  };
  final written = {
    'reply': [
      {'text': 'Written.'},
    ],
  };

  Future<JsonRpcRequest> nextRequest(TestClient client, String method) async {
    while (true) {
      final frame = await client.next();
      if (frame case JsonRpcRequest(method: final m) when m == method) {
        return frame;
      }
    }
  }

  Future<Map<String, Object?>> nextUpdate(
    TestClient client,
    bool Function(Map<String, Object?> update) test,
  ) async {
    while (true) {
      final frame = await client.next();
      if (frame is JsonRpcNotification) {
        final update = TestClient.updates([frame]).single;
        if (test(update)) {
          return update;
        }
      }
    }
  }

  Future<JsonRpcResponse> load(TestClient client, String sessionId) =>
      client.request('session/load', {
        'sessionId': sessionId,
        'cwd': '/work/demo',
        'mcpServers': <Object?>[],
      });

  /// Ход ждёт ответа на запрос разрешения первого соединения.
  Future<(String, JsonRpcRequest)> waitingForPermission({
    Duration detachGrace = const Duration(seconds: 30),
  }) async {
    h = await ServerHarness.start(
      steps: [writeCall, written],
      detachGrace: detachGrace,
    );
    await h.initialize();
    h.client.serveFiles(MemoryExecutionEnv(cwd: '/work/demo'));
    final sessionId = await h.newSession();
    final turn = h.prompt(sessionId, 'Write a.txt');
    // Ответ хода первому соединению не придёт: оно закроется.
    turn.ignore();
    final permission = await nextRequest(
      h.client,
      'session/request_permission',
    );
    return (sessionId, permission);
  }

  String journalOf(String sessionId) =>
      h.store.inner.textOf(SessionId(sessionId))!;

  test(
    'reconnect during a permission: replay, the same toolCallId again',
    () async {
      final (sessionId, first) = await waitingForPermission();
      await h.client.transport.close();
      await pumpEventQueue();

      final other = await h.connect();
      other.serveFiles(MemoryExecutionEnv(cwd: '/work/demo'));
      final response = await load(other, sessionId);
      final again = await nextRequest(other, 'session/request_permission');

      expect(response.error, isNull);
      expect(
        other.received.indexOf(response),
        lessThan(other.received.indexOf(again)),
      );
      final params = again.params! as Map<String, Object?>;
      final firstParams = first.params! as Map<String, Object?>;
      expect(
        (params['toolCall']! as Map)['toolCallId'],
        (firstParams['toolCall']! as Map)['toolCallId'],
      );
      final replay = TestClient.updates(
        other.received.take(other.received.indexOf(response)).toList(),
      );
      expect(
        replay
            .where((u) => u['sessionUpdate'] == 'tool_call')
            .map((u) => u['toolCallId']),
        [(firstParams['toolCall']! as Map)['toolCallId']],
      );
      await other.respond(again, {
        'outcome': {'outcome': 'selected', 'optionId': 'allow_once'},
      });
      final ended = await nextUpdate(
        other,
        (u) =>
            u['sessionUpdate'] == 'session_info_update' && u['_meta'] != null,
      );
      expect(ended['_meta'], {
        'codelab': {
          'turnEnded': {'stopReason': 'end_turn'},
        },
      });
    },
  );

  // Гонка: `session/load` нового соединения обрабатывается в те же
  // микрозадачи, что и разрыв старого, и `reattach` успевает раньше, чем шлюз
  // узнал о разрыве. Сдвиг перебирается: точное число микрозадач до окна —
  // деталь реализации. Сами ветви держит `bridge_reconnect_test.dart`.
  test('session/load racing with the disconnect: the permission is asked '
      'again after the load response, never rejected', () async {
    final rejected = <int>[];
    for (var shift = 0; shift < 40; shift++) {
      final (sessionId, first) = await waitingForPermission();
      addTearDown(h.dispose);
      final other = await h.connect();
      other.serveFiles(MemoryExecutionEnv(cwd: '/work/demo'));

      h.client.transport.close().ignore();
      for (var i = 0; i < shift; i++) {
        await Future<void>.value();
      }
      final response = await load(other, sessionId);
      await pumpEventQueue();
      expect(response.error, isNull);
      final again = [
        for (final frame in other.received)
          if (frame case JsonRpcRequest(method: 'session/request_permission'))
            frame,
      ];
      if (again.isEmpty) {
        rejected.add(shift);
        continue;
      }
      expect(again, hasLength(1));
      expect(
        other.received.indexOf(response),
        lessThan(other.received.indexOf(again.single)),
      );
      expect(
        ((again.single.params! as Map)['toolCall']! as Map)['toolCallId'],
        ((first.params! as Map)['toolCall']! as Map)['toolCallId'],
      );
      expect(h.logger.eventsOf('acp.permission.failed'), isEmpty);
    }
    expect(rejected, isEmpty, reason: 'shifts with a lost question');
  });

  test(
    'grace expired: the turn is cancelled and the journal is complete',
    () async {
      final (sessionId, _) = await waitingForPermission();
      await h.client.transport.close();
      await pumpEventQueue();
      expect(journalOf(sessionId), isNot(contains('"outcome":"cancelled"')));

      await h.clock.elapse(const Duration(seconds: 30));
      await pumpEventQueue();

      expect(journalOf(sessionId), contains('"outcome":"cancelled"'));
    },
  );

  test('detachGrace zero cancels at once', () async {
    final (sessionId, _) = await waitingForPermission(
      detachGrace: Duration.zero,
    );

    await h.client.transport.close();
    await pumpEventQueue();

    expect(journalOf(sessionId), contains('"outcome":"cancelled"'));
  });

  test(
    'session/load during a turn of a live connection is sessionBusy',
    () async {
      final (sessionId, _) = await waitingForPermission();
      final other = await h.connect();

      final response = await load(other, sessionId);

      expect(response.errorCode, -32602);
      expect(response.error!.data, {
        'codelab': {'reason': 'sessionBusy'},
      });
      await h.client.notify('session/cancel', {'sessionId': sessionId});
    },
  );

  test(
    'shutdown: new requests -32603, turns cancelled, transports closed',
    () async {
      h = await ServerHarness.start(
        steps: [
          {'waitForCancel': true},
        ],
      );
      await h.initialize();
      final sessionId = await h.newSession();
      final turn = h.prompt(sessionId, 'Wait');
      await pumpEventQueue();

      final stopping = h.server.shutdown();
      final late = h.client.request('session/list', {});

      expect((await turn).resultMap, {'stopReason': 'cancelled'});
      expect((await late).errorCode, -32603);
      await stopping;
      await h.client.closed;
    },
  );

  // agent-acp-server «Запрос разрешения ребёнка» и «Отсоединение,
  // переподключение и завершение»; design.md D42 Т7, D43 п. 3: ожидающий
  // запрос ребёнка после `session/load` задаётся заново — с тем же
  // `toolCallId` (цепочка) на новом соединении; значение JSON-RPC id может
  // совпасть, потому что счётчик `perm-<n>` свой у каждого соединения
  // (§13.9). Клиентского сценария нет:
  // kit на повтор после `session/load` отвечает `cancelled` (ограничение
  // D43 п. 3). Красный до задач 3.2 (gate потомка в ядре) и 3.3 (адаптер).
  test('reconnect during a child permission: the same toolCallId chain, '
      'a new request on the new connection', () async {
    h = await ServerHarness.start(
      steps: [
        {
          'reply': [
            {
              'toolCall': {
                'id': 'call_1',
                'name': 'agent',
                'arguments': {
                  'type': 'review',
                  'description': 'Check the diff',
                  'prompt': 'Review the working tree changes.',
                },
              },
            },
          ],
        },
        {
          'reply': [
            {
              'toolCall': {
                'id': 'call_1',
                'name': 'exec',
                'arguments': {'command': 'git diff --stat'},
              },
            },
          ],
        },
        {
          'reply': [
            {'text': 'Rejected, nothing to report.'},
          ],
        },
        {
          'reply': [
            {'text': 'Done.'},
          ],
        },
      ],
      // D40: `agent` виден модели с окном не меньше порога.
      configSource: LayeredConfigSource(
        extra: {
          'providers': {
            'a': {
              'kind': 'openai-compatible',
              'base_url': 'https://a.test/v1',
              'models': {
                'm1': {'context_window': 65536},
              },
            },
          },
        },
      ),
    );
    await h.initialize();
    final sessionId = await h.newSession();
    h.prompt(sessionId, 'Check the diff').ignore();
    final first = await nextRequest(h.client, 'session/request_permission');
    final firstToolCall =
        (first.params! as Map<String, Object?>)['toolCall']! as Map;
    expect(firstToolCall['toolCallId'], 'call_1/call_1');

    await h.client.transport.close();
    await pumpEventQueue();
    final other = await h.connect();
    final response = await load(other, sessionId);
    final again = await nextRequest(other, 'session/request_permission');

    // Запрос пришёл по новому соединению, после ответа на `session/load`.
    expect(response.error, isNull);
    expect(
      other.received.indexOf(response),
      lessThan(other.received.indexOf(again)),
    );
    final toolCall =
        (again.params! as Map<String, Object?>)['toolCall']! as Map;
    expect(toolCall['toolCallId'], firstToolCall['toolCallId']);
    expect(
      ((toolCall['_meta']! as Map)['codelab']! as Map)['subagent'],
      containsPair('parentToolCallId', 'call_1'),
    );
    await other.respond(again, {
      'outcome': {'outcome': 'selected', 'optionId': 'reject_once'},
    });
  });

  // Новое соединение подхватывает сессию до ответа на `session/load`; если
  // оно не довело загрузку до конца, вопрос не теряется и ход не остаётся за
  // мёртвым владельцем (change `handle-late-terminal-create`, D11).
  group('session/load that did not finish', () {
    // Согласие `subagentToolCalls` включает асинхронный реплей дерева: ворота
    // чтения журнала потомка держат загрузку посередине.
    const consent = {
      'fs': {'readTextFile': true, 'writeTextFile': true},
      'terminal': true,
      '_meta': {
        'codelab': {
          'subagentToolCalls': {'version': 1},
        },
      },
    };

    Iterable<JsonRpcRequest> questions(TestClient client) => client.received
        .whereType<JsonRpcRequest>()
        .where((r) => r.method == 'session/request_permission');

    /// Ход с завершённым потомком (его журнал читает реплей) ждёт решения о
    /// команде корня, а соединение уже закрыто.
    Future<String> disconnectedAfterChild({
      Logger Function(Logger inner)? wrapLogger,
      bool nextWrite = false,
    }) async {
      h = await ServerHarness.start(
        wrapLogger: wrapLogger,
        steps: [
          {
            'reply': [
              {
                'toolCall': {
                  'id': 'call_1',
                  'name': 'agent',
                  'arguments': {
                    'type': 'review',
                    'description': 'Check the diff',
                    'prompt': 'Review the working tree changes.',
                  },
                },
              },
            ],
          },
          {
            'reply': [
              {'text': 'Nothing to report.'},
            ],
          },
          {
            'reply': [
              {
                'toolCall': {
                  'id': 'call_2',
                  'name': 'exec',
                  'arguments': {'command': 'git status'},
                },
              },
            ],
          },
          if (nextWrite) writeCall,
          {
            'reply': [
              {'text': 'Done.'},
            ],
          },
        ],
        configSource: LayeredConfigSource(
          extra: {
            'providers': {
              'a': {
                'kind': 'openai-compatible',
                'base_url': 'https://a.test/v1',
                'models': {
                  'm1': {'context_window': 65536},
                },
              },
            },
          },
        ),
      );
      await h.initialize();
      final sessionId = await h.newSession();
      h.prompt(sessionId, 'Check the diff').ignore();
      final request = await nextRequest(h.client, 'session/request_permission');
      expect(
        ((request.params! as Map)['toolCall']! as Map)['toolCallId'],
        'call_2',
      );
      await h.client.transport.close();
      await pumpEventQueue();
      return sessionId;
    }

    test('closed before the session was taken over: the next connection '
        'gets the turn and the question', () async {
      final listing = _GatedListing();
      h = await ServerHarness.start(
        localListing: (_) => listing,
        steps: [
          {
            'reply': [
              {
                'toolCall': {
                  'id': 'call_1',
                  'name': 'exec',
                  'arguments': {'command': 'git status'},
                },
              },
            ],
          },
        ],
      );
      await h.initialize();
      final sessionId = await h.newSession();
      h.prompt(sessionId, 'Go').ignore();
      await nextRequest(h.client, 'session/request_permission');
      await h.client.transport.close();
      await pumpEventQueue();

      final second = await h.connect();
      final gate = listing.gate = Completer<void>();
      load(second, sessionId).ignore();
      await pumpEventQueue();
      await second.transport.close();
      await pumpEventQueue();
      listing.gate = null;
      gate.complete();
      await pumpEventQueue();

      final third = await h.connect();
      final response = await load(third, sessionId);
      await pumpEventQueue();

      expect(response.error, isNull);
      expect(questions(third), hasLength(1));
      expect(h.logger.eventsOf('acp.permission.failed'), isEmpty);
    });

    test('closed before an idle session was taken over: the live owner '
        'keeps it', () async {
      final listing = _GatedListing();
      h = await ServerHarness.start(
        localListing: (_) => listing,
        steps: [
          {
            'reply': [
              {'text': 'Done.'},
            ],
          },
        ],
      );
      await h.initialize();
      final sessionId = await h.newSession();
      final second = await h.connect();
      final gate = listing.gate = Completer<void>();
      load(second, sessionId).ignore();
      await pumpEventQueue();
      await second.transport.close();
      await pumpEventQueue();
      listing.gate = null;
      final third = await h.connect();
      expect((await load(third, sessionId)).error, isNull);
      gate.complete();
      await pumpEventQueue();

      final response = await third.request('session/prompt', {
        'sessionId': sessionId,
        'prompt': [
          {'type': 'text', 'text': 'Go'},
        ],
      });

      expect(response.error, isNull);
    });

    test(
      'late failure on the same connection cannot detach the next turn',
      () async {
        final id = await disconnectedAfterChild(
          wrapLogger: _FailingReplayLogger.new,
          nextWrite: true,
        );
        final gate = Completer<void>()..future.ignore();
        h.store.childReadGates.add(gate);
        final client = await h.connect(clientCapabilities: consent);
        client.serveFiles(MemoryExecutionEnv(cwd: '/work/demo'));
        addTearDown(() {
          if (!gate.isCompleted) gate.complete();
        });
        final stale = load(client, id);
        await pumpEventQueue();
        expect(h.store.childReadGates, isEmpty);
        await client.notify('session/cancel', {'sessionId': id});
        await pumpEventQueue();
        expect((await load(client, id)).error, isNull);
        final turn = client.request('session/prompt', {
          'sessionId': id,
          'prompt': [
            {'type': 'text', 'text': 'Write a.txt'},
          ],
        });
        await pumpEventQueue();
        expect(questions(client), hasLength(1));
        gate.completeError(StateError('unreadable'));
        expect((await stale).errorCode, -32603);
        await client.notify('session/cancel', {'sessionId': id});
        await pumpEventQueue();
        expect(h.logger.eventsOf('acp.session.not_owned'), isEmpty);
        expect((await turn).resultMap, {'stopReason': 'cancelled'});
      },
    );

    test(
      'a stale replay cannot delay turnEnded on the next connection',
      () async {
        final id = await disconnectedAfterChild();
        final gate = Completer<void>();
        addTearDown(() {
          if (!gate.isCompleted) gate.complete();
        });
        h.store.childReadGates.add(gate);
        final second = await h.connect(clientCapabilities: consent);
        load(second, id).ignore();
        await pumpEventQueue();
        await second.transport.close();
        await pumpEventQueue();
        final third = await h.connect(clientCapabilities: consent);
        final result = await load(third, id);
        await pumpEventQueue();
        expect(result.error, isNull);
        await third.respond(questions(third).single, {
          'outcome': {'outcome': 'selected', 'optionId': 'reject_once'},
        });
        await pumpEventQueue();
        int endings() => TestClient.updates(third.received)
            .where(
              (u) => switch (u['_meta']) {
                {'codelab': {'turnEnded': _}} => true,
                _ => false,
              },
            )
            .length;
        final before = endings();
        gate.complete();
        await pumpEventQueue();
        expect(before, 1);
        expect(endings(), 1);
      },
    );

    test('closed during the replay: its late completion does not release the '
        'question before the next load response', () async {
      final sessionId = await disconnectedAfterChild();
      final gates = [Completer<void>(), Completer<void>()];
      h.store.childReadGates.addAll(gates);
      final second = await h.connect(clientCapabilities: consent);
      load(second, sessionId).ignore();
      await pumpEventQueue();
      await second.transport.close();
      await pumpEventQueue();
      final third = await h.connect(clientCapabilities: consent);
      final loading = load(third, sessionId);
      await pumpEventQueue();
      expect(h.store.childReadGates, isEmpty);

      gates.first.complete();
      await pumpEventQueue();
      expect(questions(third), isEmpty);

      gates.last.complete();
      final response = await loading;
      await pumpEventQueue();
      expect(response.error, isNull);
      expect(questions(third), hasLength(1));
      expect(
        third.received.indexOf(response),
        lessThan(third.received.indexOf(questions(third).single)),
      );
    });

    /// Второе соединение, чья загрузка упала. Сбой чтения журнала потомка
    /// ядро пережило бы, поэтому реплей роняет запись о нём в лог.
    Future<(String, TestClient)> failedLoad() async {
      final sessionId = await disconnectedAfterChild(
        wrapLogger: _FailingReplayLogger.new,
      );
      final gate = Completer<void>()..future.ignore();
      h.store.childReadGates.add(gate..completeError(StateError('unreadable')));
      final second = await h.connect(clientCapabilities: consent);
      final response = await load(second, sessionId);
      await pumpEventQueue();
      expect(response.errorCode, -32603);
      expect(questions(second), isEmpty);
      return (sessionId, second);
    }

    test('failed: the session waits again, a repeated session/load gets the '
        'question', () async {
      final (sessionId, second) = await failedLoad();

      final again = await load(second, sessionId);
      await pumpEventQueue();

      expect(again.error, isNull);
      expect(questions(second), hasLength(1));
    });

    test('failed, then its connection closed: the grace is not started '
        'twice and does not cut the next one short', () async {
      final (sessionId, second) = await failedLoad();
      await h.clock.elapse(const Duration(seconds: 5));
      await second.transport.close();
      await pumpEventQueue();
      final third = await h.connect();
      expect((await load(third, sessionId)).error, isNull);
      await h.clock.elapse(const Duration(seconds: 15));
      await third.transport.close();
      await pumpEventQueue();

      // 35 с от неудачной загрузки, 15 с от последнего разрыва.
      await h.clock.elapse(const Duration(seconds: 15));
      await pumpEventQueue();
      expect(h.logger.eventsOf('acp.session.grace_expired'), isEmpty);

      await h.clock.elapse(const Duration(seconds: 15));
      await pumpEventQueue();
      expect(h.logger.eventsOf('acp.session.grace_expired'), hasLength(1));
    });

    test('failed and not repeated: the grace cancels the turn', () async {
      final (sessionId, _) = await failedLoad();

      await h.clock.elapse(const Duration(seconds: 30));
      await pumpEventQueue();

      expect(h.logger.eventsOf('acp.session.grace_expired'), hasLength(1));
      expect(journalOf(sessionId), contains('"outcome":"cancelled"'));
    });
  });
}

/// Листинг хоста, чей `stat` ждёт [gate]: держит `session/load` в проверке
/// `cwd`, до перехода сессии к новому соединению.
final class _GatedListing implements ExecutionEnv, DirectoryListing {
  Completer<void>? gate;

  @override
  String get cwd => '/work/demo';

  @override
  Future<Result<FileStat, FileError>> stat(String path) async {
    await gate?.future;
    return Ok(FileStat(path: path, type: FileType.directory, size: 0));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError(invocation.memberName.toString());
}

/// Бросает на `subagent.replay_failed`: так сбой доходит до `session/load`.
final class _FailingReplayLogger implements Logger {
  _FailingReplayLogger(this._inner);

  final Logger _inner;

  @override
  bool isEnabled(LogLevel level) => _inner.isEnabled(level);

  @override
  void log(
    LogLevel level,
    String event, {
    Map<String, Object?> fields = const {},
    Object? error,
    StackTrace? stack,
  }) {
    if (event == 'subagent.replay_failed') {
      throw StateError('replay failed');
    }
    _inner.log(level, event, fields: fields, error: error, stack: stack);
  }
}
