import 'dart:async';

import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_core/testing.dart';
import 'package:test/test.dart';

import '../support/fake_terminal_process.dart';

/// `JobManager` с терминальным процессом (`kind: terminal`): зеркало вывода,
/// опрос, внеочередной опрос, выход, `lost`, остановка (design.md change
/// `add-background-jobs`, D15.2–D15.4; agent-runtime «Фоновые команды
/// сессии»; задача 3.2a, красный тест до 3.4).
///
/// Закрепляет API итерации 3 (имена — из D15.2):
///
/// * `JobManager(pollInterval: ...)` — период опроса, таймер от `Clock`;
/// * `BackgroundProcess.kind` и `snapshot()` →
///   `Future<Result<TerminalSnapshot, ExecError>>`;
/// * `TerminalSnapshot(output:, truncated:, exit:)` — ответ `terminal/output`;
/// * `ExecExit.lost()` (`lost == true`) и `JobState.lost` (имя в журнале —
///   `lost`);
/// * логи `job.output_gap` и поле `kind` у `job.start`.
///
/// `TerminalSnapshot` живёт рядом с `BackgroundProcess`
/// (`env/background_shell.dart`) и экспортируется основным барелем ядра
/// (D15.2, «Где объявлены»). Остановка терминала — D15.3.
void main() {
  late FakeClock clock;
  late RecordingLogger logger;

  const poll = Duration(seconds: 5);

  JobManager manager({
    int maxRunning = 4,
    Duration pollInterval = poll,
    Duration killTimeout = const Duration(seconds: 5),
  }) => JobManager(
    clock: clock,
    ids: SequentialIdGenerator(),
    logger: logger,
    maxRunning: maxRunning,
    pollInterval: pollInterval,
    killTimeout: killTimeout,
  );

  JobSpec spec({
    Duration maxDuration = const Duration(minutes: 10),
    String toolCallId = 'call-1',
  }) => JobSpec(
    toolCallId: toolCallId,
    command: 'flutter run',
    cwd: '/proj',
    maxDuration: maxDuration,
  );

  Future<JobSnapshot> startOk(
    JobManager jobs,
    FakeTerminalProcess process, {
    JobSpec? withSpec,
  }) async {
    final result = await jobs.start(withSpec ?? spec(), process);
    return switch (result) {
      Ok(:final value) => value,
      Err(:final error) => fail('start refused: $error'),
    };
  }

  setUp(() {
    clock = FakeClock();
    logger = RecordingLogger(clock: clock);
  });

  group('запуск', () {
    test('снимок и лог job.start берут kind у процесса', () async {
      final jobs = manager();

      final job = await startOk(jobs, FakeTerminalProcess());

      expect(job.kind, BackgroundEnvKind.terminal);
      expect(job.pid, isNull);
      expect(jobs.lookup(job.id)!.kind, BackgroundEnvKind.terminal);
      expect(logger.eventsOf('job.start').single.fields['kind'], 'terminal');
    });
  });

  group('зеркало: опрос по таймеру', () {
    test('snapshot() зовётся раз в pollInterval, приращение попадает в '
        'кольцо', () async {
      final jobs = manager();
      final process = FakeTerminalProcess();
      final job = await startOk(jobs, process);
      process.output = 'a\n';

      await clock.elapse(const Duration(milliseconds: 4999));
      expect(process.snapshotCalls, 0);
      await clock.elapse(const Duration(milliseconds: 1));
      await pumpEventQueue();
      expect(process.snapshotCalls, 1);

      process.output = 'a\nb\n';
      await clock.elapse(poll);
      await pumpEventQueue();
      expect(process.snapshotCalls, 2);

      process.snapshotCalls = 0; // read ниже опрашивает сам, D15.3
      final read = await jobs.read(job.id);
      expect(read.text, 'a\nb\n');
      expect(read.total, 4);
    });

    test('Err опроса не меняет состояние, следующий опрос повторяется '
        'и вывод не теряется', () async {
      final jobs = manager();
      final process = FakeTerminalProcess();
      final job = await startOk(jobs, process);
      process.output = 'a\n';
      process.snapshotFails = true;

      await clock.elapse(poll);
      await pumpEventQueue();

      expect(jobs.lookup(job.id)!.state, JobState.running);
      expect(process.releaseCalls, 0);
      expect(logger.eventsOf('job.output_gap'), isEmpty);

      process.snapshotFails = false;
      await clock.elapse(poll);
      await pumpEventQueue();

      expect(process.snapshotCalls, 2);
      process.snapshotCalls = 0;
      expect((await jobs.read(job.id)).text, 'a\n');
    });

    test('опрос прекращается после терминального состояния', () async {
      final jobs = manager();
      final process = FakeTerminalProcess();
      final job = await startOk(jobs, process);

      await jobs.kill(job.id, JobKillReason.model);
      final before = process.snapshotCalls;
      await clock.elapse(const Duration(seconds: 30));
      await pumpEventQueue();

      expect(process.snapshotCalls, before);
    });

    test('усечённый вывод клиента: якорь найден — только приращение, '
        'заметки и job.output_gap нет', () async {
      final jobs = manager();
      final process = FakeTerminalProcess();
      final job = await startOk(jobs, process);
      // Якорь — последние <= 4096 байт уже переданного; чтобы он целиком
      // остался в ответе, усечённом на 300 байт с головы, переданное должно
      // быть длиннее 4096 + 300 (500 строк — 4390 байт, якорь не помещался).
      final stream = [for (var i = 0; i < 1000; i++) 'line-$i\n'].join();
      process.output = stream;
      await clock.elapse(poll);
      await pumpEventQueue();
      expect(stream.length, greaterThan(4096));

      // Клиент отбросил голову, но якорь сохранился.
      process.output = '${stream.substring(300)}tail-1\n';
      process.truncated = true;
      await clock.elapse(poll);
      await pumpEventQueue();

      process.snapshotCalls = 0;
      final read = await jobs.read(job.id, offset: 0);
      expect(read.text, endsWith('tail-1\n'));
      expect(read.text, isNot(contains('dropped')));
      expect(read.total, stream.length + 'tail-1\n'.length);
      expect(logger.eventsOf('job.output_gap'), isEmpty);
    });

    test('усечённый вывод клиента: якоря нет — заметка и job.output_gap '
        '(warning, без вывода)', () async {
      final jobs = manager();
      final process = FakeTerminalProcess();
      final job = await startOk(jobs, process);
      process.output = 'old1\nold2\n';
      await clock.elapse(poll);
      await pumpEventQueue();

      process.output = 'new1\nnew2\n';
      process.truncated = true;
      await clock.elapse(poll);
      await pumpEventQueue();

      process.snapshotCalls = 0;
      final read = await jobs.read(job.id, offset: 0);
      expect(
        read.text,
        'old1\nold2\n'
        '[Note: some output was dropped by the client terminal before this '
        'point.]\n'
        'new1\nnew2\n',
      );
      final gaps = logger.eventsOf('job.output_gap');
      expect(gaps, hasLength(1));
      expect(gaps.single.level, LogLevel.warning);
      expect(gaps.single.fields['job_id'], job.id);
      final everything = logger.records.map((r) => r.toString()).join('\n');
      expect(everything, isNot(contains('new1')));
    });
  });

  group('опросы одной задачи не перекрываются', () {
    test('таймер перевзводится после ответа, внеочередной опрос ждёт идущий '
        'и выполняет свой', () async {
      final jobs = manager();
      final process = FakeTerminalProcess()..manual = true;
      final job = await startOk(jobs, process);

      await clock.elapse(poll);
      await pumpEventQueue();
      expect(process.snapshotCalls, 1);

      // Ответа нет: ни следующие периоды, ни второй опрос не стартуют.
      await clock.elapse(poll * 3);
      await pumpEventQueue();
      expect(process.snapshotCalls, 1, reason: 'timer waits for the answer');

      final read = jobs.read(job.id);
      await pumpEventQueue();
      expect(process.snapshotCalls, 1, reason: 'read waits for the poll');

      process.answer(_snap('a\n'));
      await pumpEventQueue();
      expect(process.snapshotCalls, 2, reason: 'read runs its own poll');

      process.answer(_snap('a\nb\n'));
      expect((await read).text, 'a\nb\n');
      expect(process.maxInFlight, 1);
    });
  });

  group('внеочередной опрос', () {
    test('перед job_output с id: свежий вывод без ожидания таймера', () async {
      final jobs = manager();
      final process = FakeTerminalProcess();
      final job = await startOk(jobs, process);
      process.output = 'x\n';

      final read = await jobs.read(job.id);

      expect(process.snapshotCalls, 1);
      expect(read.text, 'x\n');
    });

    test('список задач не опрашивает (job_output без id)', () async {
      final jobs = manager();
      final process = FakeTerminalProcess();
      await startOk(jobs, process);

      jobs.list();

      expect(process.snapshotCalls, 0);
    });

    test(
      'перед kill(model): порядок кадров — вывод, kill, вывод, release',
      () async {
        final jobs = manager();
        final process = FakeTerminalProcess();
        final job = await startOk(jobs, process);

        final stopped = await jobs.kill(job.id, JobKillReason.model);

        expect(process.calls, ['snapshot', 'kill', 'snapshot', 'release']);
        expect(stopped.state, JobState.killed);
        expect(stopped.killedBy, JobKillReason.model);
      },
    );

    test(
      'процесс вышел до job_kill: состояние exited, kill() не вызван',
      () async {
        final jobs = manager();
        final process = FakeTerminalProcess();
        final job = await startOk(jobs, process);
        process.output = 'bye\n';
        process.exitStatus = const ExecExit(exitCode: 3);

        final result = await jobs.kill(job.id, JobKillReason.model);

        expect(result.state, JobState.exited);
        expect(result.exitCode, 3);
        expect(result.killedBy, isNull);
        expect(process.killCalls, 0);
        expect(process.releaseCalls, 1);
        expect(jobs.pendingNotices.map((n) => n.job.state), [JobState.exited]);
      },
    );

    test('не перед остановкой по сроку жизни', () async {
      final jobs = manager(pollInterval: const Duration(minutes: 30));
      final process = FakeTerminalProcess();
      final job = await startOk(
        jobs,
        process,
        withSpec: spec(maxDuration: const Duration(seconds: 10)),
      );

      await clock.elapse(const Duration(seconds: 10));
      await pumpEventQueue();

      expect(jobs.lookup(job.id)!.state, JobState.timedOut);
      expect(process.calls, ['kill', 'snapshot', 'release']);
    });

    test('не перед закрытием сессии', () async {
      final jobs = manager(pollInterval: const Duration(minutes: 30));
      final process = FakeTerminalProcess();
      await startOk(jobs, process);

      await jobs.closeAll();

      expect(process.calls, ['kill', 'snapshot', 'release']);
    });
  });

  group('выход процесса', () {
    test('выход из ответа опроса применяется в одном такте с последним '
        'выводом: вывод не теряется', () async {
      final jobs = manager();
      final process = FakeTerminalProcess();
      final job = await startOk(jobs, process);
      process.output = 'last\nprompt> ';
      process.exitStatus = const ExecExit(exitCode: 2);

      await clock.elapse(poll);
      await pumpEventQueue();

      final snapshot = jobs.lookup(job.id)!;
      expect(snapshot.state, JobState.exited);
      expect(snapshot.exitCode, 2);
      process.snapshotCalls = 0;
      expect((await jobs.read(job.id)).text, 'last\nprompt> ');
      final notice = jobs.pendingNotices.single;
      expect(notice.job.state, JobState.exited);
      expect(notice.tail, contains('last'));
      expect(process.releaseCalls, 1);
      expect(logger.eventsOf('job.end'), hasLength(1));
      expect(logger.eventsOf('job.end').single.fields['state'], 'exited');
    });

    test('выход сигналом из ответа опроса', () async {
      final jobs = manager();
      final process = FakeTerminalProcess();
      final job = await startOk(jobs, process);
      process.exitStatus = const ExecExit(signal: 'SIGTERM');

      await clock.elapse(poll);
      await pumpEventQueue();

      final snapshot = jobs.lookup(job.id)!;
      expect(snapshot.state, JobState.exited);
      expect(snapshot.exitCode, isNull);
      expect(snapshot.signal, 'SIGTERM');
    });
  });

  group('lost', () {
    test('ExecExit.lost() — единственное значение exited терминала, '
        'не код и не сигнал', () {
      const lost = ExecExit.lost();

      expect(lost.lost, isTrue);
      expect(lost.exitCode, isNull);
      expect(lost.signal, isNull);
      expect(const ExecExit(exitCode: 0).lost, isFalse);
    });

    test('JobState.lost имеет имя lost в журнале', () {
      expect(JobState.lost.wire, 'lost');
      expect(JobStateWire.fromWire('lost'), JobState.lost);
    });

    test('разрыв: задача lost сразу, одно уведомление, release, слот '
        'свободен, опросов больше нет', () async {
      final jobs = manager(maxRunning: 1);
      final process = FakeTerminalProcess();
      final job = await startOk(jobs, process);

      process.disconnect();
      await pumpEventQueue();

      final snapshot = jobs.lookup(job.id)!;
      expect(snapshot.state, JobState.lost);
      expect(snapshot.exitCode, isNull);
      expect(snapshot.signal, isNull);
      expect(snapshot.endedAt, isNotNull);
      expect(jobs.pendingNotices, hasLength(1));
      expect(jobs.pendingNotices.single.job.state, JobState.lost);
      expect(process.releaseCalls, 1);
      expect(process.killCalls, 0);
      expect(jobs.startRefusal(), isNull, reason: 'lost holds no slot');
      final end = logger.eventsOf('job.end').single;
      expect(end.fields['state'], 'lost');

      await clock.elapse(const Duration(seconds: 30));
      await pumpEventQueue();
      expect(process.snapshotCalls, 0);
      expect(jobs.pendingNotices, hasLength(1), reason: 'one notice only');
    });

    test('lost после начатой остановки игнорируется: killed остаётся, '
        'уведомления нет', () async {
      final jobs = manager();
      final process = FakeTerminalProcess()..killHangs = true;
      final job = await startOk(jobs, process);

      final stopping = jobs.kill(job.id, JobKillReason.model);
      await pumpEventQueue();
      expect(process.killCalls, 1);

      process.disconnect();
      await pumpEventQueue();
      expect(jobs.lookup(job.id)!.state, JobState.killed);

      process.finishKill();
      final stopped = await stopping;

      expect(stopped.state, JobState.killed);
      expect(stopped.killedBy, JobKillReason.model);
      expect(jobs.pendingNotices, isEmpty);
      expect(process.releaseCalls, 1);
      expect(logger.eventsOf('job.end'), hasLength(1));
      expect(logger.eventsOf('job.end').single.fields['state'], 'killed');
    });
  });

  group('остановка терминальной задачи', () {
    test('сбой kill(): финальный опрос всё равно идёт, слот свободен после '
        'release()', () async {
      final jobs = manager(maxRunning: 1);
      final process = FakeTerminalProcess()..killThrows = true;
      final job = await startOk(jobs, process);

      final stopped = await jobs.kill(job.id, JobKillReason.model);

      expect(stopped.state, JobState.killed);
      expect(process.calls, ['snapshot', 'kill', 'snapshot', 'release']);
      expect(process.releaseCalls, 1);
      expect(logger.eventsOf('job.kill_failed'), hasLength(1));
      expect(logger.eventsOf('job.kill_timeout'), isEmpty);
      expect(jobs.startRefusal(), isNull, reason: 'release frees the slot');
    });

    test('kill() дольше killTimeout: job.kill_timeout, release() всё равно, '
        'слот свободен', () async {
      final jobs = manager(maxRunning: 1);
      final process = FakeTerminalProcess()..killHangs = true;
      final job = await startOk(jobs, process);

      final stopping = jobs.kill(job.id, JobKillReason.model);
      await pumpEventQueue();
      expect(process.releaseCalls, 0);

      await clock.elapse(const Duration(seconds: 5));
      final stopped = await stopping;

      expect(stopped.state, JobState.killed);
      expect(logger.eventsOf('job.kill_timeout'), hasLength(1));
      expect(process.calls, ['snapshot', 'kill', 'release']);
      expect(process.releaseCalls, 1);
      expect(jobs.startRefusal(), isNull);

      // Поздний исход зависшего kill() ничего не меняет (stale-result).
      process.finishKill();
      await pumpEventQueue();
      expect(process.calls, ['snapshot', 'kill', 'release']);
      expect(jobs.lookup(job.id)!.state, JobState.killed);
    });

    test('финальный опрос дольше killTimeout: job.kill_timeout, release() '
        'всё равно', () async {
      final jobs = manager(pollInterval: const Duration(minutes: 30));
      final process = FakeTerminalProcess()..manual = true;
      final job = await startOk(
        jobs,
        process,
        withSpec: spec(maxDuration: const Duration(seconds: 10)),
      );

      // Срок жизни: kill() проходит, финальный snapshot() не отвечает.
      await clock.elapse(const Duration(seconds: 10));
      await pumpEventQueue();
      expect(jobs.lookup(job.id)!.state, JobState.timedOut);
      expect(process.calls, ['kill', 'snapshot']);

      await clock.elapse(const Duration(milliseconds: 4999));
      await pumpEventQueue();
      expect(process.releaseCalls, 0);
      expect(logger.eventsOf('job.kill_timeout'), isEmpty);

      await clock.elapse(const Duration(milliseconds: 1));
      await pumpEventQueue();

      expect(logger.eventsOf('job.kill_timeout'), hasLength(1));
      expect(process.releaseCalls, 1);

      // Поздний ответ после release() отбрасывается (D15.3, «Поздние ответы»).
      process.answer(_snap('late\n', exit: const ExecExit(exitCode: 9)));
      await pumpEventQueue();
      final settled = jobs.lookup(job.id)!;
      expect(settled.exitCode, isNull);
      expect(settled.state, JobState.timedOut);
      process.manual = false;
      expect((await jobs.read(job.id)).text, isNot(contains('late')));
    });

    test('exit в финальном опросе дополняет снимок: killed остаётся, код '
        'попадает в снимок и job.end, уведомления нет', () async {
      final jobs = manager();
      final process = FakeTerminalProcess()..manual = true;
      final job = await startOk(jobs, process);

      final stopping = jobs.kill(job.id, JobKillReason.model);
      await pumpEventQueue();
      process.answer(_snap('')); // внеочередной опрос: ещё работает
      await pumpEventQueue();
      expect(process.calls, ['snapshot', 'kill', 'snapshot']);
      process.answer(_snap('tail\n', exit: const ExecExit(exitCode: 143)));
      final stopped = await stopping;

      expect(stopped.state, JobState.killed);
      expect(stopped.killedBy, JobKillReason.model);
      expect(stopped.exitCode, 143);
      expect(jobs.lookup(job.id)!.exitCode, 143);
      final end = logger.eventsOf('job.end').single;
      expect(end.fields['state'], 'killed');
      expect(end.fields['exit_code'], 143);
      expect(jobs.pendingNotices, isEmpty);
      expect(process.releaseCalls, 1);
    });
  });

  group('причина потери вывода (3.7 (а), D15.3 «Якорь»)', () {
    const ambiguousNote =
        '[Note: some output may have been dropped by the client terminal '
        'before this point.]\n';
    const missingNote =
        '[Note: some output was dropped by the client terminal before this '
        'point.]\n';
    // 1000 × 5 = 5000 символов: якорь (4096 байт) короче вывода и входит в
    // периодический вывод много раз.
    final ticks = 'tick\n' * 1000;

    test('неоднозначный якорь: заметка на каждом из трёх ответов, '
        'job.output_gap с cause ровно один раз', () async {
      final jobs = manager();
      final process = FakeTerminalProcess();
      final job = await startOk(jobs, process);
      process.output = ticks;
      await clock.elapse(poll);
      await pumpEventQueue();

      process.truncated = true; // клиент на пределе, вывод тот же
      await clock.elapse(poll); // ответ 1
      await pumpEventQueue();
      await clock.elapse(poll); // ответ 2
      await pumpEventQueue();
      final read = await jobs.read(job.id, offset: 0); // ответ 3

      expect(read.text, '$ticks$ambiguousNote$ambiguousNote$ambiguousNote');
      final gaps = logger.eventsOf('job.output_gap');
      expect(gaps, hasLength(1));
      expect(gaps.single.level, LogLevel.warning);
      expect(gaps.single.fields['job_id'], job.id);
      expect(gaps.single.fields['cause'], 'anchor_ambiguous');
    });

    test('отсутствующий якорь: cause anchor_missing, лог один на задачу, '
        'заметка на каждом ответе', () async {
      final jobs = manager();
      final process = FakeTerminalProcess();
      final job = await startOk(jobs, process);
      process.output = 'old\n';
      await clock.elapse(poll);
      await pumpEventQueue();

      process.truncated = true;
      process.output = 'new1\n';
      await clock.elapse(poll);
      await pumpEventQueue();
      process.output = 'new2\n';
      await clock.elapse(poll);
      await pumpEventQueue();
      process.output = 'new3\n';
      final read = await jobs.read(job.id, offset: 0);

      expect(
        read.text,
        'old\n${missingNote}new1\n${missingNote}new2\n${missingNote}new3\n',
      );
      final gaps = logger.eventsOf('job.output_gap');
      expect(gaps, hasLength(1));
      expect(gaps.single.fields['cause'], 'anchor_missing');
    });

    test('каждая причина логируется один раз на задачу независимо от '
        'другой', () async {
      final jobs = manager();
      final process = FakeTerminalProcess();
      await startOk(jobs, process);
      process.output = ticks;
      await clock.elapse(poll);
      await pumpEventQueue();

      process.truncated = true;
      await clock.elapse(poll); // неоднозначный
      await pumpEventQueue();
      process.output = 'zzz\n';
      await clock.elapse(poll); // якоря нет
      await pumpEventQueue();
      process.output = 'yyy\n';
      await clock.elapse(poll); // якоря нет ещё раз
      await pumpEventQueue();

      expect(logger.eventsOf('job.output_gap').map((e) => e.fields['cause']), [
        'anchor_ambiguous',
        'anchor_missing',
      ]);
    });
  });

  group('отмена в read (3.7 (б), D15.3 «Ожидание внеочередного опроса»)', () {
    test('зависший внеочередной опрос и отмена: read отвечает по имеющемуся '
        'выводу без исключения, поздний ответ применяется обычным '
        'путём', () async {
      final jobs = manager();
      final process = FakeTerminalProcess();
      final job = await startOk(jobs, process);
      process.output = 'a\n';
      await clock.elapse(poll);
      await pumpEventQueue();
      process.manual = true;
      process.snapshotCalls = 0;
      final source = CancelTokenSource();

      final reading = jobs.read(
        job.id,
        wait: const Duration(seconds: 30),
        cancel: source.token,
      );
      await pumpEventQueue();
      expect(process.snapshotCalls, 1, reason: 'extra poll is in flight');
      source.cancel();
      final read = await reading.timeout(const Duration(seconds: 2));

      expect(read.text, 'a\n');
      expect(clock.elapsed, poll, reason: 'wait_seconds did not start');
      expect(jobs.lookup(job.id)!.outputBytes, 2);

      // Брошенный опрос доезжает в фоне: это обычный опрос, а не поздний
      // ответ, задача ещё running.
      process.answer(_snap('a\nb\n'));
      await pumpEventQueue();

      final settled = jobs.lookup(job.id)!;
      expect(settled.state, JobState.running);
      expect(settled.outputBytes, 4);
      expect(process.maxInFlight, 1);
    });
  });

  group('kill с отменой (3.7 (в), D15.3 «Ожидание внеочередного '
      'опроса»)', () {
    // `kill(id, reason, {CancelToken? cancel})` появляется в 3.11: вызов
    // через `dynamic` держит файл компилируемым, пока параметра нет (тесты
    // красные с `NoSuchMethodError`). Исполнитель 3.11 заменяет помощника
    // прямым вызовом.
    Future<JobSnapshot> killWithCancel(
      JobManager jobs,
      JobId id,
      CancelToken cancel,
    ) async =>
        await (jobs as dynamic).kill(id, JobKillReason.model, cancel: cancel)
            as JobSnapshot;

    test('зависший внеочередной опрос: через killTimeout по часам задача '
        'killed и kill() вызван; поздний ответ брошенного опроса с exit '
        'ничего не меняет', () async {
      final jobs = manager();
      final process = FakeTerminalProcess()..manual = true;
      final job = await startOk(jobs, process);
      final source = CancelTokenSource();

      final stopping = killWithCancel(jobs, job.id, source.token);
      await pumpEventQueue();
      expect(process.snapshotCalls, 1);
      expect(jobs.lookup(job.id)!.state, JobState.running);

      await clock.elapse(const Duration(milliseconds: 4999));
      await pumpEventQueue();
      expect(process.killCalls, 0);
      await clock.elapse(const Duration(milliseconds: 1));
      await pumpEventQueue();

      expect(jobs.lookup(job.id)!.state, JobState.killed);
      expect(process.killCalls, 1);

      // Ответ брошенного опроса (самый ранний) пришёл после перехода.
      process.answer(_snap('late\n', exit: const ExecExit(exitCode: 9)));
      await pumpEventQueue();
      final after = jobs.lookup(job.id)!;
      expect(after.state, JobState.killed);
      expect(after.killedBy, JobKillReason.model);
      expect(after.exitCode, isNull);

      // Финальный опрос стоял за брошенным и молчит: остановка кончается
      // сроком и release().
      await clock.elapse(const Duration(seconds: 5));
      final stopped = await stopping.timeout(const Duration(seconds: 2));
      expect(stopped.state, JobState.killed);
      expect(stopped.exitCode, isNull);
      expect(process.releaseCalls, 1);
      expect(jobs.pendingNotices, isEmpty);
    });

    test('отмена раньше срока: остановка идёт сразу, отмена не отменяет '
        'остановку', () async {
      final jobs = manager();
      final process = FakeTerminalProcess()..manual = true;
      final job = await startOk(jobs, process);
      final source = CancelTokenSource();

      final stopping = killWithCancel(jobs, job.id, source.token);
      await pumpEventQueue();
      await clock.elapse(const Duration(seconds: 1));
      expect(jobs.lookup(job.id)!.state, JobState.running);
      source.cancel();
      await pumpEventQueue();

      expect(jobs.lookup(job.id)!.state, JobState.killed);
      expect(jobs.lookup(job.id)!.killedBy, JobKillReason.model);
      expect(process.killCalls, 1);
      expect(clock.elapsed, const Duration(seconds: 1));

      await clock.elapse(const Duration(seconds: 5));
      final stopped = await stopping.timeout(const Duration(seconds: 2));
      expect(stopped.state, JobState.killed);
      expect(process.releaseCalls, 1);
    });
  });

  group('release() не отвечает (3.7 (г), (д), D15.3 «Срок», '
      '«release() и срок»)', () {
    test(
      'kill(model): ожидание release() внутри killTimeout, release ровно '
      'один раз, слот свободен, поздняя ошибка — job.release_failed',
      () async {
        final jobs = manager(maxRunning: 1);
        final process = FakeTerminalProcess()..releaseHangs = true;
        final job = await startOk(jobs, process);
        var done = false;

        final stopping = jobs.kill(job.id, JobKillReason.model).then((
          snapshot,
        ) {
          done = true;
          return snapshot;
        });
        await pumpEventQueue();
        expect(process.calls, ['snapshot', 'kill', 'snapshot', 'release']);

        await clock.elapse(const Duration(milliseconds: 4999));
        await pumpEventQueue();
        expect(done, isFalse);
        await clock.elapse(const Duration(milliseconds: 1));
        await pumpEventQueue();
        expect(done, isTrue, reason: 'killTimeout counts from kill()');

        expect((await stopping).state, JobState.killed);
        expect(process.releaseCalls, 1);
        expect(jobs.startRefusal(), isNull);
        expect(logger.eventsOf('job.release_failed'), isEmpty);
        expect(logger.eventsOf('job.kill_timeout'), isEmpty);

        process.finishRelease(fail: true);
        await pumpEventQueue();

        final failed = logger.eventsOf('job.release_failed');
        expect(failed, hasLength(1));
        expect(failed.single.fields['job_id'], job.id);
        expect(process.releaseCalls, 1);
      },
    );

    test('closeAll: порядок kill, snapshot, release; ожидание release() — '
        'остаток общего срока, не 5 с сверху', () async {
      final jobs = manager(maxRunning: 1);
      final process = FakeTerminalProcess()
        ..manual = true
        ..releaseHangs = true;
      await startOk(jobs, process);
      var done = false;

      unawaited(jobs.closeAll().then((_) => done = true));
      await pumpEventQueue();
      expect(process.calls, ['kill', 'snapshot']);

      await clock.elapse(const Duration(seconds: 3));
      process.answer(_snap(''));
      await pumpEventQueue();
      expect(process.calls, ['kill', 'snapshot', 'release']);

      await clock.elapse(const Duration(milliseconds: 1999));
      await pumpEventQueue();
      expect(done, isFalse);
      await clock.elapse(const Duration(milliseconds: 1));
      await pumpEventQueue();

      expect(done, isTrue, reason: '3 s of the stop + 2 s left = killTimeout');
      expect(process.releaseCalls, 1);
      expect(jobs.startRefusal(), isNull);
      process.finishRelease(fail: true);
      await pumpEventQueue();
      expect(logger.eventsOf('job.release_failed'), hasLength(1));
    });

    test('срок уже истёк (kill() завис): release() уходит один раз и не '
        'ждётся, closeAll завершается ровно в killTimeout', () async {
      final jobs = manager(maxRunning: 1);
      final process = FakeTerminalProcess()
        ..killHangs = true
        ..releaseHangs = true;
      await startOk(jobs, process);
      var done = false;

      unawaited(jobs.closeAll().then((_) => done = true));
      await pumpEventQueue();
      expect(process.calls, ['kill']);
      await clock.elapse(const Duration(milliseconds: 4999));
      await pumpEventQueue();
      expect(done, isFalse);
      await clock.elapse(const Duration(milliseconds: 1));
      await pumpEventQueue();

      expect(done, isTrue);
      expect(process.calls, ['kill', 'release']);
      expect(process.releaseCalls, 1);
      expect(logger.eventsOf('job.kill_timeout'), hasLength(1));
      process.finishKill();
      process.finishRelease();
      await pumpEventQueue();
      expect(process.releaseCalls, 1);
    });

    for (final path in ['exit', 'lost']) {
      for (final stop in ['kill(model)', 'closeAll']) {
        test('путь $path: release() не отвечает, $stop после перехода '
            'завершается не позже killTimeout от вызова release()', () async {
          final jobs = manager(maxRunning: 1);
          final process = FakeTerminalProcess()..releaseHangs = true;
          final job = await startOk(jobs, process);
          if (path == 'exit') {
            process.output = 'bye\n';
            process.exitStatus = const ExecExit(exitCode: 0);
            await clock.elapse(poll);
            await pumpEventQueue();
          } else {
            process.disconnect();
            await pumpEventQueue();
          }
          expect(
            jobs.lookup(job.id)!.state,
            path == 'exit' ? JobState.exited : JobState.lost,
          );
          expect(process.releaseCalls, 1);
          var done = false;

          final stopping = stop == 'closeAll'
              ? jobs.closeAll()
              : jobs.kill(job.id, JobKillReason.model);
          unawaited(stopping.then((_) => done = true));
          await pumpEventQueue();
          await clock.elapse(const Duration(milliseconds: 4999));
          await pumpEventQueue();
          expect(done, isFalse);
          await clock.elapse(const Duration(milliseconds: 1));
          await pumpEventQueue();

          expect(done, isTrue);
          expect(process.releaseCalls, 1);
          expect(process.killCalls, 0);
          process.finishRelease(fail: true);
          await pumpEventQueue();
          expect(logger.eventsOf('job.release_failed'), hasLength(1));
        });
      }
    }
  });
}

/// Ответ `terminal/output` для сценариев ручного режима.
Result<TerminalSnapshot, ExecError> _snap(
  String output, {
  bool truncated = false,
  ExecExit? exit,
}) => Ok(TerminalSnapshot(output: output, truncated: truncated, exit: exit));
