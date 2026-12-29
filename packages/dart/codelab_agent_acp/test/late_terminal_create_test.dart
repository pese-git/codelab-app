import 'dart:async';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart'
    show JsonRpcError, JsonRpcMessage, JsonRpcRequest;
import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:test/test.dart';

import 'support/client_channel.dart';
import 'support/server_harness.dart';

/// Поздний ответ на брошенный `terminal/create` (change
/// `handle-late-terminal-create`, задачи 2.2 и 2.3; spec «Поздний ответ на
/// terminal/create»; design.md D1–D4, D7, D9).
///
/// Почему: агент перестаёт ждать `terminal/create` по таймауту (30 с) или
/// отмене хода, а клиент всё же создаёт терминал и отвечает позже. Без учёта
/// брошенных запросов `terminalId` теряется, и команда модели живёт у
/// пользователя без владельца; ACP требует `terminal/release`
/// (`docs/protocols/acp/protocol/10-Terminal.md`).
///
/// Время — `FakeClock`, соединение — `InProcessAcpLink`: ожидание 30 с
/// реального времени недопустимо (design.md, «Затронутые пакеты и граф»).
void main() {
  const secret = 's3cr3t-token-value';
  const command = 'run-the-marker-command';
  const workDir = '/work/marker-cwd';

  Future<void> settle() async {
    for (var i = 0; i < 20; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  List<JsonRpcRequest> sent(ClientChannel ch, String method) => [
    for (final r in ch.client.requests)
      if (r.method == method) r,
  ];

  Map<String, Object?> fieldsOf(ClientChannel ch, String event) =>
      ch.logger.eventsOf(event).single.fields;

  /// `exec` с секретом в `env`; запрос `terminal/create` держится без ответа.
  Future<(Future<Result<ExecResult, ExecError>>, JsonRpcRequest)> startExec(
    ClientChannel ch, {
    CancelToken? cancel,
  }) async {
    final result = ch
        .env(cwd: workDir)
        .exec(
          command,
          ExecOptions(cwd: workDir, env: {'API_TOKEN': secret}, cancel: cancel),
        );
    final create = await ch.client.arrival('terminal/create');
    return (result, create);
  }

  /// Ответы клиента на `release` и прочие шаги, `create` придержан тестом.
  void serveReleases(ClientChannel ch) {
    ch.client.handlers['terminal/release'] = (_) => <String, Object?>{};
  }

  group('брошенный terminal/create (ClientChannel + exec)', () {
    test('поздний terminalId после таймаута: один release без kill, '
        'acp.terminal.late_create, без acp.frame.bad', () async {
      final ch = await ClientChannel.open();
      serveReleases(ch);
      final (result, create) = await startExec(ch);

      await ch.clock.elapse(const Duration(seconds: 30));
      expect(
        await result,
        isA<Err<ExecResult, ExecError>>()
            .having((r) => r.error.code, 'code', ExecErrorCode.spawnFailed)
            .having((r) => r.error.message, 'message', contains('timed out')),
      );
      await ch.client.respond(create, {'terminalId': 'term_late'});
      await settle();

      expect(ch.client.methods, ['terminal/create', 'terminal/release']);
      expect(sent(ch, 'terminal/kill'), isEmpty);
      expect(ch.client.paramsOf('terminal/release'), {
        'sessionId': 'sess_1',
        'terminalId': 'term_late',
      });
      expect(fieldsOf(ch, 'acp.terminal.late_create'), {
        'session_id': 'sess_1',
        'request_id': 'term-1',
        'terminal_id': matches(r'^terminal-[0-9]+$'),
        'outcome': 'release',
      });
      expect(ch.logger.eventsOf('acp.frame.bad'), isEmpty);
    });

    test('незнакомое поле в позднем ответе не мешает освободить '
        'терминал', () async {
      final ch = await ClientChannel.open();
      serveReleases(ch);
      final (result, create) = await startExec(ch);
      await ch.clock.elapse(const Duration(seconds: 30));
      await result;

      await ch.client.respond(create, {'terminalId': 'term_late', 'pid': 42});
      await settle();

      expect(ch.client.paramsOf('terminal/release')['terminalId'], 'term_late');
    });

    test('поздний terminalId после отмены хода: aborted и release', () async {
      final ch = await ClientChannel.open();
      serveReleases(ch);
      final cancel = CancelTokenSource();
      final (result, create) = await startExec(ch, cancel: cancel.token);

      cancel.cancel();
      expect(
        await result,
        isA<Err<ExecResult, ExecError>>().having(
          (r) => r.error.code,
          'code',
          ExecErrorCode.aborted,
        ),
      );
      await ch.client.respond(create, {'terminalId': 'term_late'});
      await settle();

      expect(ch.client.methods, ['terminal/create', 'terminal/release']);
      expect(ch.client.paramsOf('terminal/release')['terminalId'], 'term_late');
      expect(ch.logger.eventsOf('acp.frame.bad'), isEmpty);
    });

    test('поздняя ошибка на terminal/create: кадров terminal/* нет, '
        'outcome rejected', () async {
      final ch = await ClientChannel.open();
      final (result, create) = await startExec(ch);
      await ch.clock.elapse(const Duration(seconds: 30));
      await result;

      await ch.client.respondError(create, -32603, 'cannot spawn');
      await settle();

      expect(ch.client.methods, ['terminal/create']);
      expect(fieldsOf(ch, 'acp.terminal.late_create'), {
        'session_id': 'sess_1',
        'request_id': 'term-1',
        'outcome': 'rejected',
        'code': -32603,
      });
      expect(ch.logger.eventsOf('acp.frame.bad'), isEmpty);
    });

    test('поздний ответ без terminalId: malformed, кадров нет, следующий '
        'exec проходит', () async {
      final ch = await ClientChannel.open();
      final (result, create) = await startExec(ch);
      await ch.clock.elapse(const Duration(seconds: 30));
      await result;

      await ch.client.respond(create, <String, Object?>{});
      await settle();

      expect(ch.client.methods, ['terminal/create']);
      expect(fieldsOf(ch, 'acp.terminal.late_create')['outcome'], 'malformed');
      ch.client.serveTerminals();
      final next = await ch
          .env(cwd: workDir)
          .exec('true', ExecOptions(cwd: workDir));
      expect(next, isA<Ok<ExecResult, ExecError>>());
    });

    test('повторный поздний ответ: release один, второй ответ — '
        'acp.frame.bad', () async {
      final ch = await ClientChannel.open();
      serveReleases(ch);
      final (result, create) = await startExec(ch);
      await ch.clock.elapse(const Duration(seconds: 30));
      await result;

      await ch.client.respond(create, {'terminalId': 'term_late'});
      await settle();
      await ch.client.respond(create, {'terminalId': 'term_late'});
      await settle();

      expect(sent(ch, 'terminal/release'), hasLength(1));
      expect(ch.logger.eventsOf('acp.terminal.late_create'), hasLength(1));
      expect(
        ch.logger.eventsOf('acp.frame.bad').single.fields['reason'],
        'unknown response id',
      );
    });

    test('ответ за миг до таймаута: обычный путь, release один', () async {
      final ch = await ClientChannel.open();
      ch.client.serveTerminals();
      ch.client.handlers.remove('terminal/create');
      final (result, create) = await startExec(ch);

      await ch.clock.elapse(const Duration(seconds: 29));
      await ch.client.respond(create, {'terminalId': 'term_1'});
      expect(await result, isA<Ok<ExecResult, ExecError>>());
      await ch.clock.elapse(const Duration(seconds: 5));
      await settle();

      expect(sent(ch, 'terminal/release'), hasLength(1));
      expect(ch.logger.eventsOf('acp.terminal.late_create'), isEmpty);
      expect(ch.logger.eventsOf('acp.frame.bad'), isEmpty);
    });

    test('поздний release без ответа: через 10 с '
        'acp.terminal.release_failed', () async {
      final ch = await ClientChannel.open();
      final (result, create) = await startExec(ch);
      await ch.clock.elapse(const Duration(seconds: 30));
      await result;

      await ch.client.respond(create, {'terminalId': 'term_late'});
      await settle();
      expect(ch.logger.eventsOf('acp.terminal.release_failed'), isEmpty);
      await ch.clock.elapse(const Duration(seconds: 10));
      await settle();

      expect(sent(ch, 'terminal/release'), hasLength(1));
      final failed = fieldsOf(ch, 'acp.terminal.release_failed');
      expect(failed['session_id'], 'sess_1');
      expect(failed['terminal_id'], matches(r'^terminal-[0-9]+$'));
    });

    test('разрыв соединения до ответа очищает учёт: нет release и '
        'late_create', () async {
      final ch = await ClientChannel.open();
      final (result, _) = await startExec(ch);
      await ch.clock.elapse(const Duration(seconds: 30));
      await result;

      await ch.client.close();
      await settle();

      expect(ch.client.methods, ['terminal/create']);
      expect(ch.logger.eventsOf('acp.terminal.late_create'), isEmpty);
    });

    test('предел 64: самый старый запрос вытеснен с outcome evicted, '
        'остальные освобождаются', () async {
      final ch = await ClientChannel.open();
      serveReleases(ch);
      final env = ch.env(cwd: workDir);
      final results = [
        for (var i = 0; i < 65; i++)
          env.exec(command, ExecOptions(cwd: workDir)),
      ];
      await settle();
      final creates = sent(ch, 'terminal/create');
      expect(creates, hasLength(65));

      await ch.clock.elapse(const Duration(seconds: 30));
      await Future.wait(results);
      expect(fieldsOf(ch, 'acp.terminal.late_create'), {
        'session_id': 'sess_1',
        'request_id': 'term-1',
        'outcome': 'evicted',
      });

      await ch.client.respond(creates.first, {'terminalId': 'term_evicted'});
      await settle();
      expect(sent(ch, 'terminal/release'), isEmpty);
      expect(ch.logger.eventsOf('acp.frame.bad'), hasLength(1));

      for (final create in creates.skip(1)) {
        await ch.client.respond(create, {'terminalId': 'late-${create.id}'});
      }
      await settle();
      expect(sent(ch, 'terminal/release'), hasLength(64));
      expect(ch.logger.eventsOf('acp.frame.bad'), hasLength(1));
    });

    test('секреты брошенного запроса не попадают в лог', () async {
      final ch = await ClientChannel.open();
      ch.client.handlers['terminal/release'] = (_) => throw const ClientFailure(
        -32603,
        'failed: $command $secret $workDir',
      );
      final (result, create) = await startExec(ch);
      await ch.clock.elapse(const Duration(seconds: 30));
      await result;

      await ch.client.respond(create, {'terminalId': 'term-$secret'});
      await settle();

      expect(ch.logger.eventsOf('acp.terminal.late_create'), isNotEmpty);
      expect(ch.logger.eventsOf('acp.terminal.release_failed'), isNotEmpty);
      expect(
        ch.client.paramsOf('terminal/release')['terminalId'],
        'term-$secret',
      );
      expect(
        fieldsOf(ch, 'acp.terminal.release_failed')['terminal_id'],
        fieldsOf(ch, 'acp.terminal.late_create')['terminal_id'],
      );
      for (final record in ch.logger.records) {
        if (!record.event.startsWith('acp.terminal.')) {
          continue;
        }
        final dump = '${record.event} ${record.fields} ${record.error}';
        expect(dump, isNot(contains(secret)));
        expect(dump, isNot(contains(command)));
        expect(dump, isNot(contains(workDir)));
      }
    });
  });

  group('сервер (ServerHarness)', () {
    late ServerHarness h;

    tearDown(() => h.dispose());

    Future<JsonRpcRequest> nextRequest(String method) async {
      while (true) {
        final frame = await h.client.next();
        if (frame case JsonRpcRequest(method: final m) when m == method) {
          return frame;
        }
      }
    }

    test('сессия агента закрыта до позднего ответа: release уходит с '
        'sessionId сессии, ошибка клиента — release_failed', () async {
      h = await ServerHarness.start(
        steps: [
          {
            'reply': [
              {
                'toolCall': {
                  'id': 'call_1',
                  'name': 'exec',
                  'arguments': {'command': 'sleep 60'},
                },
              },
            ],
          },
        ],
      );
      await h.initialize(
        clientCapabilities: {
          'fs': {'readTextFile': true, 'writeTextFile': true},
          'terminal': true,
          '_meta': {
            'codelab': {
              'sessionActions': {'version': 1},
            },
          },
        },
      );
      final sessionId = await h.newSession();
      h.client.handlers['session/request_permission'] = (_) => {
        'outcome': {'outcome': 'selected', 'optionId': 'allow_once'},
      };

      final turn = h.prompt(sessionId, 'Sleep');
      final create = await nextRequest('terminal/create');
      await h.client.notify('session/cancel', {'sessionId': sessionId});
      expect((await turn).resultMap, {'stopReason': 'cancelled'});
      // Сессия закрыта и стёрта; соединение живо.
      final deleted = await h.client.request('_codelab/session/delete', {
        'sessionId': sessionId,
        'cwd': '/work/demo',
      });
      expect(deleted.error, isNull);

      await h.client.respond(create, {'terminalId': 'term_late'});
      final release = await nextRequest('terminal/release');

      expect(release.params, {
        'sessionId': sessionId,
        'terminalId': 'term_late',
      });
      await h.client.raw(
        JsonRpcMessage.response(
          id: release.id,
          error: const JsonRpcError(code: -32603, message: 'unknown session'),
        ),
      );
      await pumpEventQueue();
      final failed = h.logger.eventsOf('acp.terminal.release_failed').single;
      expect(failed.fields['terminal_id'], matches(r'^terminal-[0-9]+$'));
      expect(h.logger.eventsOf('acp.frame.bad'), isEmpty);
    });
  });
}
