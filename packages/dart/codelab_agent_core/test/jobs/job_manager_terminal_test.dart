import 'dart:async';

import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_core/testing.dart';
import 'package:test/test.dart';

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
/// Допущение, не зафиксированное в design: `TerminalSnapshot` живёт рядом с
/// `BackgroundProcess` (`env/background_shell.dart`) и экспортируется
/// основным барелем ядра.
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
    _FakeTerminalProcess process, {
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

      final job = await startOk(jobs, _FakeTerminalProcess());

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
      final process = _FakeTerminalProcess();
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
      final process = _FakeTerminalProcess();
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
      final process = _FakeTerminalProcess();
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
      final process = _FakeTerminalProcess();
      final job = await startOk(jobs, process);
      // Якорь — последние <= 4096 байт уже переданного; чтобы он целиком
      // остался в усечённом ответе, переданное должно быть длиннее 4096.
      final stream = [for (var i = 0; i < 500; i++) 'line-$i\n'].join();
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
      final process = _FakeTerminalProcess();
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
      final process = _FakeTerminalProcess()..manual = true;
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
      final process = _FakeTerminalProcess();
      final job = await startOk(jobs, process);
      process.output = 'x\n';

      final read = await jobs.read(job.id);

      expect(process.snapshotCalls, 1);
      expect(read.text, 'x\n');
    });

    test('список задач не опрашивает (job_output без id)', () async {
      final jobs = manager();
      final process = _FakeTerminalProcess();
      await startOk(jobs, process);

      jobs.list();

      expect(process.snapshotCalls, 0);
    });

    test(
      'перед kill(model): порядок кадров — вывод, kill, вывод, release',
      () async {
        final jobs = manager();
        final process = _FakeTerminalProcess();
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
        final process = _FakeTerminalProcess();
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
      final process = _FakeTerminalProcess();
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
      final process = _FakeTerminalProcess();
      await startOk(jobs, process);

      await jobs.closeAll();

      expect(process.calls, ['kill', 'snapshot', 'release']);
    });
  });

  group('выход процесса', () {
    test('выход из ответа опроса применяется в одном такте с последним '
        'выводом: вывод не теряется', () async {
      final jobs = manager();
      final process = _FakeTerminalProcess();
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
      final process = _FakeTerminalProcess();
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
      final process = _FakeTerminalProcess();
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
      final process = _FakeTerminalProcess()..killHangs = true;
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
    test('сбой kill(): слот свободен после release()', () async {
      final jobs = manager(maxRunning: 1);
      final process = _FakeTerminalProcess()..killThrows = true;
      final job = await startOk(jobs, process);

      final stopped = await jobs.kill(job.id, JobKillReason.model);

      expect(stopped.state, JobState.killed);
      expect(process.releaseCalls, 1);
      expect(logger.eventsOf('job.kill_failed'), hasLength(1));
      expect(jobs.startRefusal(), isNull, reason: 'release frees the slot');
    });

    test('kill() дольше killTimeout: job.kill_timeout, release() всё равно, '
        'слот свободен', () async {
      final jobs = manager(maxRunning: 1);
      final process = _FakeTerminalProcess()..killHangs = true;
      final job = await startOk(jobs, process);

      final stopping = jobs.kill(job.id, JobKillReason.model);
      await pumpEventQueue();
      expect(process.releaseCalls, 0);

      await clock.elapse(const Duration(seconds: 5));
      final stopped = await stopping;

      expect(stopped.state, JobState.killed);
      expect(logger.eventsOf('job.kill_timeout'), hasLength(1));
      expect(process.releaseCalls, 1);
      expect(jobs.startRefusal(), isNull);
    });

    test('финальный опрос дольше killTimeout: job.kill_timeout, release() '
        'всё равно', () async {
      final jobs = manager(pollInterval: const Duration(minutes: 30));
      final process = _FakeTerminalProcess()..manual = true;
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
    });
  });
}

/// Ответ `terminal/output` для сценариев ручного режима.
Result<TerminalSnapshot, ExecError> _snap(
  String output, {
  bool truncated = false,
  ExecExit? exit,
}) => Ok(TerminalSnapshot(output: output, truncated: truncated, exit: exit));

/// Фейковый терминальный процесс (`kind: terminal`, D15.2).
///
/// Почему не `FakeBackgroundProcess` из `test/support`: ему в 3.4 добавят
/// `kind: local` и `snapshot()`, а терминальному виду нужна своя модель —
/// `chunks` пуст, `exited` завершается только разрывом, выход приходит в
/// `snapshot()`.
///
/// Как использовать: поля [output], [truncated], [exitStatus] — «клиентский»
/// терминал; `snapshot()` отдаёт их по текущему значению в момент ответа.
/// [manual] — ответы задаёт тест через [answer]; [calls] — порядок обращений
/// к процессу (кадры `terminal/*`).
final class _FakeTerminalProcess implements BackgroundProcess {
  _FakeTerminalProcess({this.terminalId = 'term-1'});

  @override
  final String? terminalId;

  @override
  BackgroundEnvKind get kind => BackgroundEnvKind.terminal;

  @override
  int? get pid => null;

  /// Вывод терминала клиента целиком (то, что вернёт `terminal/output`).
  String output = '';

  /// Клиент уже отбросил начало вывода (`truncated` ответа).
  bool truncated = false;

  /// Выход процесса, видимый в ответе `terminal/output`.
  ExecExit? exitStatus;

  /// Опрос отвечает `Err(ExecError)` (таймаут, ошибка JSON-RPC).
  bool snapshotFails = false;

  /// Ответы на `snapshot()` задаёт тест через [answer].
  bool manual = false;

  /// `kill()` бросает ошибку.
  bool killThrows = false;

  /// `kill()` не возвращается, пока тест не вызовет [finishKill].
  bool killHangs = false;

  /// Обращения к процессу по порядку: `snapshot`, `kill`, `release`.
  final calls = <String>[];

  int snapshotCalls = 0;
  int killCalls = 0;
  int releaseCalls = 0;
  int maxInFlight = 0;
  int _inFlight = 0;

  final _pending = <Completer<Result<TerminalSnapshot, ExecError>>>[];
  final _killDone = Completer<void>();
  final _exited = Completer<ExecExit>();
  var _disconnected = false;

  @override
  Stream<String> get chunks => const Stream<String>.empty();

  @override
  Future<ExecExit> get exited => _exited.future;

  /// Разрыв соединения, создавшего терминал: `exited` ← `ExecExit.lost()`.
  void disconnect() {
    _disconnected = true;
    if (!_exited.isCompleted) _exited.complete(const ExecExit.lost());
  }

  /// Отвечает на самый ранний неотвеченный `snapshot()` ([manual]).
  void answer(Result<TerminalSnapshot, ExecError> result) =>
      _pending.removeAt(0).complete(result);

  /// Завершает зависший `kill()` ([killHangs]).
  void finishKill() {
    if (!_killDone.isCompleted) _killDone.complete();
  }

  @override
  Future<Result<TerminalSnapshot, ExecError>> snapshot() async {
    calls.add('snapshot');
    snapshotCalls++;
    _inFlight++;
    if (_inFlight > maxInFlight) maxInFlight = _inFlight;
    try {
      if (manual) {
        final pending = Completer<Result<TerminalSnapshot, ExecError>>();
        _pending.add(pending);
        return await pending.future;
      }
      if (_disconnected || snapshotFails) {
        return const Err(ExecError(ExecErrorCode.unknown));
      }
      return _snap(output, truncated: truncated, exit: exitStatus);
    } finally {
      _inFlight--;
    }
  }

  @override
  Future<void> kill() async {
    calls.add('kill');
    killCalls++;
    if (killThrows) throw StateError('terminal/kill failed');
    if (killHangs) await _killDone.future;
  }

  @override
  Future<void> release() async {
    calls.add('release');
    releaseCalls++;
  }
}
