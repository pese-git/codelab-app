import 'dart:async';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart'
    show JsonRpcNotification, JsonRpcResponse;
import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:test/test.dart';

import 'support/background_support.dart';
import 'support/client_channel.dart' show ClientFailure;
import 'support/server_harness.dart';

/// Расширение `background` на стороне агента (change
/// `stream-background-job-output`, итерация 1, задача 1.5; agent-acp-server
/// «Расширение background на стороне агента»; design.md D13, D14, D18).
///
/// Почему отдельный файл: проверяется контракт расширения на проводе —
/// согласование, привязка `_meta.codelab.background`, поток
/// `_codelab/background/output|exit` и запрос `_codelab/background/kill`.
/// Это не жизнь процесса относительно соединений (`background_jobs_test.dart`)
/// и не опрос терминала клиента (`background_terminal_test.dart`).
///
/// Как устроены тесты: сервер с `localEnv` и управляемым процессом
/// ([ControlledProcess]), время — `FakeClock` харнесса (объединение 50 мс идёт
/// по `Clock` агента), модель — сценарий. Всё наблюдаемое — кадры клиента,
/// контексты модели и журнал; классов расширения (отправитель потока, реестр)
/// тест не называет, поэтому красный прогон — отсутствие поведения, а не
/// ошибка компиляции.
///
/// Известные допущения: порядок «ответ на `_codelab/background/kill` → кадр
/// `exit`» не проверяется (design.md D14 называет оба события, но не порядок
/// между ними); `exit` ждётся по часам теста.
void main() {
  late ServerHarness h;

  tearDown(() => h.dispose());

  const outputMethod = '_codelab/background/output';
  const exitMethod = '_codelab/background/exit';
  const killMethod = '_codelab/background/kill';

  /// Запрос клиента, пока часы теста идут: ответ на остановку не зависит от
  /// часов, но отправитель потока ждёт их.
  Future<JsonRpcResponse> requestAdvancing(
    TestClient client,
    String method,
    Object? params,
  ) async {
    var done = false;
    final response = client.request(method, params).whenComplete(() {
      done = true;
    });
    await advanceUntil(h, () => done);
    return response;
  }

  group('согласование', () {
    test('ответ initialize несёт background {version: 1}, только если клиент '
        'объявил целое 1', () async {
      h = await ServerHarness.start();

      final agreed = await h.initialize(clientCapabilities: backgroundCaps);

      expect(codelabCapabilities(agreed)['background'], {'version': 1});
    });

    final disagreed = <String, Object?>{
      'version 1.0': capsWithBackground({'version': 1.0}),
      'version "1"': capsWithBackground({'version': '1'}),
      'ключа нет': plainCaps,
    };
    for (final MapEntry(key: name, value: caps) in disagreed.entries) {
      test('ключа в ответе нет: $name', () async {
        h = await ServerHarness.start();

        final response = await h.initialize(clientCapabilities: caps);

        expect(codelabCapabilities(response), isNot(contains('background')));
      });
    }
  });

  group('вывод локальной задачи клиенту', () {
    test('метка в финальном tool_call_update раньше первого output; output '
        'со смещениями 0 и 6; одно exit; ни одного terminal/*', () async {
      final env = ControlledBackgroundEnv();
      h = await ServerHarness.start(
        localEnv: (_) => env,
        steps: [startStep(), textStep('Started.')],
      );
      final (client, _) = await connectStamped(h);
      final sessionId = await newBypassSession(client);
      final jobId = await startJobOn(client, sessionId);

      env.process.emit('hello\n');
      await advanceUntil(
        h,
        () => notificationsOf(client.received, outputMethod).isNotEmpty,
      );
      await h.clock.elapse(const Duration(milliseconds: 100));
      env.process.emit('world\n');
      env.process.exit(0);
      await advanceUntil(
        h,
        () => notificationsOf(client.received, exitMethod).isNotEmpty,
      );

      expect(backgroundMeta(finalUpdateOf(client.received, 'call_1')), {
        'jobId': jobId,
        'kind': 'local',
      });
      final outputs = notificationsOf(client.received, outputMethod);
      expect([for (final o in outputs) o['offset']], [0, 6]);
      expect([for (final o in outputs) o['text']], ['hello\n', 'world\n']);
      for (final o in outputs) {
        expect(o['sessionId'], sessionId);
        expect(o['toolCallId'], 'call_1');
        expect(o['jobId'], jobId);
      }
      final exits = notificationsOf(client.received, exitMethod);
      expect(exits, hasLength(1));
      expect(exits.single['jobId'], jobId);
      expect(exits.single['toolCallId'], 'call_1');
      expect(exits.single['state'], 'exited');
      expect(exits.single['exitCode'], 0);
      expect(exits.single['outputBytes'], 12);
      // Порядок кадров: метка → output → exit (одна исходящая очередь, ACP-3).
      final frames = client.received;
      final labelIndex = frames.indexWhere(
        (f) =>
            f is JsonRpcNotification &&
            f.method == 'session/update' &&
            '${f.params}'.contains('completed') &&
            '${f.params}'.contains('call_1') &&
            '${f.params}'.contains('background'),
      );
      final firstOutput = indexOfNotification(frames, outputMethod, outputs[0]);
      final exitIndex = indexOfNotification(frames, exitMethod, exits.single);
      expect(labelIndex, greaterThanOrEqualTo(0));
      expect(firstOutput, greaterThan(labelIndex));
      expect(exitIndex, greaterThan(firstOutput));
      expect(clientSideRequests(frames), isEmpty);
    });
  });

  group('объединение и предел', () {
    test('200 КиБ за 10 мс: каждый output не больше 64 КиБ, между output не '
        'меньше 50 мс по часам теста, смещения подряд', () async {
      final env = ControlledBackgroundEnv();
      h = await ServerHarness.start(
        localEnv: (_) => env,
        steps: [startStep(), textStep('Started.')],
      );
      final (client, transport) = await connectStamped(h);
      final sessionId = await newBypassSession(client);
      await startJobOn(client, sessionId);

      final line = '${'x' * 1023}\n';
      for (var i = 0; i < 200; i++) {
        env.process.emit(line);
      }
      env.process.exit(0);
      await h.clock.elapse(const Duration(milliseconds: 10));
      // Шаг 1 мс: погрешность отметки времени кадра не больше шага.
      await advanceUntil(
        h,
        () => notificationsOf(client.received, exitMethod).isNotEmpty,
        step: const Duration(milliseconds: 1),
        maxSteps: 3000,
      );

      final outputs = [
        for (final s in transport.stamped)
          if (s.message case JsonRpcNotification(
            method: outputMethod,
            :final params,
          ))
            (at: s.at, params: params! as Map<String, Object?>),
      ];
      // 204 800 байт при 65 536 на уведомление — не меньше четырёх кусков.
      expect(outputs.length, greaterThanOrEqualTo(4));
      var expectedOffset = 0;
      for (final o in outputs) {
        final text = o.params['text']! as String;
        expect(text.length, lessThanOrEqualTo(64 * 1024));
        expect(o.params['offset'], expectedOffset);
        expectedOffset += text.length;
      }
      expect(expectedOffset, 200 * 1024);
      for (var i = 1; i < outputs.length; i++) {
        final gap = outputs[i].at.difference(outputs[i - 1].at);
        expect(
          gap,
          greaterThanOrEqualTo(const Duration(milliseconds: 49)),
          reason: 'output #$i пришёл через $gap после предыдущего',
        );
      }
    });
  });

  group('медленное соединение и вытеснение кольца', () {
    test('после вытеснения следующий output начинается с начала кольца, его '
        'offset больше уже отправленного; exit приходит', () async {
      final env = ControlledBackgroundEnv();
      h = await ServerHarness.start(
        localEnv: (_) => env,
        steps: [startStep(), textStep('Started.')],
      );
      final (client, _) = await connectStamped(h);
      final sessionId = await newBypassSession(client);
      await startJobOn(client, sessionId);

      int sentBytes() => [
        for (final o in notificationsOf(client.received, outputMethod))
          (o['text']! as String).length,
      ].fold(0, (a, b) => a + b);

      // 100 КиБ доставлены полностью: курсор отправителя — 102 400.
      final line = '${'y' * 1023}\n';
      for (var i = 0; i < 100; i++) {
        env.process.emit(line);
      }
      await advanceUntil(h, () => sentBytes() == 100 * 1024);
      expect(sentBytes(), 100 * 1024);
      final before = notificationsOf(client.received, outputMethod).length;

      // 3 МиБ быстрее, чем уходят уведомления; `jobs.buffer_bytes` — 1 МиБ.
      for (var i = 0; i < 3 * 1024; i++) {
        env.process.emit(line);
      }
      env.process.exit(0);
      await advanceUntil(
        h,
        () => notificationsOf(client.received, exitMethod).isNotEmpty,
      );

      const total = 100 * 1024 + 3 * 1024 * 1024;
      final outputs = notificationsOf(client.received, outputMethod);
      final after = outputs.skip(before).toList();
      expect(after, isNotEmpty);
      // Первый output после вытеснения — с начала кольца (последний МиБ).
      expect(after.first['offset'], total - 1024 * 1024);
      expect(
        after.first['offset']! as int,
        greaterThan(100 * 1024),
        reason: 'пропуск виден клиенту: offset больше суммы отправленного',
      );
      // Дальше без пропусков, и в уведомления ушло не больше кольца.
      var expectedOffset = after.first['offset']! as int;
      var afterBytes = 0;
      for (final o in after) {
        expect(o['offset'], expectedOffset);
        final length = (o['text']! as String).length;
        expectedOffset += length;
        afterBytes += length;
      }
      expect(expectedOffset, total);
      expect(afterBytes, lessThanOrEqualTo(1024 * 1024));
      final exits = notificationsOf(client.received, exitMethod);
      expect(exits, hasLength(1));
      expect(exits.single['outputBytes'], total);
    });
  });

  group('без согласования', () {
    test('ни одного _codelab/background/*, кадры без _meta.codelab.background, '
        'kill даёт -32601', () async {
      final env = ControlledBackgroundEnv();
      h = await ServerHarness.start(
        localEnv: (_) => env,
        steps: [startStep(), textStep('Started.')],
      );
      final (client, _) = await connectStamped(h, capabilities: plainCaps);
      final sessionId = await newBypassSession(client);
      final jobId = await startJobOn(client, sessionId);

      env.process.emit('hello\n');
      await advanceUntil(h, () => false, maxSteps: 30);
      env.process.exit(0);
      await advanceUntil(h, () => false, maxSteps: 30);

      expect(notificationsOf(client.received, outputMethod), isEmpty);
      expect(notificationsOf(client.received, exitMethod), isEmpty);
      for (final update in TestClient.updates(client.received)) {
        expect(backgroundMeta(update), isNull);
      }
      final response = await client.request(killMethod, {
        'sessionId': sessionId,
        'jobId': jobId,
      });
      expect(response.errorCode, -32601);
    });
  });

  group('остановка пользователем', () {
    test('kind: local: процесс остановлен, ответ {state: killed}, затем exit с '
        'killedBy: user; запись job killedBy: user; модель получает '
        'уведомление', () async {
      final env = ControlledBackgroundEnv();
      final contexts = <LlmContext>[];
      h = await ServerHarness.start(
        localEnv: (_) => env,
        provider: stagedModel([
          startStep,
          () => textStep('Started.'),
          () => textStep('Noted.'),
        ], contexts: contexts),
      );
      final (client, _) = await connectStamped(h);
      final sessionId = await newBypassSession(client);
      final jobId = await startJobOn(client, sessionId);
      env.process.emit('abc\n');
      await advanceUntil(
        h,
        () => notificationsOf(client.received, outputMethod).isNotEmpty,
      );

      final response = await requestAdvancing(client, killMethod, {
        'sessionId': sessionId,
        'jobId': jobId,
      });

      expect(response.error, isNull);
      expect(response.resultMap, {'state': 'killed'});
      expect(env.process.killCalls, 1);
      expect(env.process.isRunning, isFalse);
      await advanceUntil(
        h,
        () => notificationsOf(client.received, exitMethod).isNotEmpty,
      );
      final exits = notificationsOf(client.received, exitMethod);
      expect(exits, hasLength(1));
      expect(exits.single['state'], 'killed');
      expect(exits.single['killedBy'], 'user');
      expect(exits.single['jobId'], jobId);
      expect(exits.single['signal'], 'SIGTERM');
      // Итоговая запись job (agent-sessions «Остановка пользователем в
      // журнале»): killedBy user, без notice: false.
      final journal = await h.store.open(SessionId(sessionId));
      final finals = journal.records
          .whereType<JobRecord>()
          .where((r) => r.status == 'killed')
          .toList();
      expect(finals, hasLength(1));
      expect(finals.single.killedBy, 'user');
      expect(finals.single.notice, isNull);
      // Следующий ход получает уведомление об остановке пользователем.
      await promptOn(client, sessionId, 'Go on');
      expect(
        messagesText(contexts.last),
        contains('The background command was stopped by the user.'),
      );
    });

    test('kind: terminal (serve без localEnv): terminal/kill и один '
        'terminal/release, ответ {state: killed}, ни одного '
        '_codelab/background/output', () async {
      h = await ServerHarness.start(steps: [startStep(), textStep('Started.')]);
      final (client, _) = await connectStamped(h);
      final sessionId = await newBypassSession(client);
      var killed = false;
      client.handlers['terminal/create'] = (_) => {'terminalId': 'term_1'};
      client.handlers['terminal/output'] = (_) => {
        'output': 'ready\n',
        'truncated': false,
        if (killed) 'exitStatus': {'signal': 'SIGTERM'},
      };
      client.handlers['terminal/kill'] = (_) {
        killed = true;
        return <String, Object?>{};
      };
      client.handlers['terminal/release'] = (_) => <String, Object?>{};
      client.handlers['terminal/wait_for_exit'] = (_) =>
          throw const ClientFailure(-32603, 'not expected');
      final jobId = await startJobOn(client, sessionId);

      final response = await requestAdvancing(client, killMethod, {
        'sessionId': sessionId,
        'jobId': jobId,
      });

      expect(response.error, isNull);
      expect(response.resultMap, {'state': 'killed'});
      final terminal = [
        for (final method in clientSideRequests(client.received))
          if (method.startsWith('terminal/')) method,
      ];
      expect(terminal.where((m) => m == 'terminal/kill'), hasLength(1));
      expect(terminal.where((m) => m == 'terminal/release'), hasLength(1));
      expect(notificationsOf(client.received, outputMethod), isEmpty);
      expect(backgroundMeta(finalUpdateOf(client.received, 'call_1')), {
        'jobId': jobId,
        'kind': 'terminal',
      });
    });

    for (final (pending, agreed) in [
      (false, true),
      (true, true),
      (true, false),
    ]) {
      test(
        'terminal replay (pending: $pending, background: $agreed)',
        () async {
          h = await ServerHarness.start(
            steps: [
              if (pending)
                {
                  'reply': [
                    ...startStep()['reply'] as List,
                    ...startStep('call_2')['reply'] as List,
                  ],
                }
              else
                startStep(),
              textStep('Started.'),
            ],
          );
          final (client, _) = await connectStamped(h);
          final sessionId = pending
              ? (await client.request('session/new', {
                      'cwd': '/work/demo',
                      'mcpServers': [],
                    })).resultMap['sessionId']
                    as String
              : await newBypassSession(client);
          client.handlers['terminal/create'] = (_) => {'terminalId': 'term_1'};
          client.handlers['terminal/output'] = (_) => {
            'output': 'START535\nEND535\n',
            'truncated': false,
            'exitStatus': {'exitCode': 7},
          };
          client.handlers['terminal/release'] = (_) => <String, Object?>{};
          if (pending) {
            var requests = 0;
            client.handlers['session/request_permission'] = (_) =>
                ++requests == 1
                ? {
                    'outcome': {
                      'outcome': 'selected',
                      'optionId': 'allow_once',
                    },
                  }
                : Completer<Object?>().future;
            promptOn(client, sessionId, 'parallel').ignore();
            await advanceUntil(h, () => requests == 2);
            expect(requests, 2);
            await pumpEventQueue();
          } else {
            await startJobOn(client, sessionId);
          }
          await h.clock.elapse(const Duration(seconds: 5));
          await pumpEventQueue();
          expect(
            clientSideRequests(client.received),
            contains('terminal/release'),
          );
          if (pending) {
            await client.transport.close();
            await pumpEventQueue();
          }
          final (next, _) = await connectStamped(
            h,
            capabilities: agreed ? backgroundCaps : plainCaps,
          );
          final response = await next.request('session/load', {
            'sessionId': sessionId,
            'cwd': '/work/demo',
            'mcpServers': <Object?>[],
          });
          expect(response.error, isNull);
          final call = TestClient.updates(next.received).singleWhere(
            (u) =>
                u['sessionUpdate'] == 'tool_call' &&
                u['toolCallId'] == 'call_1',
          );
          if (!agreed) {
            expect(backgroundMeta(call), isNull);
            expect(call.toString(), isNot(contains('END535')));
            return;
          }
          expect(
            backgroundMeta(call)?['state'],
            'exited',
            reason: clientSideRequests(client.received).toString(),
          );
          final result =
              ((call['content']! as List).last as Map)['content'] as Map;
          expect(result['text'], startsWith('START535\nEND535\n'));
          expect(result['text'], endsWith('exit code 7]'));
          expect(
            clientSideRequests(next.received),
            isNot(contains('terminal/create')),
          );
        },
      );
    }

    test('повтор и гонка с job_kill: ответ {state: killed} без новых сигналов '
        'и записей job; killedBy остаётся model', () async {
      final env = ControlledBackgroundEnv();
      final contexts = <LlmContext>[];
      late String jobId;
      h = await ServerHarness.start(
        localEnv: (_) => env,
        provider: stagedModel([
          startStep,
          () => textStep('Started.'),
          () => toolStep('call_2', 'job_kill', {'id': jobId}),
          () => textStep('Stopped.'),
          () => textStep('Noted.'),
        ], contexts: contexts),
      );
      final (client, _) = await connectStamped(h);
      final sessionId = await newBypassSession(client);
      jobId = await startJobOn(client, sessionId);
      await promptOn(client, sessionId, 'Stop it');
      expect(env.process.killCalls, 1);
      final recordsBefore = (await h.store.open(
        SessionId(sessionId),
      )).records.whereType<JobRecord>().length;

      final response = await requestAdvancing(client, killMethod, {
        'sessionId': sessionId,
        'jobId': jobId,
      });

      expect(response.error, isNull);
      expect(response.resultMap, {'state': 'killed'});
      expect(env.process.killCalls, 1, reason: 'новых сигналов нет');
      final journal = await h.store.open(SessionId(sessionId));
      final jobRecords = journal.records.whereType<JobRecord>().toList();
      expect(jobRecords, hasLength(recordsBefore));
      expect(jobRecords.last.killedBy, 'model');
      await promptOn(client, sessionId, 'Go on');
      expect(
        messagesText(contexts.last),
        isNot(contains('stopped by the user')),
        reason: 'остановка модели не превращается в остановку пользователем',
      );
    });

    test('чужая сессия — -32002, неизвестная задача — -32602 с '
        'data.codelab.reason: unknownJob, неверная форма — -32602 без '
        'причины; задачи не остановлены', () async {
      final env = ControlledBackgroundEnv();
      h = await ServerHarness.start(
        localEnv: (_) => env,
        steps: [startStep(), textStep('Started.')],
      );
      final (owner, _) = await connectStamped(h);
      final sessionId = await newBypassSession(owner);
      final jobId = await startJobOn(owner, sessionId);
      // Соединение B согласовало background, но сессия к нему не привязана.
      final (other, _) = await connectStamped(h);

      final foreignSession = await other.request(killMethod, {
        'sessionId': sessionId,
        'jobId': jobId,
      });
      final unknownSession = await other.request(killMethod, {
        'sessionId': '01JB8Q2W6R9T3M5K7N1P4X8Z0D',
        'jobId': jobId,
      });
      final unknownJob = await owner.request(killMethod, {
        'sessionId': sessionId,
        'jobId': 'job_zzzzzzzz',
      });
      final badForm = await owner.request(killMethod, {
        'sessionId': sessionId,
        'jobId': 42,
      });

      expect(foreignSession.errorCode, -32002);
      expect(unknownSession.errorCode, -32002);
      expect(unknownJob.errorCode, -32602);
      expect(unknownJob.error!.data, {
        'codelab': {'reason': 'unknownJob'},
      });
      expect(badForm.errorCode, -32602);
      expect(badForm.error!.data, isNot(contains('unknownJob')));
      expect(env.process.killCalls, 0);
      expect(env.process.isRunning, isTrue);
    });

    test('соединение владеет сессиями X и Y: kill с sessionId Y и jobId из X — '
        '-32602 unknownJob, задача X жива', () async {
      final env = ControlledBackgroundEnv();
      h = await ServerHarness.start(
        localEnv: (_) => env,
        steps: [startStep(), textStep('Started.')],
      );
      final (client, _) = await connectStamped(h);
      final sessionX = await newBypassSession(client);
      final jobX = await startJobOn(client, sessionX);
      final sessionY = await newBypassSession(client);

      final response = await client.request(killMethod, {
        'sessionId': sessionY,
        'jobId': jobX,
      });

      expect(response.errorCode, -32602);
      expect(response.error!.data, {
        'codelab': {'reason': 'unknownJob'},
      });
      expect(env.process.killCalls, 0);
      expect(env.process.isRunning, isTrue);
    });

    test(
      'kill по задаче, забытой менеджером (завершённых в памяти больше 32): '
      '-32602 unknownJob, лог unknown_job, процессы не тронуты '
      '(bound-background-job-memory, D3; «Остановка забытой задачи»)',
      () async {
        final env = ControlledBackgroundEnv();
        const total = 34;
        h = await ServerHarness.start(
          localEnv: (_) => env,
          steps: [
            for (var i = 1; i <= total; i++) ...[
              startStep('call_$i'),
              textStep('Started $i.'),
            ],
          ],
        );
        final (client, _) = await connectStamped(h);
        final sessionId = await newBypassSession(client);
        final jobIds = <String>[];
        for (var i = 1; i <= total; i++) {
          jobIds.add(
            await startJobOn(client, sessionId, toolCallId: 'call_$i'),
          );
          // Выход подтверждается следующим ходом: уведомление доходит до модели
          // и менеджер может забыть самую раннюю задачу.
          env.processes.last.exit(0);
          await advanceUntil(
            h,
            () => notificationsOf(client.received, exitMethod).length >= i,
          );
        }
        // Число kill до запроса: забытая задача его менять не должна.
        final killsBefore = env.processes.fold<int>(
          0,
          (n, p) => n + p.killCalls,
        );

        final response = await client.request(killMethod, {
          'sessionId': sessionId,
          'jobId': jobIds.first,
        });

        expect(response.errorCode, -32602);
        expect(response.error!.data, {
          'codelab': {'reason': 'unknownJob'},
        });
        final logs = h.logger.eventsOf('acp.background.kill_rejected');
        expect(logs.last.fields['reason'], 'unknown_job');
        expect(
          env.processes.fold<int>(0, (n, p) => n + p.killCalls),
          killsBefore,
        );
      },
    );
  });
}
