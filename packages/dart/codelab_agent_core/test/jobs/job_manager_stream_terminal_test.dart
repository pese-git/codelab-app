import 'dart:async';

import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_core/testing.dart';
import 'package:test/test.dart';

import '../support/fake_stream_terminal_process.dart';

/// `JobManager` с терминальным процессом, который отдаёт вывод потоком
/// (`kind: terminal`, `outputSource: stream`) — модель A, расширение
/// `terminalEvents` (change `stream-background-job-output`, итерация 2,
/// задача 2.7; agent-runtime «Фоновые команды сессии»; design.md D4, D6).
///
/// Почему отдельный файл: `job_manager_terminal_test.dart` закрепляет запасной
/// путь с опросом (`outputSource: poll`, D5), а здесь — путь потока: менеджер
/// ведёт такую задачу как локальную, без `TerminalMirror`, таймера опроса,
/// внеочередного `snapshot()` и финального `snapshot()` при остановке.
///
/// Закрепляемый API (задача 2.8): `BackgroundProcess.outputSource` со
/// значениями `BackgroundOutputSource.stream | poll`; выбор пути в
/// `JobManager` по нему, а не по `kind`. Заглушка перечисления и геттера уже
/// есть, поэтому красный прогон — отсутствие поведения, а не ошибка
/// компиляции.
void main() {
  late FakeClock clock;
  late RecordingLogger logger;

  const poll = Duration(seconds: 5);
  const killTimeout = Duration(seconds: 5);

  JobManager manager() => JobManager(
    clock: clock,
    ids: SequentialIdGenerator(),
    logger: logger,
    pollInterval: poll,
    killTimeout: killTimeout,
  );

  JobSpec spec() => JobSpec(
    toolCallId: 'call-1',
    command: 'flutter run',
    cwd: '/proj',
    maxDuration: const Duration(minutes: 10),
  );

  Future<JobSnapshot> startOk(
    JobManager jobs,
    FakeStreamTerminalProcess process,
  ) async {
    final result = await jobs.start(spec(), process);
    return switch (result) {
      Ok(:final value) => value,
      Err(:final error) => fail('start refused: $error'),
    };
  }

  setUp(() {
    clock = FakeClock();
    logger = RecordingLogger(clock: clock);
  });

  group('путь локальной задачи: без опроса', () {
    test('запуск: kind terminal, pid null; ни таймера, ни snapshot() '
        'за любое время', () async {
      final jobs = manager();
      final process = FakeStreamTerminalProcess();

      final job = await startOk(jobs, process);
      await clock.elapse(poll * 4);
      await pumpEventQueue();

      expect(job.kind, BackgroundEnvKind.terminal);
      expect(job.pid, isNull);
      expect(process.snapshotCalls, 0);
    });

    test('вывод идёт из chunks; чтение модели не опрашивает терминал '
        '(внеочередного опроса нет)', () async {
      final jobs = manager();
      final process = FakeStreamTerminalProcess();
      final job = await startOk(jobs, process);

      process.emit('hello\n');
      process.emit('world\n');
      await pumpEventQueue();
      final read = await jobs.read(job.id);

      expect(read.text, 'hello\nworld\n');
      expect(read.total, 12);
      expect(process.snapshotCalls, 0);
      expect(logger.eventsOf('job.output_gap'), isEmpty);
    });
  });

  group('выход', () {
    test('выход до job_kill даёт exited с кодом, весь вывод принят, один '
        'release, snapshot() нет', () async {
      final jobs = manager();
      final process = FakeStreamTerminalProcess();
      final job = await startOk(jobs, process);

      process.emit('hello\n');
      process.emit('bye\n');
      process.exit(exitCode: 3);
      await pumpEventQueue();

      final settled = jobs.lookup(job.id)!;
      expect(settled.state, JobState.exited);
      expect(settled.exitCode, 3);
      expect(settled.killedBy, isNull);
      expect((await jobs.read(job.id)).text, 'hello\nbye\n');
      expect(process.releaseCalls, 1);
      expect(process.snapshotCalls, 0);
    });

    test('job_kill после выхода: kill() не вызывается, состояние прежнее '
        'и без внеочередного опроса', () async {
      final jobs = manager();
      final process = FakeStreamTerminalProcess();
      final job = await startOk(jobs, process);
      process.exit(exitCode: 0);
      await pumpEventQueue();

      final result = await jobs.kill(job.id, JobKillReason.model);

      expect(result.state, JobState.exited);
      expect(process.killCalls, 0);
      expect(process.snapshotCalls, 0);
    });
  });

  group('остановка: kill → ожидание exited → один release', () {
    for (final reason in [JobKillReason.model, JobKillReason.user]) {
      test('${reason.name}: порядок обращений kill, release — финального '
          'snapshot() нет', () async {
        final jobs = manager();
        final process = FakeStreamTerminalProcess();
        final job = await startOk(jobs, process);
        process.emit('tail\n');

        final stopped = await jobs.kill(job.id, reason);

        expect(process.calls, ['kill', 'release']);
        expect(stopped.state, JobState.killed);
        expect(stopped.killedBy, reason);
        expect((await jobs.read(job.id)).text, 'tail\n');
      });
    }

    test('клиент не присылает exit: ожидание не дольше killTimeout по Clock, '
        'затем один release, задача killed', () async {
      final jobs = manager();
      final process = FakeStreamTerminalProcess(exitsOnKill: false);
      final job = await startOk(jobs, process);

      var finished = false;
      final stopping = jobs.kill(job.id, JobKillReason.model).whenComplete(() {
        finished = true;
      });
      await pumpEventQueue();
      expect(finished, isFalse, reason: 'ждёт exited до killTimeout');
      expect(process.calls, ['kill']);

      await clock.elapse(killTimeout);
      final stopped = await stopping;

      expect(stopped.state, JobState.killed);
      expect(process.calls, ['kill', 'release']);
      expect(process.snapshotCalls, 0);
    });

    test('exit пришёл после kill: ожидание заканчивается раньше срока, '
        'остаток вывода принят', () async {
      final jobs = manager();
      final process = FakeStreamTerminalProcess(exitsOnKill: false);
      final job = await startOk(jobs, process);

      final stopping = jobs.kill(job.id, JobKillReason.user);
      await pumpEventQueue();
      process.emit('last\n');
      process.exit(exitCode: null, signal: 'SIGTERM');
      final stopped = await stopping;

      expect(stopped.state, JobState.killed);
      expect(process.calls, ['kill', 'release']);
      expect((await jobs.read(job.id)).text, 'last\n');
    });
  });

  group('остановка: один общий срок и итог после ожидания (D6)', () {
    test('signal из exit после kill() попадает в JobSettled (итог пишется '
        'после ожидания)', () async {
      final settled = <JobSettled>[];
      final jobs = JobManager(
        clock: clock,
        ids: SequentialIdGenerator(),
        logger: logger,
        pollInterval: poll,
        killTimeout: killTimeout,
        sessionId: SessionId('s-1'),
        emit: (event) async {
          if (event is JobSettled) settled.add(event);
        },
      );
      final process = FakeStreamTerminalProcess(exitsOnKill: false);
      final job = await startOk(jobs, process);

      final stopping = jobs.kill(job.id, JobKillReason.user);
      await pumpEventQueue();
      process.emit('last\n');
      process.exit(exitCode: null, signal: 'SIGTERM');
      await stopping;

      expect(settled.single.job.signal, 'SIGTERM');
      expect(settled.single.job.outputBytes, 5);
      expect(process.calls, ['kill', 'release']);
    });

    test('kill + exited + release вместе не дольше одного killTimeout: '
        'release, который не отвечает, срок не продлевает', () async {
      final jobs = manager();
      final process = FakeStreamTerminalProcess(
        exitsOnKill: false,
        releaseHangs: true,
      );
      final job = await startOk(jobs, process);

      var finished = false;
      final stopping = jobs.kill(job.id, JobKillReason.model).whenComplete(() {
        finished = true;
      });
      await pumpEventQueue();
      await clock.elapse(killTimeout - const Duration(seconds: 1));
      await pumpEventQueue();
      expect(finished, isFalse);

      // Ожидание exit истекло вместе со сроком; release уже идёт и не ждётся.
      await clock.elapse(const Duration(seconds: 1));
      final stopped = await stopping;

      expect(stopped.state, JobState.killed);
      expect(process.calls, ['kill', 'release']);
      expect(logger.eventsOf('job.kill_timeout'), hasLength(1));
    });

    test('kill() бросил: exited не ждётся, сразу один release, '
        'job.kill_failed', () async {
      final jobs = manager();
      final process = FakeStreamTerminalProcess(
        exitsOnKill: false,
        killThrows: true,
      );
      final job = await startOk(jobs, process);

      final stopped = await jobs.kill(job.id, JobKillReason.model);

      expect(stopped.state, JobState.killed);
      expect(process.calls, ['kill', 'release']);
      expect(logger.eventsOf('job.kill_failed'), hasLength(1));
      expect(logger.eventsOf('job.kill_timeout'), isEmpty);
    });
  });

  group('разрыв соединения (D6)', () {
    test('exited = ExecExit.lost() даёт lost без запросов к терминалу: ни '
        'snapshot(), ни kill()', () async {
      final jobs = manager();
      final process = FakeStreamTerminalProcess();
      final job = await startOk(jobs, process);
      process.emit('partial\n');

      process.disconnect();
      await pumpEventQueue();
      await clock.elapse(poll * 3);
      await pumpEventQueue();

      expect(jobs.lookup(job.id)!.state, JobState.lost);
      expect(process.snapshotCalls, 0);
      expect(process.killCalls, 0);
    });
  });
}
