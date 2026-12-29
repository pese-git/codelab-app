import 'dart:async';
import 'dart:convert';

import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_core/testing.dart';
import 'package:test/test.dart';

// Внутренний тип: в барель не экспортируется (D15.2), тест видит его по пути.
import 'package:codelab_agent_core/src/jobs/job_notice_text.dart'
    show formatJobNotice;
import '../support/fake_background_shell.dart';
import '../support/fake_process_probe.dart';

/// `JobManager`: машина состояний, гонки D4, лимит, срок жизни, id,
/// уведомления, закрытие (design.md change `add-background-jobs`, D4, D5,
/// D8, D9; agent-runtime «Фоновые команды сессии»; задача 1.9, красный тест
/// до 1.10).
///
/// Закрепляет API (итерация 1: без `lost`, `interrupted`, `user`, `drain`,
/// журнала вывода и `BackgroundEnvKind` — у них нет потребителей, D3):
///
/// * конструктор `JobManager`: `clock`, `ids`, `logger` (уже связан с
///   `session_id` владельцем через `BoundLogger`), `maxRunning` (4),
///   `bufferBytes` (1 МиБ), `killTimeout` (5 с);
/// * `JobSpec`: `toolCallId`, `command`, `cwd`, `maxDuration`, `trust`
///   (по умолчанию `ContentTrust.untrusted`);
/// * `start(JobSpec, BackgroundProcess)` возвращает
///   `Future<Result<JobSnapshot, String>>`;
/// * `startRefusal()` — текст отказа до `spawn` (лимит, закрытие) или `null`;
///   `start` повторяет проверку и при отказе останавливает и отпускает уже
///   запущенный процесс;
/// * `lookup(JobId)` и `list()`;
/// * `read(JobId, offset, tailLines, wait, cancel)` — `Future<JobRead>`;
/// * `kill(JobId, JobKillReason)` — `Future<JobSnapshot>`; `closeAll()`;
/// * очередь уведомлений: `pendingNotices` (FIFO по `settledAt`, без
///   удаления), `acknowledgeNotice(JobId)`, `pendingNoticeCount`,
///   `noticesChanged`.
void main() {
  late FakeClock clock;
  late RecordingLogger logger;
  late JobManager jobs;

  JobManager manager({
    int maxRunning = 4,
    IdGenerator? ids,
    int bufferBytes = 1 << 20,
  }) => JobManager(
    clock: clock,
    ids: ids ?? SequentialIdGenerator(),
    logger: logger,
    maxRunning: maxRunning,
    bufferBytes: bufferBytes,
  );

  JobSpec spec({
    String toolCallId = 'call-1',
    String command = 'flutter run',
    String cwd = '/proj',
    Duration maxDuration = const Duration(minutes: 10),
  }) => JobSpec(
    toolCallId: toolCallId,
    command: command,
    cwd: cwd,
    maxDuration: maxDuration,
  );

  Future<JobSnapshot> startOk(
    FakeBackgroundProcess process, {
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
    jobs = manager();
  });

  group('запуск и снимок', () {
    test(
      'ids are job_ plus 8 chars of [0-9a-z] from the IdGenerator',
      () async {
        final ids = _ScriptedIds(['aaaaaaaa', 'bbbbbbbb']);
        jobs = manager(ids: ids);

        final a = await startOk(FakeBackgroundProcess());
        final b = await startOk(FakeBackgroundProcess());

        expect(a.id, 'job_aaaaaaaa');
        expect(b.id, 'job_bbbbbbbb');
        expect(ids.counts, everyElement(8));
        expect(
          ids.alphabets,
          everyElement('0123456789abcdefghijklmnopqrstuvwxyz'),
        );
      },
    );

    test('an id that collides inside the session is drawn again', () async {
      jobs = manager(ids: _ScriptedIds(['aaaaaaaa', 'aaaaaaaa', 'bbbbbbbb']));

      final a = await startOk(FakeBackgroundProcess());
      final b = await startOk(FakeBackgroundProcess());

      expect(a.id, 'job_aaaaaaaa');
      expect(b.id, 'job_bbbbbbbb');
    });

    test('sequential ids match the id pattern', () async {
      final a = await startOk(FakeBackgroundProcess());
      final b = await startOk(FakeBackgroundProcess());

      expect(a.id, matches(RegExp(r'^job_[0-9a-z]{8}$')));
      expect(b.id, matches(RegExp(r'^job_[0-9a-z]{8}$')));
      expect(a.id, isNot(b.id));
    });

    test('the snapshot of a started job is running and complete', () async {
      final process = FakeBackgroundProcess(pid: 777);

      final job = await startOk(
        process,
        withSpec: spec(toolCallId: 'call-9', command: 'sleep 9', cwd: '/w'),
      );

      expect(job.state, JobState.running);
      expect(job.toolCallId, 'call-9');
      expect(job.command, 'sleep 9');
      expect(job.cwd, '/w');
      expect(job.pid, 777);
      expect(job.startedAt, clock.now());
      expect(job.endedAt, isNull);
      expect(job.exitCode, isNull);
      expect(job.killedBy, isNull);
      expect(job.outputBytes, 0);
      expect(jobs.lookup(job.id)?.id, job.id);
      expect(jobs.lookup('job_unknown'), isNull);
    });

    test('list keeps the start order and includes finished jobs', () async {
      final p1 = FakeBackgroundProcess();
      final a = await startOk(p1);
      final b = await startOk(FakeBackgroundProcess());
      await p1.exit();
      await pumpEventQueue();

      expect(jobs.list().map((j) => j.id), [a.id, b.id]);
      expect(jobs.list().first.state, JobState.exited);
    });
  });

  group('выход процесса', () {
    test('exit with a code: exited, code, endedAt, release once', () async {
      final process = FakeBackgroundProcess();
      final job = await startOk(process);
      await clock.elapse(const Duration(seconds: 3));

      await process.exit(exitCode: 1);
      await pumpEventQueue();

      final after = jobs.lookup(job.id)!;
      expect(after.state, JobState.exited);
      expect(after.exitCode, 1);
      expect(after.signal, isNull);
      expect(after.killedBy, isNull);
      expect(after.endedAt, clock.now());
      expect(process.releaseCalls, 1);
      expect(process.killCalls, 0);
    });

    test('exit by a signal not sent by the agent is still exited', () async {
      final process = FakeBackgroundProcess();
      final job = await startOk(process);

      await process.exit(exitCode: null, signal: 'SIGSEGV');
      await pumpEventQueue();

      final after = jobs.lookup(job.id)!;
      expect(after.state, JobState.exited);
      expect(after.signal, 'SIGSEGV');
    });

    test('output is read as is, positions are source bytes', () async {
      final process = FakeBackgroundProcess();
      final job = await startOk(process);

      process.emit('token=sk-test0000\n');
      await pumpEventQueue();
      final read = await jobs.read(job.id);

      expect(read.text, 'token=sk-test0000\n');
      expect(read.from, 0);
      expect(read.to, 18);
      expect(read.total, 18);
      expect(read.job.outputBytes, 18);
    });

    test('the unfinished last line is flushed at exit', () async {
      final process = FakeBackgroundProcess();
      final job = await startOk(process);

      process.emit('listening> ');
      await pumpEventQueue();
      await process.exit();
      await pumpEventQueue();

      expect((await jobs.read(job.id)).text, 'listening> ');
    });

    test('chunks after the terminal state are dropped', () async {
      final process = _LateProcess();
      final result = await jobs.start(spec(), process);
      final job = (result as Ok<JobSnapshot, String>).value;
      process.emit('first\n');
      await pumpEventQueue();
      process.finish(exitCode: 0);
      await pumpEventQueue();
      // Поток не закрыт: менеджер ждёт хвост не дольше killTimeout по Clock
      // (D6); после срока позднее — отбрасывается.
      await clock.elapse(const Duration(seconds: 5));
      await pumpEventQueue();

      process.emit('late\n');
      await pumpEventQueue();

      final read = await jobs.read(job.id);
      expect(read.text, 'first\n');
      expect(read.total, 6);
      expect(jobs.lookup(job.id)!.outputBytes, 6);
    });
  });

  group('дочитывание chunks (D6)', () {
    test('хвост, пришедший через несколько ходов после exited, не теряется '
        'при выходе', () async {
      final process = _LateProcess();
      final job =
          (await jobs.start(spec(), process) as Ok<JobSnapshot, String>).value;
      process.emit('head\n');
      process.finish(exitCode: 0);
      // Несколько ходов цикла событий: старая эвристика одного хода уже
      // закрыла бы приёмник.
      for (var i = 0; i < 5; i++) {
        await pumpEventQueue(times: 1);
      }
      process.emit('tail\n');
      await process.closeChunks();
      await pumpEventQueue();

      expect((await jobs.read(job.id)).text, 'head\ntail\n');
    });

    test('хвост не теряется при kill', () async {
      final process = _LateProcess();
      final job =
          (await jobs.start(spec(), process) as Ok<JobSnapshot, String>).value;
      final killing = jobs.kill(job.id, JobKillReason.model);
      for (var i = 0; i < 5; i++) {
        await pumpEventQueue(times: 1);
      }
      process.emit('tail\n');
      await process.closeChunks();
      await killing;

      expect((await jobs.read(job.id)).text, 'tail\n');
    });
  });

  group('гонки D4', () {
    test('kill then exit: killed stays, killedBy model, no notice', () async {
      final process = FakeBackgroundProcess(killHangs: true);
      final job = await startOk(process);

      final killing = jobs.kill(job.id, JobKillReason.model);
      // Переход выполнен синхронно, до первого await, и виден сразу.
      expect(jobs.lookup(job.id)!.state, JobState.killed);
      expect(jobs.lookup(job.id)!.killedBy, JobKillReason.model);
      await process.exit(exitCode: 0); // процесс успел выйти посреди kill
      await process.finishKill();
      final snapshot = await killing;

      expect(snapshot.state, JobState.killed);
      expect(snapshot.killedBy, JobKillReason.model);
      expect(jobs.lookup(job.id)!.state, JobState.killed);
      expect(jobs.pendingNotices, isEmpty);
      expect(process.killCalls, 1);
    });

    test(
      'exit then kill: the job is not touched, process not killed',
      () async {
        final process = FakeBackgroundProcess();
        final job = await startOk(process);
        await process.exit(exitCode: 2);
        await pumpEventQueue();

        final snapshot = await jobs.kill(job.id, JobKillReason.model);

        expect(snapshot.state, JobState.exited);
        expect(snapshot.exitCode, 2);
        expect(snapshot.killedBy, isNull);
        expect(process.killCalls, 0);
      },
    );

    test(
      'exit then the lifetime timer: the timer is gone, no transition',
      () async {
        final process = FakeBackgroundProcess();
        final job = await startOk(
          process,
          withSpec: spec(maxDuration: const Duration(seconds: 30)),
        );
        expect(clock.pendingTimers, 1);

        await process.exit(exitCode: 0);
        await pumpEventQueue();

        expect(
          clock.pendingTimers,
          0,
          reason: 'the timer is cancelled on exit',
        );
        await clock.elapse(const Duration(minutes: 5));
        expect(jobs.lookup(job.id)!.state, JobState.exited);
        expect(process.killCalls, 0);
      },
    );

    test('the lifetime timer then exit: timedOut stays', () async {
      final process = FakeBackgroundProcess();
      final job = await startOk(
        process,
        withSpec: spec(maxDuration: const Duration(seconds: 30)),
      );

      await clock.elapse(const Duration(seconds: 30));
      await process.exit(exitCode: 0);
      await pumpEventQueue();

      final after = jobs.lookup(job.id)!;
      expect(after.state, JobState.timedOut);
      expect(after.killedBy, JobKillReason.timeout);
    });

    test('kill racing closeAll: the first transition wins, one stop', () async {
      final process = FakeBackgroundProcess(killHangs: true);
      final job = await startOk(process);

      final killing = jobs.kill(job.id, JobKillReason.model);
      var closed = false;
      final closing = jobs.closeAll().then((_) => closed = true);
      await pumpEventQueue();
      expect(closed, isFalse, reason: 'closeAll waits for the same stop');

      await process.finishKill();
      final after = await killing;
      await closing;

      // После `closeAll` менеджер не держит задач (D6 change
      // `bound-background-job-memory`): итог — из ответа `kill`.
      expect(jobs.lookup(job.id), isNull);
      expect(after.state, JobState.killed);
      expect(after.killedBy, JobKillReason.model);
      expect(process.killCalls, 1, reason: 'kill() is called once per job');
    });

    test('closeAll then kill: the second call waits the same stop', () async {
      final process = FakeBackgroundProcess(killHangs: true);
      final job = await startOk(process);

      final closing = jobs.closeAll();
      final killing = jobs.kill(job.id, JobKillReason.model);
      await process.finishKill();
      await closing;
      final snapshot = await killing;

      expect(snapshot.killedBy, JobKillReason.sessionClose);
      expect(process.killCalls, 1);
    });
  });

  group('срок жизни', () {
    test(
      'maxDuration on the Clock of the test: timedOut and the tree stops',
      () async {
        final process = FakeBackgroundProcess();
        final job = await startOk(
          process,
          withSpec: spec(maxDuration: const Duration(minutes: 1)),
        );

        await clock.elapse(const Duration(seconds: 59));
        expect(jobs.lookup(job.id)!.state, JobState.running);
        await clock.elapse(const Duration(seconds: 1));
        await pumpEventQueue();

        final after = jobs.lookup(job.id)!;
        expect(after.state, JobState.timedOut);
        expect(after.killedBy, JobKillReason.timeout);
        expect(after.endedAt, clock.now());
        expect(process.killCalls, 1);
        expect(process.releaseCalls, 1);
      },
    );

    test('a timedOut job queues a notice', () async {
      final process = FakeBackgroundProcess();
      final job = await startOk(
        process,
        withSpec: spec(maxDuration: const Duration(seconds: 5)),
      );

      await clock.elapse(const Duration(seconds: 5));
      await pumpEventQueue();

      expect(jobs.pendingNotices.map((n) => n.id), [job.id]);
      expect(jobs.pendingNotices.single.job.state, JobState.timedOut);
    });
  });

  group('лимит max_running', () {
    test(
      'the limit refuses before spawn and start refuses with the same text',
      () async {
        jobs = manager(maxRunning: 2);
        await startOk(FakeBackgroundProcess());
        await startOk(FakeBackgroundProcess());

        const text =
            'Background job limit reached: at most 2 run at once. '
            'Stop one with job_kill or wait for a notice.';
        expect(jobs.startRefusal(), text);
        final third = FakeBackgroundProcess();
        final result = await jobs.start(spec(), third);

        expect(result, isA<Err<JobSnapshot, String>>());
        expect((result as Err<JobSnapshot, String>).error, text);
        expect(jobs.list(), hasLength(2));
        // Уже запущенный процесс при отказе не остаётся без владельца.
        expect(third.killCalls, 1);
        expect(third.releaseCalls, 1);
      },
    );

    test('a finished job frees its slot', () async {
      jobs = manager(maxRunning: 1);
      final first = FakeBackgroundProcess();
      await startOk(first);
      expect(jobs.startRefusal(), isNotNull);

      await first.exit();
      await pumpEventQueue();

      expect(jobs.startRefusal(), isNull);
      await startOk(FakeBackgroundProcess());
    });
  });

  group('курсор модели (D7)', () {
    Future<JobSnapshot> withOutput() async {
      final process = FakeBackgroundProcess();
      final job = await startOk(process);
      process.emit('one\ntwo\nthree\n'); // 4 + 4 + 6 байт
      await pumpEventQueue();
      return job;
    }

    test('read without offset and tail starts at 0 for a new job', () async {
      final job = await withOutput();

      final read = await jobs.read(job.id);

      expect(read.from, 0);
      expect(read.text, 'one\ntwo\nthree\n');
    });

    test('read without offset and tail starts at the cursor', () async {
      final job = await withOutput();
      jobs.advanceCursor(job.id, 4);

      final read = await jobs.read(job.id);

      expect(read.from, 4);
      expect(read.text, 'two\nthree\n');
    });

    test('read never moves the cursor', () async {
      final job = await withOutput();
      jobs.advanceCursor(job.id, 4);

      await jobs.read(job.id);
      await jobs.read(job.id, offset: 8);
      await jobs.read(job.id, tailLines: 1);
      final again = await jobs.read(job.id);

      expect(again.from, 4);
    });

    test('an explicit offset overrides the cursor', () async {
      final job = await withOutput();
      jobs.advanceCursor(job.id, 8);

      final read = await jobs.read(job.id, offset: 0);

      expect(read.from, 0);
    });

    test('advanceCursor is monotonic: a smaller value is ignored', () async {
      final job = await withOutput();

      jobs.advanceCursor(job.id, 8);
      jobs.advanceCursor(job.id, 4);
      jobs.advanceCursor(job.id, 0);

      expect((await jobs.read(job.id)).from, 8);
      jobs.advanceCursor(job.id, 14);
      expect((await jobs.read(job.id)).from, 14);
    });

    test('tail does not read the cursor', () async {
      final job = await withOutput();
      jobs.advanceCursor(job.id, 14);

      final read = await jobs.read(job.id, tailLines: 2);

      expect(read.text, 'two\nthree\n');
      expect(read.from, 4);
    });
  });

  group('гонка за последний слот (D4, две фазы)', () {
    test('both startRefusal are null, the second start is refused', () async {
      final ids = _ScriptedIds(['aaaaaaaa']); // вторая выдача id упала бы
      jobs = manager(maxRunning: 1, ids: ids);
      // Оба exec прошли startRefusal до своих spawn.
      expect(jobs.startRefusal(), isNull);
      expect(jobs.startRefusal(), isNull);
      final first = FakeBackgroundProcess();
      final second = FakeBackgroundProcess();

      final a = await jobs.start(spec(toolCallId: 'a'), first);
      final b = await jobs.start(spec(toolCallId: 'b'), second);

      expect(a, isA<Ok<JobSnapshot, String>>());
      expect(b, isA<Err<JobSnapshot, String>>());
      expect((b as Err<JobSnapshot, String>).error, contains('at most 1'));
      expect(jobs.list(), hasLength(1));
      expect(first.killCalls, 0);
      expect(second.killCalls, 1);
      expect(second.releaseCalls, 1);
      expect(ids.counts, hasLength(1), reason: 'id для отказа не выдан');
    });
  });

  group('закрытие', () {
    test(
      'closeAll stops running jobs in parallel; a stubborn one is killed after the timeout',
      () async {
        final polite = FakeBackgroundProcess();
        final stubborn = FakeBackgroundProcess(pid: 2, killHangs: true);
        final a = await startOk(polite);
        final b = await startOk(stubborn);

        var closed = false;
        final closing = jobs.closeAll().then((_) => closed = true);
        await clock.elapse(Duration.zero);

        expect(polite.killCalls, 1);
        expect(stubborn.killCalls, 1, reason: 'both stops start together');
        expect(closed, isFalse, reason: 'the stubborn job holds close');
        // Состояние меняется синхронно с началом закрытия; после `closeAll`
        // менеджер задач не держит (D6 change `bound-background-job-memory`).
        final during = [jobs.lookup(a.id)!, jobs.lookup(b.id)!];

        await clock.elapse(const Duration(seconds: 4, milliseconds: 999));
        expect(closed, isFalse);
        await clock.elapse(const Duration(milliseconds: 1));
        await closing;

        expect(closed, isTrue);
        for (final snapshot in during) {
          expect(snapshot.state, JobState.killed);
          expect(snapshot.killedBy, JobKillReason.sessionClose);
        }
        expect(jobs.list(), isEmpty);
        final timeouts = logger.eventsOf('job.kill_timeout');
        expect(timeouts, hasLength(1));
        expect(timeouts.single.level, LogLevel.warning);
        expect(timeouts.single.fields['job_id'], b.id);
      },
    );

    test('a job that stops in time gives no job.kill_timeout', () async {
      await startOk(FakeBackgroundProcess());

      await jobs.closeAll();

      expect(logger.eventsOf('job.kill_timeout'), isEmpty);
    });

    test('closeAll queues no notices (agent-runtime)', () async {
      await startOk(FakeBackgroundProcess());
      await startOk(FakeBackgroundProcess(pid: 2));

      await jobs.closeAll();

      expect(jobs.pendingNotices, isEmpty);
      expect(jobs.pendingNoticeCount, 0);
    });

    test('closeAll leaves finished jobs alone and is repeatable', () async {
      final done = FakeBackgroundProcess();
      final job = await startOk(done);
      await done.exit(exitCode: 0);
      await pumpEventQueue();

      await jobs.closeAll();
      await jobs.closeAll();

      expect(done.killCalls, 0);
      expect(jobs.lookup(job.id), isNull, reason: 'closed manager is empty');
    });

    test(
      'start after the close begins stops the process and registers nothing',
      () async {
        final running = FakeBackgroundProcess(killHangs: true);
        await startOk(running);
        final closing = jobs.closeAll();
        const text =
            'Background commands are not available: the session is closing.';
        expect(jobs.startRefusal(), text);

        final late = FakeBackgroundProcess();
        final result = await jobs.start(spec(), late);

        expect((result as Err<JobSnapshot, String>).error, text);
        expect(late.killCalls, 1);
        expect(late.releaseCalls, 1);
        expect(jobs.list(), hasLength(1));
        await running.finishKill();
        await closing;
        expect(jobs.startRefusal(), text);
      },
    );
  });

  group('ошибки порта не теряются (§12)', () {
    test('синхронный сбой kill сохраняет слот до выхода процесса', () async {
      jobs = manager(maxRunning: 1);
      final process = FakeBackgroundProcess(killThrowsSync: true);
      final job = await startOk(process);

      await jobs.kill(job.id, JobKillReason.model);

      final log = logger.eventsOf('job.kill_failed').single;
      expect(log.fields, {'job_id': job.id});
      expect(log.error, isNull);
      expect(process.killCalls, 1);
      expect(process.releaseCalls, 1);
      expect(jobs.startRefusal(), isNotNull);
      await process.exit(signal: 'SIGKILL');
      await clock.elapse(const Duration(seconds: 6));
      expect(jobs.startRefusal(), isNull);
      expect(logger.eventsOf('job.kill_timeout'), isEmpty);
    });

    test(
      'синхронный сбой kill при отказе в регистрации не мешает release',
      () async {
        jobs = manager(maxRunning: 1);
        await startOk(FakeBackgroundProcess());
        final refused = FakeBackgroundProcess(killThrowsSync: true);

        final result = await jobs.start(spec(toolCallId: 'late'), refused);

        expect(result, isA<Err<JobSnapshot, String>>());
        final log = logger.eventsOf('job.kill_failed').single;
        expect(log.fields, {'tool_call_id': 'late'});
        expect(log.error, isNull);
        expect(refused.killCalls, 1);
        expect(refused.releaseCalls, 1);
        await refused.exit(signal: 'SIGKILL');
        await clock.elapse(const Duration(seconds: 6));
        expect(logger.eventsOf('job.kill_timeout'), isEmpty);
      },
    );

    test('kill() бросает до сигнала: лог job.kill_failed без текста ошибки, '
        'слот занят до выхода процесса и освобождается после', () async {
      jobs = manager(maxRunning: 1);
      final process = FakeBackgroundProcess(killThrows: true);
      final job = await startOk(process);

      await jobs.kill(job.id, JobKillReason.model);

      final logs = logger.eventsOf('job.kill_failed');
      expect(logs, hasLength(1));
      expect(logs.single.level, LogLevel.warning);
      expect(logs.single.fields, {'job_id': job.id});
      expect(logs.single.error, isNull);
      expect(jobs.lookup(job.id)!.state, JobState.killed);
      expect(
        jobs.startRefusal(),
        isNotNull,
        reason: 'сигнала не было: процесс мог остаться жить',
      );
      expect(process.releaseCalls, 1);

      // Окно killTimeout (5 с) проходит, а процесс жив: слот не освобождается
      // по таймеру и таймаут не логируется — сигнала не было (D4).
      await clock.elapse(const Duration(seconds: 6));
      expect(jobs.startRefusal(), contains('at most 1'));
      expect(logger.eventsOf('job.kill_timeout'), isEmpty);

      await process.exit(signal: 'SIGKILL');
      await pumpEventQueue();

      expect(jobs.startRefusal(), isNull);
    });

    test('kill() бросает, затем exited завершается ошибкой: лог '
        'job.exit_unknown, слот освобождён', () async {
      jobs = manager(maxRunning: 1);
      final process = FakeBackgroundProcess(killThrows: true);
      final job = await startOk(process);

      await jobs.kill(job.id, JobKillReason.model);
      expect(jobs.startRefusal(), isNotNull);

      process.failExited(StateError('boom'));
      await pumpEventQueue();

      final logs = logger.eventsOf('job.exit_unknown');
      expect(logs, hasLength(1));
      expect(logs.single.fields['job_id'], job.id);
      expect(jobs.startRefusal(), isNull);
    });

    test('kill() бросает: closeAll не виснет (слоты после закрытия '
        'не важны)', () async {
      jobs = manager(maxRunning: 1);
      final process = FakeBackgroundProcess(killThrows: true);
      await startOk(process);

      await jobs.closeAll();

      expect(logger.eventsOf('job.kill_failed'), hasLength(1));
    });

    test('exited завершился ошибкой: лог job.exit_unknown, задача exited '
        'без кода', () async {
      final process = FakeBackgroundProcess();
      final job = await startOk(process);

      process.failExited(StateError('boom'));
      await pumpEventQueue();

      final logs = logger.eventsOf('job.exit_unknown');
      expect(logs, hasLength(1));
      expect(logs.single.level, LogLevel.warning);
      expect(logs.single.fields['job_id'], job.id);
      expect(jobs.lookup(job.id)!.state, JobState.exited);
    });

    test('ошибка потока chunks: лог job.output_error', () async {
      final process = FakeBackgroundProcess();
      final job = await startOk(process);

      process.emitError(StateError('boom'));
      await pumpEventQueue();

      final logs = logger.eventsOf('job.output_error');
      expect(logs, hasLength(1));
      expect(logs.single.level, LogLevel.warning);
      expect(logs.single.fields['job_id'], job.id);
    });

    test(
      'release() бросает: лог job.release_failed, остановка завершается',
      () async {
        final process = FakeBackgroundProcess(releaseThrows: true);
        final job = await startOk(process);

        await jobs.kill(job.id, JobKillReason.model);

        final logs = logger.eventsOf('job.release_failed');
        expect(logs, hasLength(1));
        expect(logs.single.level, LogLevel.warning);
        expect(logs.single.fields['job_id'], job.id);
      },
    );

    test(
      'отказ start: истечение killTimeout и сбой kill() логируются',
      () async {
        jobs = manager(maxRunning: 1);
        await startOk(FakeBackgroundProcess());
        final stubborn = FakeBackgroundProcess(killHangs: true);

        final refused = jobs.start(spec(toolCallId: 'late'), stubborn);
        await clock.elapse(const Duration(seconds: 5));
        await refused;

        final logs = logger.eventsOf('job.kill_timeout');
        expect(logs, hasLength(1));
        expect(logs.single.fields['tool_call_id'], 'late');

        final broken = FakeBackgroundProcess(killThrows: true);
        await jobs.start(spec(toolCallId: 'late2'), broken);
        expect(logger.eventsOf('job.kill_failed'), hasLength(1));
      },
    );

    test('closeAll закрывает noticesChanged', () async {
      final done = jobs.noticesChanged.toList();

      await jobs.closeAll();

      await done;
    });
  });

  group('слот до конца остановки (D4, «Что занимает слот»)', () {
    /// Лимит 1, чтобы занятость слота была видна по `startRefusal`.
    Future<void> expectSlotHeldUntilKillTimeout(
      FakeBackgroundProcess process,
      void Function() stop,
    ) async {
      stop();
      await clock.elapse(Duration.zero);
      expect(process.killCalls, 1);
      expect(jobs.startRefusal(), isNotNull, reason: 'kill ещё не вернулся');
      expect(logger.eventsOf('job.kill_timeout'), isEmpty);

      await clock.elapse(const Duration(seconds: 4, milliseconds: 999));
      expect(jobs.startRefusal(), isNotNull);
      await clock.elapse(const Duration(milliseconds: 1));
      await pumpEventQueue();

      expect(jobs.startRefusal(), isNull, reason: 'срок остановки истёк');
      expect(logger.eventsOf('job.kill_timeout'), hasLength(1));
    }

    test('job_kill of a stubborn process holds the slot for 5 s', () async {
      jobs = manager(maxRunning: 1);
      final process = FakeBackgroundProcess(killHangs: true);
      final job = await startOk(process);

      await expectSlotHeldUntilKillTimeout(
        process,
        () => unawaited(jobs.kill(job.id, JobKillReason.model)),
      );
      expect(jobs.lookup(job.id)!.state, JobState.killed);
    });

    test('a timedOut stubborn process holds the slot for 5 s', () async {
      jobs = manager(maxRunning: 1);
      final process = FakeBackgroundProcess(killHangs: true);
      final job = await startOk(
        process,
        withSpec: spec(maxDuration: const Duration(seconds: 10)),
      );

      await expectSlotHeldUntilKillTimeout(
        process,
        () => unawaited(clock.elapse(const Duration(seconds: 10))),
      );
      expect(jobs.lookup(job.id)!.state, JobState.timedOut);
    });

    test('a process that exited by itself frees the slot at once', () async {
      jobs = manager(maxRunning: 1);
      final process = FakeBackgroundProcess();
      await startOk(process);

      await process.exit(exitCode: 0);
      await pumpEventQueue();

      expect(jobs.startRefusal(), isNull);
    });
  });

  group('уведомления', () {
    test('an exited job queues one notice with the output tail', () async {
      final process = FakeBackgroundProcess();
      final job = await startOk(process);
      process.emit('boom\n');
      await pumpEventQueue();

      await process.exit(exitCode: 1);
      await pumpEventQueue();

      expect(jobs.pendingNoticeCount, 1);
      final notice = jobs.pendingNotices.single;
      expect(notice.id, job.id);
      expect(notice.job.state, JobState.exited);
      expect(notice.job.exitCode, 1);
      expect(notice.tail, 'boom\n');
      expect(notice.settledAt, clock.now());
    });

    test('the tail is the last 20 lines, whole, at most 2048 bytes', () async {
      final process = FakeBackgroundProcess();
      await startOk(process);
      for (var i = 0; i < 30; i++) {
        process.emit('row-${i.toString().padLeft(2, '0')}\n');
      }
      await pumpEventQueue();
      await process.exit(exitCode: 1);
      await pumpEventQueue();

      final tail = jobs.pendingNotices.single.tail;

      expect(tail.split('\n').where((l) => l.isNotEmpty), [
        for (var i = 10; i < 30; i++) 'row-${i.toString().padLeft(2, '0')}',
      ]);
    });

    test('a long tail is cut to 2048 bytes on a line boundary', () async {
      final process = FakeBackgroundProcess();
      await startOk(process);
      for (var i = 0; i < 20; i++) {
        process.emit('${i.toString().padLeft(3, '0')}${'x' * 196}\n'); // 200
      }
      await pumpEventQueue();
      await process.exit(exitCode: 1);
      await pumpEventQueue();

      final tail = jobs.pendingNotices.single.tail;

      expect(tail.length, lessThanOrEqualTo(2048));
      expect(tail, endsWith('019${'x' * 196}\n'));
      expect(tail, matches(RegExp(r'^\d{3}x')));
    });

    test('a single line longer than 2048 bytes gives its last bytes', () async {
      final process = FakeBackgroundProcess();
      await startOk(process);
      process.emit('${'x' * 5000}\n');
      await pumpEventQueue();
      await process.exit(exitCode: 1);
      await pumpEventQueue();

      final tail = jobs.pendingNotices.single.tail;

      expect(utf8.encode(tail).length, 2048);
      expect(tail, '${'x' * 2047}\n');
    });

    test('a long Cyrillic line is cut on a character boundary', () async {
      final process = FakeBackgroundProcess();
      await startOk(process);
      process.emit('${'я' * 3000}\n'); // 6001 байт
      await pumpEventQueue();
      await process.exit(exitCode: 1);
      await pumpEventQueue();

      final tail = jobs.pendingNotices.single.tail;

      expect(utf8.encode(tail).length, lessThanOrEqualTo(2048));
      expect(tail, matches(RegExp(r'^я+\n$')));
      expect(tail.length, greaterThan(1000));
    });

    test('job_kill by the model queues no notice', () async {
      final process = FakeBackgroundProcess();
      final job = await startOk(process);

      await jobs.kill(job.id, JobKillReason.model);
      await pumpEventQueue();

      expect(jobs.pendingNotices, isEmpty);
      expect(jobs.pendingNoticeCount, 0);
    });

    test('notices are FIFO by settledAt', () async {
      final p1 = FakeBackgroundProcess();
      final p2 = FakeBackgroundProcess();
      final a = await startOk(p1);
      final b = await startOk(p2);

      await p2.exit(exitCode: 0);
      await pumpEventQueue();
      await clock.elapse(const Duration(seconds: 1));
      await p1.exit(exitCode: 0);
      await pumpEventQueue();

      expect(jobs.pendingNotices.map((n) => n.id), [b.id, a.id]);
    });

    test('a notice stays queued until it is acknowledged', () async {
      final process = FakeBackgroundProcess();
      final job = await startOk(process);
      await process.exit(exitCode: 0);
      await pumpEventQueue();

      expect(jobs.pendingNotices, hasLength(1));
      expect(
        jobs.pendingNotices,
        hasLength(1),
        reason: 'reading does not drain',
      );
      jobs.acknowledgeNotice(job.id);

      expect(jobs.pendingNotices, isEmpty);
      expect(jobs.pendingNoticeCount, 0);
      jobs.acknowledgeNotice(job.id); // повтор безвреден
    });

    test('noticesChanged fires on enqueue and on acknowledge', () async {
      final process = FakeBackgroundProcess();
      final job = await startOk(process);
      var changes = 0;
      final sub = jobs.noticesChanged.listen((_) => changes++);

      await process.exit(exitCode: 0);
      await pumpEventQueue();
      expect(changes, 1);
      jobs.acknowledgeNotice(job.id);
      await pumpEventQueue();

      expect(changes, 2);
      await sub.cancel();
    });
  });

  group('чтение вывода', () {
    test('read from an offset and tail follow the sink', () async {
      final process = FakeBackgroundProcess();
      final job = await startOk(process);
      process.emit('one\ntwo\nthree\n');
      await pumpEventQueue();

      final from = await jobs.read(job.id, offset: 4);
      final tail = await jobs.read(job.id, tailLines: 1);

      expect(from.text, 'two\nthree\n');
      expect(from.from, 4);
      expect(tail.text, 'three\n');
      expect(tail.from, 8);
      expect(tail.total, 14);
    });

    test('wait returns at once when output arrives', () async {
      final process = FakeBackgroundProcess();
      final job = await startOk(process);

      final waiting = jobs.read(
        job.id,
        offset: 0,
        wait: const Duration(seconds: 10),
      );
      process.emit('ready\n');

      expect((await waiting).text, 'ready\n');
      expect(clock.elapsed, Duration.zero);
    });

    test('wait ends by the Clock of the test without output', () async {
      final process = FakeBackgroundProcess();
      final job = await startOk(process);

      final waiting = jobs.read(
        job.id,
        offset: 0,
        wait: const Duration(seconds: 10),
      );
      await clock.elapse(const Duration(seconds: 10));
      final read = await waiting;

      expect(read.text, isEmpty);
      expect(read.job.state, JobState.running);
    });

    test('wait ends when the job reaches a terminal state', () async {
      final process = FakeBackgroundProcess();
      final job = await startOk(process);

      final waiting = jobs.read(
        job.id,
        offset: 0,
        wait: const Duration(seconds: 10),
      );
      await process.exit(exitCode: 3);
      final read = await waiting;

      expect(read.job.state, JobState.exited);
      expect(read.job.exitCode, 3);
    });

    test('wait is lifted by the cancel token without an error', () async {
      final process = FakeBackgroundProcess();
      final job = await startOk(process);
      final source = CancelTokenSource();

      final waiting = jobs.read(
        job.id,
        offset: 0,
        wait: const Duration(seconds: 10),
        cancel: source.token,
      );
      source.cancel();
      final read = await waiting;

      expect(read.text, isEmpty);
      expect(read.job.state, JobState.running);
      expect(clock.pendingTimers, 1, reason: 'only the lifetime timer is left');
    });
  });

  // Задача 2.8 (design.md change `add-background-jobs`, D13.2, D13.3, D13.9).
  group('проба и журнал: сроки и сбои подписчика (2.8)', () {
    const sessionId = SessionId('01JB8Q2W6R9T3M5K7N1P4X8Z0C');
    final startedAt = DateTime.utc(2026, 10, 21, 8, 2, 0, 600);

    JobManager journaled({
      ProcessProbe? probe,
      required Future<void> Function(AgentEvent event) emit,
    }) => JobManager(
      clock: clock,
      ids: SequentialIdGenerator(),
      logger: logger,
      sessionId: sessionId,
      probe: probe,
      emit: emit,
    );

    JobStarted? startedOf(List<AgentEvent> events) =>
        events.whereType<JobStarted>().firstOrNull;

    test('startTime бросает: запуск удался, JobStarted без processStart '
        '(процесс при восстановлении не опознается)', () async {
      final events = <AgentEvent>[];
      jobs = journaled(
        probe: FakeProcessProbe(
          pid: 7,
          onStartTime: (pid, call) async => throw StateError('ps failed'),
        ),
        emit: (event) async => events.add(event),
      );

      final job = await startOk(FakeBackgroundProcess());

      expect(job.state, JobState.running);
      expect(startedOf(events)!.processStart, isNull);
      expect(startedOf(events)!.host, 'host-a');
    });

    test('startTime зависает: start ждёт не дольше 5 с по часам теста и '
        'возвращает Ok без processStart', () async {
      final events = <AgentEvent>[];
      jobs = journaled(
        probe: FakeProcessProbe(
          pid: 7,
          onStartTime: (pid, call) => never<DateTime?>(),
        ),
        emit: (event) async => events.add(event),
      );
      var done = false;
      final starting = jobs
          .start(spec(), FakeBackgroundProcess())
          .then((r) => done = r is Ok<JobSnapshot, String>);

      await pumpEventQueue();
      await clock.elapse(const Duration(milliseconds: 4900));
      expect(done, isFalse, reason: 'срок ещё не истёк');
      await clock.elapse(const Duration(milliseconds: 200));
      await pumpEventQueue();

      expect(done, isTrue, reason: 'start не должен ждать зависшую пробу');
      await starting;
      expect(startedOf(events)!.processStart, isNull);
    });

    test('startTime отвечает: processStart — целые секунды UTC '
        '(охранный тест)', () async {
      final events = <AgentEvent>[];
      jobs = journaled(
        probe: FakeProcessProbe(pid: 7, alive: {4242: startedAt}),
        emit: (event) async => events.add(event),
      );

      await startOk(FakeBackgroundProcess());

      expect(startedOf(events)!.processStart, DateTime.utc(2026, 10, 21, 8, 2));
    });

    test('подписчик emit бросает на JobStarted: запуск не отменён, лог '
        'job.emit_failed с job_id без текста ошибки, процесс жив '
        '(охранный тест D13.3)', () async {
      jobs = journaled(
        emit: (event) async => throw StateError('secret-subscriber-text'),
      );
      final process = FakeBackgroundProcess();

      final job = await startOk(process);

      expect(job.state, JobState.running);
      expect(process.killCalls, 0);
      final failed = logger.eventsOf('job.emit_failed');
      expect(failed.map((r) => r.fields['job_id']), [job.id]);
      expect(failed.single.level, LogLevel.warning);
      expect(failed.single.fields.toString(), isNot(contains('secret')));
      expect(failed.single.error, isNull);
    });

    test('подписчик emit бросает на JobSettled: остановка доведена до '
        'конца, done завершается, процесс освобождён, лог emit_failed '
        '(охранный тест D13.3)', () async {
      jobs = journaled(
        emit: (event) async {
          if (event is JobSettled) throw StateError('subscriber');
        },
      );
      final process = FakeBackgroundProcess();
      final job = await startOk(process);

      final killed = await jobs.kill(job.id, JobKillReason.model);

      expect(killed.state, JobState.killed);
      expect(process.releaseCalls, 1);
      expect(logger.eventsOf('job.emit_failed'), hasLength(1));
      expect(logger.eventsOf('job.end'), hasLength(1));
    });

    test('подписчик emit бросает на JobSettled при выходе процесса: '
        'уведомление всё равно встало в очередь (охранный тест)', () async {
      jobs = journaled(
        emit: (event) async {
          if (event is JobSettled) throw StateError('subscriber');
        },
      );
      final process = FakeBackgroundProcess();
      await startOk(process);

      await process.exit(exitCode: 1);
      await pumpEventQueue();

      expect(jobs.pendingNoticeCount, 1);
      expect(logger.eventsOf('job.emit_failed'), hasLength(1));
    });
  });

  // Change `bound-background-job-memory`, задача 1.4 (design.md, D3, D6;
  // agent-runtime «Память фоновых задач сессии»): ступени удержания вывода.
  group(
    'память вывода: ступени удержания (bound-background-job-memory, D3)',
    () {
      final line = '${'o' * 99}\n';

      /// Запускает задачу, выводит [output], завершает её выходом и даёт часам
      /// шаг, чтобы `endedAt` задач различались.
      Future<(JobSnapshot, FakeBackgroundProcess)> runToExit(
        String output, {
        FakeBackgroundProcess? process,
        bool exit = true,
      }) async {
        final p = process ?? FakeBackgroundProcess();
        final job = await startOk(p);
        if (output.isNotEmpty) p.emit(output);
        await pumpEventQueue();
        if (exit) {
          await p.exit(exitCode: 0);
          await pumpEventQueue();
          await clock.elapse(const Duration(seconds: 1));
        }
        return (job, p);
      }

      Future<void> finishAcked(String output) async {
        final (job, _) = await runToExit(output);
        jobs.acknowledgeNotice(job.id);
      }

      test('a new job compacts the earliest finished ring above max_running, '
          'before it is registered', () async {
        jobs = manager(maxRunning: 2, bufferBytes: 65536);
        final (a, _) = await runToExit(line * 600);
        final (b, _) = await runToExit(line * 600);
        expect(logger.eventsOf('job.output_compacted'), isEmpty);

        await startOk(FakeBackgroundProcess());

        final readA = await jobs.read(a.id, offset: 0);
        expect(readA.gaps, hasLength(1));
        expect(readA.gaps.single.$1, 0);
        expect(readA.gaps.single.$2, greaterThanOrEqualTo(60000 - 16384));
        expect(utf8.encode(readA.text).length, lessThanOrEqualTo(16384));
        expect(readA.total, 60000);
        expect((await jobs.read(b.id, offset: 0)).gaps, isEmpty);
        final record = logger.eventsOf('job.output_compacted').single;
        expect(record.level, LogLevel.info);
        expect(record.fields['job_id'], a.id);
        expect(record.fields['output_bytes'], 60000);
        expect(record.fields['kept_bytes'], lessThanOrEqualTo(16384));
        final everything = logger.records.map((r) => r.toString()).join('\n');
        expect(everything, isNot(contains('oooooooooo')));
        expect(everything, isNot(contains('flutter run')));
        expect(everything, isNot(contains('/proj')));
      });

      test('running jobs keep their full rings', () async {
        jobs = manager(maxRunning: 2, bufferBytes: 65536);
        final (running, _) = await runToExit(line * 600, exit: false);
        final (done, _) = await runToExit(line * 600);

        await startOk(FakeBackgroundProcess());

        expect((await jobs.read(running.id, offset: 0)).gaps, isEmpty);
        expect((await jobs.read(done.id, offset: 0)).gaps, isNotEmpty);
        expect(logger.eventsOf('job.output_compacted'), hasLength(1));
      });

      test('the 33rd finished job forgets the earliest: gone from list and '
          'lookup, its id is not reused', () async {
        final ids = _ScriptedIds([
          for (var i = 0; i < 33; i++) i.toString().padLeft(8, '0'),
          '00000000', // забытый id выдаётся снова: менеджер его отвергает
          'zzzzzzzz',
        ]);
        jobs = manager(maxRunning: 1, ids: ids);
        final (first, _) = await runToExit('out\n');
        jobs.acknowledgeNotice(first.id);
        for (var i = 1; i < 33; i++) {
          await finishAcked('out\n');
        }

        expect(jobs.list(), hasLength(32));
        expect(jobs.lookup(first.id), isNull);
        expect(jobs.list().map((j) => j.id), isNot(contains(first.id)));
        final forgotten = logger.eventsOf('job.forgotten').single;
        expect(forgotten.level, LogLevel.info);
        expect(forgotten.fields, {'job_id': first.id});
        final next = await startOk(FakeBackgroundProcess());
        expect(next.id, 'job_zzzzzzzz');
        expect(ids.counts, hasLength(35));
      });

      test('a pending notice keeps a job; after the acknowledgement and the '
          'next completion it is forgotten', () async {
        jobs = manager(maxRunning: 1);
        final (first, _) = await runToExit('out\n'); // уведомление в очереди
        for (var i = 1; i < 33; i++) {
          await finishAcked('out\n');
        }

        expect(jobs.lookup(first.id), isNotNull);
        expect(jobs.list().first.id, first.id);
        expect(jobs.list(), hasLength(32), reason: 'самая ранняя из остальных');
        expect(logger.eventsOf('job.forgotten'), hasLength(1));

        jobs.acknowledgeNotice(first.id);
        // Завершённых ровно предел: подтверждение само ничего не забывает.
        expect(jobs.lookup(first.id), isNotNull);
        await finishAcked('out\n');

        expect(jobs.lookup(first.id), isNull);
        expect(jobs.list(), hasLength(32));
      });

      test('the limit exceeded only by pinned jobs: the acknowledgement '
          'forgets the earliest at once', () async {
        jobs = manager(maxRunning: 1);
        final (first, _) = await runToExit('out\n');
        for (var i = 1; i < 33; i++) {
          await runToExit('out\n'); // 33 завершённых, все с уведомлением
        }
        expect(jobs.lookup(first.id), isNotNull, reason: 'закреплена');
        expect(jobs.list(), hasLength(33));

        jobs.acknowledgeNotice(first.id);

        // Не ждём следующего завершения: закрепление снято, предел превышен.
        expect(jobs.lookup(first.id), isNull);
        expect(jobs.list(), hasLength(32));
      });

      test('a slot holder above the limit is forgotten when its process '
          'exits', () async {
        jobs = manager(maxRunning: 2, bufferBytes: 65536);
        final stuck = FakeBackgroundProcess(killThrows: true);
        final first = await startOk(stuck);
        await jobs.kill(first.id, JobKillReason.model);
        await clock.elapse(const Duration(seconds: 1));
        for (var i = 0; i < 32; i++) {
          await runToExit('out\n'); // 33 завершённых, все закреплены
        }
        expect(jobs.lookup(first.id), isNotNull, reason: 'держит слот');
        expect(jobs.list(), hasLength(33));

        await stuck.exit(exitCode: 0);
        await pumpEventQueue();

        expect(jobs.lookup(first.id), isNull);
        expect(jobs.list(), hasLength(32));
      });

      test('a job that holds the slot after a failed kill() is not forgotten '
          'until its process exits', () async {
        jobs = manager(maxRunning: 2, bufferBytes: 65536);
        final stuck = FakeBackgroundProcess(killThrows: true);
        final first = await startOk(stuck);
        stuck.emit(line * 600);
        await pumpEventQueue();
        await jobs.kill(first.id, JobKillReason.model);
        await clock.elapse(const Duration(seconds: 1));
        expect(jobs.startRefusal(), isNull, reason: 'второй слот свободен');

        final seconds = <JobId>[];
        for (var i = 0; i < 32; i++) {
          final (job, _) = await runToExit('out\n');
          jobs.acknowledgeNotice(job.id);
          seconds.add(job.id);
        }

        expect(jobs.lookup(first.id), isNotNull, reason: 'держит слот');
        expect(jobs.lookup(seconds.first), isNull, reason: 'самая ранняя');
        expect(jobs.list(), hasLength(32));
        expect((await jobs.read(first.id, offset: 0)).gaps, isNotEmpty);
        expect(
          logger.eventsOf('job.output_compacted').first.fields['job_id'],
          first.id,
        );

        await stuck.exit(exitCode: 0);
        await pumpEventQueue();
        expect(jobs.lookup(first.id), isNotNull, reason: 'предел не превышен');
        final (last, _) = await runToExit('out\n');
        jobs.acknowledgeNotice(last.id);

        expect(jobs.lookup(first.id), isNull);
        expect(jobs.lookup(last.id), isNotNull);
      });
    },
  );

  group('логи без команды, cwd и вывода (D9)', () {
    test('job.start and job.end carry ids, codes and counts only', () async {
      final process = FakeBackgroundProcess(pid: 31337);
      final job = await startOk(
        process,
        withSpec: spec(
          toolCallId: 'call-7',
          command: 'printf secret-command',
          cwd: '/secret/dir',
        ),
      );
      process.emit('token=sk-test0000\n');
      await pumpEventQueue();
      await clock.elapse(const Duration(milliseconds: 1500));

      await process.exit(exitCode: 1);
      await pumpEventQueue();

      final start = logger.eventsOf('job.start').single;
      expect(start.level, LogLevel.info);
      expect(start.fields['job_id'], job.id);
      expect(start.fields['tool_call_id'], 'call-7');
      expect(start.fields['pid'], 31337);
      final end = logger.eventsOf('job.end').single;
      expect(end.level, LogLevel.info);
      expect(end.fields['job_id'], job.id);
      expect(end.fields['state'], 'exited');
      expect(end.fields['exit_code'], 1);
      expect(end.fields['duration_ms'], 1500);
      expect(end.fields['output_bytes'], 18);
      final everything = logger.records.map((r) => r.toString()).join('\n');
      expect(everything, isNot(contains('secret-command')));
      expect(everything, isNot(contains('/secret/dir')));
      expect(everything, isNot(contains('sk-test0000')));
    });

    test('job.start carries kind local for a local process '
        '(D15, задача 3.2a)', () async {
      await startOk(FakeBackgroundProcess());

      expect(logger.eventsOf('job.start').single.fields['kind'], 'local');
    });

    test('job.end of a model kill names who stopped it', () async {
      final job = await startOk(FakeBackgroundProcess());

      await jobs.kill(job.id, JobKillReason.model);

      final end = logger.eventsOf('job.end').single;
      expect(end.fields['state'], 'killed');
      expect(end.fields['killed_by'], 'model');
    });
  });

  // Итерация 1 change `stream-background-job-output` (D7, D15; agent-runtime
  // «Доступ хоста к фоновым задачам сессии»; задача 1.1, красный тест до 1.2).
  // Красные: нет `JobKillReason.user`, `JobManager.slice`, `outputChanged`.
  group('срез и сигнал вывода для хоста (D15)', () {
    test('slice отдаёт текст с позиции from, from и total в байтах', () async {
      final process = FakeBackgroundProcess();
      final job = await startOk(process);
      process.emit('hello\nworld\n');
      await pumpEventQueue();

      final slice = jobs.slice(job.id, from: 6, maxBytes: 1024);

      expect(slice.text, 'world\n');
      expect(slice.from, 6);
      expect(slice.total, 12);
    });

    test('slice режет по maxBytes целыми символами UTF-8', () async {
      final process = FakeBackgroundProcess();
      final job = await startOk(process);
      process.emit('ёё'); // 4 байта: два символа по 2 байта
      // Строка без перевода сбрасывается в кольцо после паузы (D7).
      await clock.elapse(const Duration(milliseconds: 250));
      await pumpEventQueue();

      // 3 байта вмещают только один целый символ.
      final slice = jobs.slice(job.id, from: 0, maxBytes: 3);

      expect(slice.text, 'ё');
      expect(slice.from, 0);
      expect(slice.total, 4);
    });

    test('вытесненная позиция: срез начинается с начала кольца, без заметки '
        'о потере', () async {
      jobs = JobManager(
        clock: clock,
        ids: SequentialIdGenerator(),
        logger: logger,
        bufferBytes: 16,
      );
      final process = FakeBackgroundProcess();
      final job = await startOk(process);
      process.emit('0123456789' * 4); // 40 байт в кольце на 16
      // Строка без перевода сбрасывается в кольцо после паузы (D7).
      await clock.elapse(const Duration(milliseconds: 250));
      await pumpEventQueue();

      final slice = jobs.slice(job.id, from: 0, maxBytes: 64);

      expect(slice.from, greaterThan(0));
      expect(slice.total, 40);
      expect(slice.text, isNotEmpty);
      expect('0123456789' * 4, endsWith(slice.text));
      expect(slice.text, isNot(contains('output')));
    });

    test(
      'outputChanged выдаёт JobId при появлении вывода, без данных',
      () async {
        final process = FakeBackgroundProcess();
        final job = await startOk(process);
        final seen = <JobId>[];
        final sub = jobs.outputChanged.listen(seen.add);

        process.emit('hello\n');
        await pumpEventQueue();
        await sub.cancel();

        expect(seen, isNotEmpty);
        expect(seen.toSet(), {job.id});
      },
    );

    test('slice и outputChanged не двигают курсор job_output модели', () async {
      final process = FakeBackgroundProcess();
      final job = await startOk(process);
      process.emit('hello\nworld\n');
      await pumpEventQueue();

      jobs.slice(job.id, from: 6, maxBytes: 1024);
      final read = await jobs.read(job.id);

      expect(read.from, 0);
      expect(read.text, 'hello\nworld\n');
    });
  });

  group('остановка пользователем (D7, D15)', () {
    test('kill(user): killed, killedBy user, процесс остановлен, одно '
        'уведомление', () async {
      final process = FakeBackgroundProcess();
      final job = await startOk(process);

      final after = await jobs.kill(job.id, JobKillReason.user);

      expect(after.state, JobState.killed);
      expect(after.killedBy, JobKillReason.user);
      expect(process.killCalls, 1);
      expect(jobs.pendingNoticeCount, 1);
      expect(
        formatJobNotice(jobs.pendingNotices.single),
        contains('The background command was stopped by the user.'),
      );
    });

    test('повторный kill(user): тот же снимок, без новых действий и '
        'уведомлений', () async {
      final process = FakeBackgroundProcess();
      final job = await startOk(process);
      final first = await jobs.kill(job.id, JobKillReason.user);

      final second = await jobs.kill(job.id, JobKillReason.user);

      expect(second.state, first.state);
      expect(second.killedBy, JobKillReason.user);
      expect(process.killCalls, 1);
      expect(jobs.pendingNoticeCount, 1);
    });

    test('kill(user) не двигает курсор модели', () async {
      final process = FakeBackgroundProcess();
      final job = await startOk(process);
      process.emit('hello\n');
      await pumpEventQueue();

      await jobs.kill(job.id, JobKillReason.user);

      expect((await jobs.read(job.id)).from, 0);
    });
  });
}

