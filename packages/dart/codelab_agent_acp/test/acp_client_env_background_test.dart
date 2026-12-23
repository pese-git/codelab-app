import 'dart:async';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart' hide SessionId;
import 'package:codelab_agent_acp/codelab_agent_acp.dart';
import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_core/testing.dart';
import 'package:test/test.dart';

import 'support/client_channel.dart';

/// Фоновые задачи в env клиента ACP: `terminal/*` как `BackgroundShell`
/// (change `add-background-jobs`, задача 3.2; agent-acp-server «Фоновые
/// команды через терминал клиента», сценарии «Выход через exitStatus»,
/// «Потерянный вывод клиента»; design.md D3, D15; JOB-8, ENV-7).
///
/// Почему отдельный файл: `acp_client_env_test.dart` проверяет обычный `exec`
/// (`terminal/create` → `wait_for_exit` → `output` → `release`), а у фона
/// другой порядок кадров: без `wait_for_exit`, с опросом `terminal/output` по
/// таймеру `Clock` и разрывом соединения как отдельным исходом `lost`.
///
/// Как устроены тесты: env получает запросы через `ClientChannel` (агентский
/// конец без сервера, fake-клиент на другом), а потребителем процесса служит
/// настоящий `JobManager` ядра с тем же `FakeClock` и логгером. Так проверка
/// идёт по наблюдаемому — снимкам задач и кадрам клиента; способ, которым
/// процесс сообщает менеджеру `lost`, тест не фиксирует (контракт —
/// `ExecExit.lost()`, D15.2). Env с возможностью — `AcpClientBackgroundEnv`
/// (D15.1), его даёт `ClientChannel.backgroundEnv` ([shellOf]).
///
/// Период опроса — умолчание `jobs.poll_interval` (5 с, D12).
void main() {
  late ClientChannel ch;
  late JobManager jobs;

  /// Умолчание `jobs.poll_interval` (design.md D12, `17-9-background-commands.md`
  /// §17.12).
  const poll = Duration(seconds: 5);

  /// Лимит вывода терминала: `jobs.buffer_bytes` приходит в
  /// `BackgroundExecOptions.outputByteLimit` (D15).
  const byteLimit = 65536;

  setUp(() async {
    ch = await ClientChannel.open();
    jobs = JobManager(
      clock: ch.clock,
      ids: SequentialIdGenerator(),
      logger: ch.logger,
    );
  });

  /// Env клиента ACP как `BackgroundShell` — `AcpClientBackgroundEnv`
  /// (D15.1) из фабрики `ClientChannel.backgroundEnv`.
  BackgroundShell shellOf(ClientChannel channel) => channel.backgroundEnv();

  /// Запуск `sleep 600` и регистрация в менеджере. Возвращает id задачи и
  /// id терминала, который выдал клиент.
  Future<({JobId id, List<String> embedded})> startJob() async {
    final embedded = <String>[];
    final spawned = await shellOf(ch).spawn(
      'sleep 600',
      BackgroundExecOptions(
        cwd: '/work',
        outputByteLimit: byteLimit,
        onTerminal: embedded.add,
      ),
    );
    final process = switch (spawned) {
      Ok(:final value) => value,
      Err(:final error) => fail('spawn failed: $error'),
    };
    final started = await jobs.start(
      JobSpec(
        toolCallId: 'call_1',
        command: 'sleep 600',
        cwd: '/work',
        maxDuration: const Duration(hours: 1),
      ),
      process,
    );
    final id = switch (started) {
      Ok(:final value) => value.id,
      Err(:final error) => fail('start failed: $error'),
    };
    return (id: id, embedded: embedded);
  }

  /// Ответы клиента: терминал `term_1`, вывод и выход задаёт [output].
  /// `terminal/wait_for_exit` отвечает кодом 0, чтобы нарушение D15 было
  /// видно в списке запросов, а не зависанием теста.
  void serve({
    FutureOr<Object?> Function(JsonRpcRequest request)? output,
    FutureOr<Object?> Function(JsonRpcRequest request)? kill,
  }) {
    final handlers = ch.client.handlers;
    handlers[terminalCreateMethod] = (_) => {'terminalId': 'term_1'};
    handlers[terminalOutputMethod] =
        output ?? (_) => {'output': '', 'truncated': false};
    handlers[terminalWaitForExitMethod] = (_) => {'exitCode': 0};
    handlers[terminalKillMethod] = kill ?? (_) => <String, Object?>{};
    handlers[terminalReleaseMethod] = (_) => <String, Object?>{};
  }

  /// Дать завершиться цепочке запрос → ответ → реакция менеджера.
  Future<void> settle() async {
    for (var i = 0; i < 5; i++) {
      await pumpEventQueue();
    }
  }

  int count(String method) =>
      ch.client.methods.where((m) => m == method).length;

  group('запуск', () {
    test('spawn is terminal/create with the shell, byte limit and cwd, the '
        'terminal is embedded and wait_for_exit is never sent', () async {
      serve();

      final job = await startJob();
      await ch.clock.elapse(poll);
      await settle();

      expect(ch.client.paramsOf(terminalCreateMethod), {
        'sessionId': 'sess_1',
        'command': '/bin/sh',
        'args': ['-c', 'sleep 600'],
        'env': <Object?>[],
        'cwd': '/work',
        'outputByteLimit': byteLimit,
      });
      expect(job.embedded, ['term_1']);
      // Опрос идёт, а ожидание выхода не вешается на часы (D15).
      expect(count(terminalOutputMethod), greaterThanOrEqualTo(1));
      expect(count(terminalWaitForExitMethod), 0);
    });
  });

  test(
    'поздний ответ на terminal/create после таймаута: spawnFailed, '
    'терминал освобождён, поток снят (handle-late-terminal-create, D8)',
    () async {
      ch = await ClientChannel.open(
        capabilities: const ClientCapabilities(
          terminal: true,
          meta: {
            'codelab': {
              'terminalEvents': {'version': 1},
            },
          },
        ),
      );
      serve();
      ch.client.handlers.remove(terminalCreateMethod);
      final spawned = shellOf(ch).spawn(
        'sleep 600',
        BackgroundExecOptions(cwd: '/work', outputByteLimit: byteLimit),
      );
      final create = await ch.client.arrival(terminalCreateMethod);
      expect(ch.requests.streams.length, 1);
      await ch.clock.elapse(const Duration(seconds: 30));
      expect(
        await spawned,
        isA<Err<BackgroundProcess, ExecError>>().having(
          (r) => r.error.code,
          'code',
          ExecErrorCode.spawnFailed,
        ),
      );

      expect(ch.requests.streams.length, 0);

      // Сессию подхватило другое соединение: release уходит по прежнему (D1).
      final other = await ClientChannel.open();
      ch.link.requests = other.requests;
      await ch.client.respond(create, {'terminalId': 'term_late'});
      await settle();

      expect(ch.client.methods, [terminalCreateMethod, terminalReleaseMethod]);
      expect(
        ch.client.paramsOf(terminalReleaseMethod)['terminalId'],
        'term_late',
      );
      expect(other.client.methods, isEmpty);
    },
  );

  group('выход через exitStatus', () {
    test('exitStatus in terminal/output settles the job as exited with the '
        'code, release goes once, one notice is queued', () async {
      var polls = 0;
      serve(
        output: (_) {
          polls++;
          return polls == 1
              ? {'output': 'ready\n', 'truncated': false}
              : {
                  'output': 'ready\nbye\n',
                  'truncated': false,
                  'exitStatus': {'exitCode': 0},
                };
        },
      );
      final job = await startJob();

      await ch.clock.elapse(poll);
      await settle();
      expect(jobs.lookup(job.id)!.state, JobState.running);

      await ch.clock.elapse(poll);
      await settle();

      final snapshot = jobs.lookup(job.id)!;
      expect(snapshot.state, JobState.exited);
      expect(snapshot.exitCode, 0);
      expect(count(terminalReleaseMethod), 1);
      expect(count(terminalWaitForExitMethod), 0);
      expect(jobs.pendingNotices, hasLength(1));
      expect((await jobs.read(job.id)).text, 'ready\nbye\n');
    });
  });

  group('вывод', () {
    test('a truncated answer whose tail holds the anchor appends only the '
        'new part, without a note and without job.output_gap', () async {
      var polls = 0;
      serve(
        output: (_) => ++polls == 1
            ? {'output': 'first\n', 'truncated': false}
            // Клиент отбросил начало вывода, но якорь (весь первый вывод,
            // он короче 4096 байт) остался в хвосте целиком: приращение —
            // всё после якоря (D15.3, §17.9.8). Якорь целиком — потому что
            // зеркало ищет его вхождение, а не перекрытие суффикса.
            : {'output': 'first\nsecond\n', 'truncated': true},
      );
      final job = await startJob();

      await ch.clock.elapse(poll);
      await settle();
      await ch.clock.elapse(poll);
      await settle();

      expect((await jobs.read(job.id)).text, 'first\nsecond\n');
      expect(ch.logger.eventsOf('job.output_gap'), isEmpty);
    });

    test('a truncated answer without the anchor adds the dropped-output note '
        'and logs job.output_gap', () async {
      var polls = 0;
      serve(
        output: (_) => ++polls == 1
            ? {'output': 'first\n', 'truncated': false}
            : {'output': 'tail only\n', 'truncated': true},
      );
      final job = await startJob();

      await ch.clock.elapse(poll);
      await settle();
      await ch.clock.elapse(poll);
      await settle();

      final text = (await jobs.read(job.id)).text;
      expect(
        text,
        contains(
          '[Note: some output was dropped by the client terminal before this '
          'point.]',
        ),
      );
      expect(text, contains('tail only'));
      expect(ch.logger.eventsOf('job.output_gap'), isNotEmpty);
    });

    test('job_output reads fresh output at once, without waiting for the '
        'poll timer', () async {
      var output = '';
      serve(output: (_) => {'output': output, 'truncated': false});
      final job = await startJob();
      await ch.clock.elapse(poll);
      await settle();

      output = 'new line\n';
      final read = await jobs.read(job.id);

      expect(read.text, 'new line\n');
    });
  });

  group('ошибка опроса без разрыва', () {
    test('a JSON-RPC error of terminal/output keeps the job running and the '
        'next poll goes on, no release', () async {
      var polls = 0;
      serve(
        output: (_) {
          polls++;
          if (polls == 1) {
            throw const ClientFailure(-32603, 'boom');
          }
          return {'output': 'back\n', 'truncated': false};
        },
      );
      final job = await startJob();

      await ch.clock.elapse(poll);
      await settle();
      expect(jobs.lookup(job.id)!.state, JobState.running);
      expect(count(terminalReleaseMethod), 0);

      await ch.clock.elapse(poll);
      await settle();
      expect(jobs.lookup(job.id)!.state, JobState.running);
      expect((await jobs.read(job.id)).text, 'back\n');
    });

    test('a timeout of terminal/output keeps the job running and the next '
        'poll goes on', () async {
      serve();
      final job = await startJob();
      // Клиент молчит: запрос ждёт ответа, пока не истечёт срок §13.9.
      ch.client.handlers.remove(terminalOutputMethod);

      await ch.clock.elapse(poll);
      await settle();
      await ch.clock.elapse(const AcpTimeouts().terminalOutput);
      await settle();
      expect(jobs.lookup(job.id)!.state, JobState.running);
      expect(count(terminalReleaseMethod), 0);

      ch.client.handlers[terminalOutputMethod] = (_) => {
        'output': 'alive\n',
        'truncated': false,
      };
      await ch.clock.elapse(poll);
      await settle();
      expect((await jobs.read(job.id)).text, 'alive\n');
      expect(jobs.lookup(job.id)!.state, JobState.running);
    });
  });

  group('остановка и release', () {
    test('job_kill goes terminal/kill, then the final terminal/output, then '
        'one terminal/release', () async {
      serve();
      final job = await startJob();
      final before = ch.client.methods.length;

      final killed = await jobs.kill(job.id, JobKillReason.model);

      expect(killed.state, JobState.killed);
      // Порядок кадров `job_kill` у работающей задачи (D15.3): внеочередной
      // опрос → kill → финальный опрос → release.
      expect(ch.client.methods.skip(before).toList(), [
        terminalOutputMethod,
        terminalKillMethod,
        terminalOutputMethod,
        terminalReleaseMethod,
      ]);
      expect(count(terminalReleaseMethod), 1);
      // Повторная остановка и закрытие сессии второго release не шлют.
      await jobs.kill(job.id, JobKillReason.model);
      await jobs.closeAll();
      expect(count(terminalReleaseMethod), 1);
    });

    test('the process exited after the last poll: the out-of-turn poll before '
        'job_kill shows exited with the code, no terminal/kill, state is not '
        'killed (D15.3)', () async {
      var polls = 0;
      serve(
        output: (_) => ++polls == 1
            ? {'output': 'ready\n', 'truncated': false}
            : {
                'output': 'ready\nbye\n',
                'truncated': false,
                'exitStatus': {'exitCode': 3},
              },
      );
      final job = await startJob();
      await ch.clock.elapse(poll);
      await settle();
      expect(jobs.lookup(job.id)!.state, JobState.running);
      final before = ch.client.methods.length;

      final result = await jobs.kill(job.id, JobKillReason.model);

      expect(result.state, JobState.exited);
      expect(result.exitCode, 3);
      // Остановки нет: после внеочередного опроса идёт только release.
      expect(ch.client.methods.skip(before).toList(), [
        terminalOutputMethod,
        terminalReleaseMethod,
      ]);
      expect(count(terminalKillMethod), 0);
      expect((await jobs.read(job.id)).text, 'ready\nbye\n');
    });

    test('an error of the out-of-turn poll does not stop job_kill: kill, '
        'final output and release still go (D15.3)', () async {
      var polls = 0;
      serve(
        output: (_) {
          // Опрос по таймеру отвечает, внеочередной перед kill — ошибкой.
          if (++polls == 2) {
            throw const ClientFailure(-32603, 'busy');
          }
          return {'output': '', 'truncated': false};
        },
      );
      final job = await startJob();
      await ch.clock.elapse(poll);
      await settle();
      final before = ch.client.methods.length;

      final result = await jobs.kill(job.id, JobKillReason.model);

      expect(result.state, JobState.killed);
      expect(ch.client.methods.skip(before).toList(), [
        terminalOutputMethod,
        terminalKillMethod,
        terminalOutputMethod,
        terminalReleaseMethod,
      ]);
    });

    test('release goes exactly once even if terminal/kill and the final '
        'output fail', () async {
      var polls = 0;
      serve(
        kill: (_) => throw const ClientFailure(-32603, 'cannot kill'),
        output: (_) {
          // Первый опрос (после запуска) отвечает; финальный после kill —
          // ошибкой клиента.
          if (++polls > 1) {
            throw const ClientFailure(-32603, 'gone');
          }
          return {'output': '', 'truncated': false};
        },
      );
      final job = await startJob();
      await ch.clock.elapse(poll);
      await settle();

      await jobs.kill(job.id, JobKillReason.model);
      await jobs.closeAll();

      expect(count(terminalReleaseMethod), 1);
    });

    test('closing the session releases the running terminal once', () async {
      serve();
      await startJob();

      await jobs.closeAll();
      await jobs.closeAll();

      expect(count(terminalKillMethod), 1);
      expect(count(terminalReleaseMethod), 1);
    });
  });

  group('разрыв соединения', () {
    test('the client disconnect turns the job into lost, a notice is queued '
        'and no terminal/* goes out afterwards', () async {
      serve();
      final job = await startJob();
      await ch.clock.elapse(poll);
      await settle();
      final before = ch.client.methods.length;

      await ch.client.close();
      await settle();

      // Разрыв — сразу `lost`, не ждём следующего опроса (D15).
      expect(jobs.lookup(job.id)!.state.name, 'lost');
      expect(jobs.pendingNotices, hasLength(1));
      expect(jobs.pendingNotices.single.job.state.name, 'lost');
      // Ни опрос по таймеру, ни остановка не шлют запросов по этому
      // терминалу: отправлять некуда, клиент освободит терминал сам.
      await ch.clock.elapse(const Duration(seconds: 60));
      await settle();
      expect(ch.client.methods.length, before);
      expect(count(terminalReleaseMethod), 0);
    });

    test('lost: the session closing without a connection neither sends '
        'terminal/* nor turns the job into killed', () async {
      serve();
      final job = await startJob();
      await ch.client.close();
      await settle();
      final before = ch.client.methods.length;

      // Снимок берётся до `closeAll`: закрытие сессии отпускает менеджер, и
      // после него `lookup` даёт `null` (bound-background-job-memory, D3).
      final lostBefore = jobs.lookup(job.id)!.state.name;
      await jobs.closeAll();

      expect(lostBefore, 'lost');
      expect(ch.client.methods.length, before);
      expect(count(terminalKillMethod), 0);
      expect(count(terminalReleaseMethod), 0);
    });
  });
  group('release (bound-background-job-memory, D6)', () {
    test('после terminal/release процесс с опросом завершает exited пустым '
        'ExecExit: подписка на разрыв не держит менеджер и закрытую сессию '
        'до разрыва соединения', () async {
      serve();
      final spawned = await shellOf(ch).spawn(
        'sleep 600',
        BackgroundExecOptions(cwd: '/work', outputByteLimit: byteLimit),
      );
      final process = switch (spawned) {
        Ok(:final value) => value,
        Err(:final error) => fail('spawn failed: $error'),
      };
      ExecExit? exit;
      unawaited(process.exited.then((value) => exit = value));
      await settle();
      expect(exit, isNull, reason: 'до release процесс работает');

      await process.release();
      await settle();

      expect(count(terminalReleaseMethod), 1);
      expect(exit, isNotNull, reason: 'exited завершён после release');
      expect(exit!.exitCode, isNull);
      expect(exit!.signal, isNull);
      expect(exit!.lost, isFalse, reason: 'это не потеря соединения');
    });

    test('release после разрыва: exited остаётся lost, а не подменяется '
        'пустым выходом', () async {
      serve();
      final spawned = await shellOf(ch).spawn(
        'sleep 600',
        BackgroundExecOptions(cwd: '/work', outputByteLimit: byteLimit),
      );
      final process = (spawned as Ok<BackgroundProcess, ExecError>).value;
      ExecExit? exit;
      unawaited(process.exited.then((value) => exit = value));
      await ch.client.close();
      await settle();
      expect(exit?.lost, isTrue);

      await process.release();
      await settle();

      expect(exit?.lost, isTrue);
    });
  });
}