/// IdGenerator со сценарием для `nextChars`; запоминает `count` и `alphabet`.
final class _ScriptedIds implements IdGenerator {
  _ScriptedIds(this._chars);

  final List<String> _chars;
  final counts = <int>[];
  final alphabets = <String>[];
  var _next = 0;

  @override
  String nextId() => 'id-${_next++}';

  @override
  String nextChars(int count, String alphabet) {
    counts.add(count);
    alphabets.add(alphabet);
    return _chars[_next++];
  }
}

/// Процесс, у которого поток чанков не закрывается при выходе: так видно, что
/// менеджер сам отбрасывает вывод после терминального состояния.
final class _LateProcess implements BackgroundProcess {
  final _chunks = StreamController<String>();
  final _exited = Completer<ExecExit>();

  @override
  BackgroundEnvKind get kind => BackgroundEnvKind.local;

  @override
  BackgroundOutputSource get outputSource => BackgroundOutputSource.stream;

  @override
  int? get pid => 1;

  @override
  String? get terminalId => null;

  @override
  Future<Result<TerminalSnapshot, ExecError>> snapshot() async =>
      const Err(ExecError(ExecErrorCode.unknown));

  @override
  Stream<String> get chunks => _chunks.stream;

  @override
  Future<ExecExit> get exited => _exited.future;

  void emit(String chunk) => _chunks.add(chunk);

  /// Закрывает поток чанков (после `exited`, если тест так хочет).
  Future<void> closeChunks() => _chunks.close();

  void finish({required int exitCode}) =>
      _exited.complete(ExecExit(exitCode: exitCode));

  @override
  Future<void> kill() async => finish(exitCode: -15);

  @override
  Future<void> release() async {}
}
