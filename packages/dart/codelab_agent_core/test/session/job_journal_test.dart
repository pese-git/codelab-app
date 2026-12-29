import 'dart:async';
import 'dart:convert';

import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_core/src/runtime/agent_runtime.dart'
    show AgentRuntimeImpl;
import 'package:codelab_agent_core/src/session/projections.dart'
    show buildLlmContext;
import 'package:codelab_agent_core/src/session/session_writer.dart'
    show SessionWriter;
import 'package:codelab_agent_core/src/tools/builtin/exec.dart' show ExecTool;
import 'package:codelab_agent_core/src/tools/registry.dart' show ToolRegistry;
import 'package:codelab_agent_core/testing.dart';
import 'package:test/test.dart';

import '../host/core_harness.dart' show inMemoryJournal;
import '../permissions/fake_gate.dart';
import '../support/fake_background_shell.dart';
import '../support/fake_process_probe.dart';
import '../support/fake_terminal_process.dart';
import '../support/models.dart';
import '../support/spawning_env.dart';
import '../tools/fake_tools.dart';

import '../runtime/job_session_rig.dart';
import '../subagents/subagent_rig.dart' show pumpUntil;
import 'job_lines.dart';
import 'journal_lines.dart';
import 'recording_store.dart';

/// Записи `job` фоновых команд (agent-sessions «Записи job фоновых команд»;
/// design.md change `add-background-jobs`, D13; `agent-core/17-9` §17.9.10;
/// задача 2.1).
///
/// Тесты работают на уровне JSON журнала. Тест «Старое ядро» — охранный тест
/// совместимости вперёд: неизвестный тип записи не ломает чтение журнала.
void main() {
  const bearerCommand =
      'curl -H "Authorization: Bearer x" http://localhost:3000';

  List<Map<String, Object?>> messageRecords(JobRig rig) => [
    for (final line in const LineSplitter().convert(rig.journal))
      if (line.isNotEmpty) jsonDecode(line) as Map<String, Object?>,
  ];

  group('Запись running раньше результата', () {
    test('запись job running стоит раньше toolResult этого exec, command '
        'символ в символ как в аргументах exec, в том числе с '
        '`Authorization: Bearer x`', () async {
      final rig = JobRig(steps: [bgStep(bearerCommand), textStep('ok')]);
      await rig.open();
      await rig.run('go');

      final records = messageRecords(rig);
      final jobIndex = records.indexWhere((r) => r['type'] == 'job');
      expect(jobIndex, isNonNegative, reason: 'в журнале нет записи job');
      final resultIndex = records.indexWhere(
        (r) =>
            r['type'] == 'message' &&
            (r['message'] as Map<String, Object?>)['toolCallId'] == 'bg',
      );
      expect(jobIndex, lessThan(resultIndex));

      final job = records[jobIndex];
      final assistant = records
          .map((r) => r['message'])
          .whereType<Map<String, Object?>>()
          .firstWhere((m) => m['role'] == 'assistant');
      final call = (assistant['content']! as List)
          .cast<Map<String, Object?>>()
          .firstWhere((b) => b['type'] == 'toolCall' && b['id'] == 'bg');
      final arguments = call['arguments']! as Map<String, Object?>;
      expect(arguments['command'], bearerCommand);
      expect(job['command'], bearerCommand);
      expect(job['status'], 'running');
      expect(job['kind'], 'local');
      expect(job['toolCallId'], 'bg');
      expect(job['jobId'], rig.jobs!.list().single.id);
      expect(job['cwd'], isNotEmpty);
      // pid первого процесса SpawningEnv.
      expect(job['pid'], 1000);
      expect(job['startedAt'], isA<String>());
      expect(job['maxDurationMs'], isA<int>());
    });

    test('терминал клиента: запись job несёт terminalId, а pid нет '
        '(D13.4, D15.2); у local terminalId нет', () async {
      final terminalRig = JobRig(
        steps: [bgStep('flutter run'), textStep('ok')],
        env: SpawningEnv()..nextProcess = FakeTerminalProcess(terminalId: 't9'),
      );
      await terminalRig.open();
      await terminalRig.run('go');
      final terminal = jobLinesOf(terminalRig.journal).single;

      expect(terminal['kind'], 'terminal');
      expect(terminal['terminalId'], 't9');
      expect(terminal.containsKey('pid'), isFalse);

      final localRig = JobRig(steps: [bgStep('npm run dev'), textStep('ok')]);
      await localRig.open();
      await localRig.run('go');

      expect(
        jobLinesOf(localRig.journal).single.containsKey('terminalId'),
        isFalse,
      );
    });

    test('запись running и итоговая durable', () async {
      final rig = JobRig(steps: [bgStep('npm run dev'), textStep('ok')]);
      await rig.open();
      await rig.run('go');
      await rig.env.processes.single.exit(exitCode: 1);
      await pumpEventQueue(times: 30);

      final written = [
        for (final entry in rig.recording.appended)
          if (entry.record.toJson()['type'] == 'job') entry,
      ];
      expect(written, hasLength(2));
      expect(written.map((e) => e.durable), [true, true]);
    });

    test('результат exec не отдаётся, пока запись running не записана '
        '(JOB-2)', () async {
      final rig = JobRig(steps: [bgStep('npm run dev'), textStep('ok')]);
      final gate = Completer<void>();
      addTearDown(() {
        if (!gate.isCompleted) gate.complete();
      });
      rig.recording
        ..appendGate = gate.future
        ..gateWhen = (record) => record.toJson()['type'] == 'job';
      await rig.open();
      final turn = rig.run('go');

      await pumpUntil(
        () => rig.recording.waiting > 0,
        reason: 'запись job running не дошла до хранилища',
      );
      expect(
        rig.events.whereType<ToolCallFinished>().where(
          (e) => e.toolCallId == 'bg',
        ),
        isEmpty,
        reason: 'ToolCallFinished(exec) раньше записи running',
      );

      gate.complete();
      await turn;
      expect(
        rig.events.whereType<ToolCallFinished>().where(
          (e) => e.toolCallId == 'bg',
        ),
        hasLength(1),
      );
    });
  });

  group('Время старта и хост от пробы', () {
    test('проба с хостом host-a и временем старта 08:02:00.600: запись '
        'running содержит host и procStart целыми секундами с Z', () async {
      final probe = FakeProcessProbe(
        host: 'host-a',
        // pid первого процесса SpawningEnv — 1000.
        alive: {1000: DateTime.utc(2026, 10, 21, 8, 2, 0, 600)},
      );
      final rig = _ProbeRig(probe, [bgStep('npm run dev'), textStep('ok')]);
      await rig.open();
      await rig.session.prompt([const TextContent('go')]);

      final running = jobLinesOf(rig.journal).first;
      expect(running['status'], 'running');
      expect(running['host'], 'host-a');
      expect(running['procStart'], '2026-10-21T08:02:00Z');
      expect(probe.startTimeCalls, [1000]);
    });

    test('без пробы полей host и procStart в записи нет', () async {
      final rig = JobRig(steps: [bgStep('npm run dev'), textStep('ok')]);
      await rig.open();
      await rig.run('go');

      final running = jobLinesOf(rig.journal).first;
      expect(running['status'], 'running');
      expect(running.containsKey('host'), isFalse);
      expect(running.containsKey('procStart'), isFalse);
    });
  });

  group('Владелец в записи', () {
    // Задача 2.4a (решение Q10, D13.8): `ownerPid` — pid процесса агента,
    // который держит задачу (`running`) или её уведомление в памяти (итоговая
    // запись).
    FakeProcessProbe probeWith({int? pid = 7777}) => FakeProcessProbe(
      pid: pid,
      // pid первого процесса SpawningEnv — 1000.
      alive: {1000: DateTime.utc(2026, 10, 21, 8, 2, 0)},
    );

    Future<_ProbeRig> started(FakeProcessProbe probe) async {
      final rig = _ProbeRig(probe, [bgStep('npm run dev'), textStep('ok')]);
      await rig.open();
      await rig.session.prompt([const TextContent('go')]);
      return rig;
    }

    test('running и exited несут ownerPid — pid пробы', () async {
      final rig = await started(probeWith());
      await rig.env.processes.single.exit(exitCode: 0);
      await pumpEventQueue(times: 30);

      final jobs = jobLinesOf(rig.journal);
      expect(jobs.map((j) => j['status']), ['running', 'exited']);
      expect(jobs.map((j) => j['ownerPid']), [7777, 7777]);
    });

    test('killed/model: у итоговой записи ownerPid нет, у running есть '
        '(уведомление не ставится, держать нечего)', () async {
      final rig = await started(probeWith());
      await rig.jobs!.kill(rig.jobs!.list().single.id, JobKillReason.model);

      final jobs = jobLinesOf(rig.journal);
      expect(jobs.map((j) => j['status']), ['running', 'killed']);
      expect(jobs.first['ownerPid'], 7777);
      expect(jobs.last['notice'], false);
      expect(jobs.last.containsKey('ownerPid'), isFalse);
    });

    test('killed/session_close: у итоговой записи ownerPid нет '
        '(уведомление ждёт восстановления)', () async {
      final rig = await started(probeWith());
      await rig.session.close();

      final jobs = jobLinesOf(rig.journal);
      expect(jobs.map((j) => j['status']), ['running', 'killed']);
      expect(jobs.last['killedBy'], 'session_close');
      expect(jobs.first['ownerPid'], 7777);
      expect(jobs.last.containsKey('ownerPid'), isFalse);
    });

    test('проба с pid: null (Windows): ownerPid нет ни в одной записи, '
        'host есть', () async {
      final rig = await started(probeWith(pid: null));
      await rig.env.processes.single.exit(exitCode: 0);
      await pumpEventQueue(times: 30);

      final jobs = jobLinesOf(rig.journal);
      expect(jobs.map((j) => j['status']), ['running', 'exited']);
      for (final job in jobs) {
        expect(job.containsKey('ownerPid'), isFalse);
      }
      expect(jobs.first['host'], 'host-a');
    });

    test('без пробы: ownerPid нет ни в одной записи', () async {
      final rig = JobRig(steps: [bgStep('npm run dev'), textStep('ok')]);
      await rig.open();
      await rig.run('go');
      await rig.env.processes.single.exit(exitCode: 0);
      await pumpEventQueue(times: 30);

      for (final job in jobLinesOf(rig.journal)) {
        expect(job.containsKey('ownerPid'), isFalse);
      }
    });
  });

  group('Итоговая запись', () {
    test('выход с кодом 1: одна итоговая запись exited с exitCode 1, в '
        'контекст модели записи job не входят', () async {
      final rig = JobRig(steps: [bgStep('npm run dev'), textStep('started')]);
      await rig.open();
      await rig.run('go');
      await rig.env.processes.single.exit(exitCode: 1);
      await pumpEventQueue(times: 30);

      final jobs = jobLinesOf(rig.journal);
      expect(jobs.map((j) => j['status']), ['running', 'exited']);
      final settled = jobs.last;
      expect(settled['exitCode'], 1);
      expect(settled['endedAt'], isA<String>());
      expect(settled['jobId'], jobs.first['jobId']);
      expect(settled.containsKey('notice'), isFalse);

      final snapshot = await rig.store.open(rig.session.id);
      final roles = [
        for (final m in buildLlmContext(snapshot).messages)
          m.runtimeType.toString(),
      ];
      expect(roles, [
        'UserMessage',
        'AssistantMessage',
        'ToolResultMessage',
        'ToolResultMessage',
        'AssistantMessage',
      ]);
    });
  });

  // Задача 2.8 (design.md change `add-background-jobs`, D13.3): граница между
  // сбоем подписчика события задачи и сбоем журнала, предел писателя.
  group('Сбои писателя и подписчиков (D13.3)', () {
    const id = SessionId('01JB8Q2W6R9T3M5K7N1P4X8Z0C');
    final now = DateTime.utc(2026, 10, 21, 8);

    late RecordingStore store;
    late RecordingLogger logger;
    late List<Object> failures;
    late SessionWriter writer;

    setUp(() async {
      store = RecordingStore();
      logger = RecordingLogger();
      failures = [];
      final header = SessionHeader(
        id: id,
        cwd: '/work/demo',
        created: now,
        agent: const AgentInfo(name: 'codelab-agent', version: '0.1.0'),
      );
      await store.create(header);
      writer = SessionWriter(
        store: store,
        snapshot: SessionSnapshot.empty(header),
        ids: SequentialIdGenerator(),
        clock: FakeClock(start: now),
        logger: logger,
        onFailure: failures.add,
      );
    });

    final prompt = UserMessage(const [TextContent('go')], timestamp: now);

    JobSnapshot snapshot(String jobId, JobState state) => JobSnapshot(
      id: jobId,
      toolCallId: 'c1',
      command: 'secret-command',
      cwd: '/secret/dir',
      pid: 1000,
      trust: ContentTrust.untrusted,
      state: state,
      startedAt: now,
      endedAt: state == JobState.running ? null : now,
      exitCode: state == JobState.exited ? 1 : null,
      outputBytes: 0,
    );

    Future<void> failTurnWrite() async {
      store.failNextAppends = 1;
      await writer.handle(
        TurnStarted(id, turnId: const TurnId('t1'), input: [prompt]),
      );
      await writer.handle(MessageStarted(id, message: prompt));
      await writer.handle(MessageEnded(id, message: prompt));
      expect(failures, hasLength(1), reason: 'запись хода должна упасть');
    }

    List<Map<String, Object?>> jobsInJournal() =>
        jobLinesOf(store.inner.textOf(id)!);

    test('Писатель после сбоя пропускает записи job: job.record_skipped с '
        'job_id для running и для итога, записей job нет, команды и cwd в '
        'логе нет; после TurnStarted записи job пишутся', () async {
      await failTurnWrite();

      await writer.handle(
        JobStarted(
          id,
          job: snapshot('job_aaaaaaaa', JobState.running),
          maxDuration: const Duration(hours: 8),
        ),
      );
      await writer.handle(
        JobSettled(
          id,
          job: snapshot('job_aaaaaaaa', JobState.exited),
          notice: true,
        ),
      );

      expect(jobsInJournal(), isEmpty);
      final skipped = logger.eventsOf('job.record_skipped');
      expect(skipped.map((r) => r.fields['job_id']), [
        'job_aaaaaaaa',
        'job_aaaaaaaa',
      ]);
      for (final record in skipped) {
        expect(record.level, LogLevel.warning);
        expect(
          record.fields.keys,
          everyElement(isIn(['session_id', 'job_id'])),
        );
        expect(record.fields['session_id'], id.value);
        expect('${record.fields}', isNot(contains('secret')));
      }

      await writer.handle(
        TurnStarted(id, turnId: const TurnId('t2'), input: [prompt]),
      );
      await writer.handle(
        JobStarted(
          id,
          job: snapshot('job_bbbbbbbb', JobState.running),
          maxDuration: const Duration(hours: 8),
        ),
      );

      expect(jobsInJournal().map((j) => j['jobId']), ['job_bbbbbbbb']);
      expect(logger.eventsOf('job.record_skipped'), hasLength(2));
    });

    test('Сбой подписчика события задачи: подписчик после писателя бросает на '
        'JobStarted — запуск удался, запись running есть, job.emit_failed с '
        'job_id, session.append.failed нет (охранный тест; подписчика '
        'Agent.emit сессии подставить нельзя, поэтому менеджер собран с '
        'писателем и бросающим подписчиком вручную)', () async {
      final jobs = JobManager(
        clock: FakeClock(start: now),
        ids: SequentialIdGenerator(),
        logger: logger,
        sessionId: id,
        emit: (event) async {
          await writer.handle(event);
          if (event is JobStarted) throw StateError('secret-subscriber-text');
        },
      );

      final result = await jobs.start(
        JobSpec(
          toolCallId: 'c1',
          command: 'npm run dev',
          cwd: '/proj',
          maxDuration: const Duration(hours: 8),
        ),
        FakeBackgroundProcess(),
      );

      final job = (result as Ok<JobSnapshot, String>).value;
      expect(jobsInJournal().single['status'], 'running');
      expect(jobsInJournal().single['jobId'], job.id);
      final failed = logger.eventsOf('job.emit_failed');
      expect(failed.map((r) => r.fields['job_id']), [job.id]);
      expect('${failed.single.fields}', isNot(contains('secret')));
      expect(logger.eventsOf('session.append.failed'), isEmpty);
      expect(failures, isEmpty);
    });
  });

  group('Старое ядро', () {
    final lines = [
      header(cwd: '/proj'),
      user('u1', null),
      answer(
        'a1',
        'u1',
        calls: [
          ('c1', 'exec', {'command': 'npm run dev', 'run_in_background': true}),
        ],
      ),
      jobLine('j1', 'a1', jobId: 'job_k3f9a1c2', status: 'running'),
      toolResult('r1', 'j1', callId: 'c1', tool: 'exec'),
      jobLine(
        'j2',
        'r1',
        jobId: 'job_k3f9a1c2',
        status: 'exited',
        exitCode: 1,
        endedAt: '2026-10-21T08:02:08.400Z',
      ),
    ];

    test('журнал с записями job открывается, запись сохраняется без потерь '
        'и пишется обратно как есть', () async {
      final text = journal(lines);
      final parsed = parseSessionLines(
        text,
        id: const SessionId('01JB8Q2W6R9T3M5K7N1P4X8Z0C'),
      );

      expect(parsed.snapshot.repair.isClean, isTrue);
      final kept = [
        for (final r in parsed.snapshot.records)
          if (r.toJson()['type'] == 'job') r.toJson(),
      ];
      expect(kept, [
        jsonDecode(lines[3]),
        jsonDecode(lines[5]),
      ], reason: 'запись job потеряла поля при разборе');

      // Повторная запись журнала: store.open + append не теряют строки.
      final store = MemorySessionStore()
        ..putText(const SessionId('01JB8Q2W6R9T3M5K7N1P4X8Z0C'), text);
      const id = SessionId('01JB8Q2W6R9T3M5K7N1P4X8Z0C');
      final snapshot = await store.open(id);
      await store.append(
        id,
        SessionRecord.fromJson(
          jsonDecode(user('u2', snapshot.leafId, text: 'next'))
              as Map<String, Object?>,
        ),
      );
      expect(jobLinesOf(store.textOf(id)!), [
        jsonDecode(lines[3]),
        jsonDecode(lines[5]),
      ]);
    });
  });

  test('запись job со status: lost читается и пишется обратно (D15.4)', () {
    final text = journal([
      header(cwd: '/proj'),
      user('u1', null),
      jobLine(
        'j1',
        'u1',
        jobId: 'job_k3f9a1c2',
        status: 'lost',
        kind: 'terminal',
        pid: null,
        terminalId: 'term_1',
        endedAt: '2026-10-21T08:05:00.000Z',
      ),
    ]);
    final record = parseSessionLines(
      text,
      id: const SessionId('01JB8Q2W6R9T3M5K7N1P4X8Z0C'),
    ).snapshot.records.whereType<JobRecord>().single;

    expect(record.status, 'lost');
    expect(record.terminalId, 'term_1');
    expect(record.toJson()['status'], 'lost');
    expect(record.toJson()['terminalId'], 'term_1');
  });

  // Задача 1.3 change `stream-background-job-output` (D7, D15; agent-sessions
  // «Остановка пользователем в журнале»). Красные до 1.4: нет
  // `AgentSession.backgroundJobs` и `JobKillReason.user` (компиляция).
  group('Остановка пользователем в журнале', () {
    test('итоговая запись killed/user: без notice, с ownerPid пробы; '
        'следующий prompt получает уведомление ровно один раз', () async {
      final probe = FakeProcessProbe(
        pid: 900,
        alive: {1000: DateTime.utc(2026, 10, 21, 8, 2, 0)},
      );
      final rig = _ProbeRig(probe, [
        bgStep('npm run dev'),
        textStep('ok'),
        textStep('next'),
      ]);
      await rig.open();
      await rig.session.prompt([const TextContent('go')]);

      await rig.session.backgroundJobs!.stopByUser(rig.jobs!.list().single.id);

      final jobs = jobLinesOf(rig.journal);
      expect(jobs.map((j) => j['status']), ['running', 'killed']);
      expect(jobs.last['killedBy'], 'user');
      expect(jobs.last.containsKey('notice'), isFalse);
      expect(jobs.last['ownerPid'], 900);

      await rig.session.prompt([const TextContent('дальше')]);
      final notices = noticesIn(rig.contexts.last);
      expect(notices, hasLength(1));
      expect(
        notices.single,
        contains('The background command was stopped by the user.'),
      );
    });

    test('запись с killedBy: "user" открывается разборщиком без потери и '
        'пишется обратно как есть; причина распознаётся', () {
      final lines = [
        header(cwd: '/proj'),
        user('u1', null),
        jobLine(
          'j1',
          'u1',
          jobId: 'job_k3f9a1c2',
          status: 'killed',
          killedBy: 'user',
          ownerPid: 900,
          endedAt: '2026-10-21T08:02:08.400Z',
        ),
      ];

      final parsed = parseSessionLines(
        journal(lines),
        id: const SessionId('01JB8Q2W6R9T3M5K7N1P4X8Z0C'),
      );

      expect(parsed.snapshot.repair.isClean, isTrue);
      final record = parsed.snapshot.records.whereType<JobRecord>().single;
      expect(record.killedBy, 'user');
      expect(record.toJson(), jsonDecode(lines[2]));
      expect(JobKillReasonWire.fromWire(record.killedBy), JobKillReason.user);
    });
  });
}

/// Корневая сессия над настоящим `ExecTool` с пробой процессов.
///
/// Почему не `JobRig`: проба нужна только записям `job` с `procStart`, `host`
/// и `ownerPid` (D13.2, D13.8), общему `JobRig` она не нужна.
/// Как использовать: `await rig.open()`, затем `rig.session.prompt(...)`.
final class _ProbeRig {
  _ProbeRig(FakeProcessProbe probe, List<Map<String, Object?>> steps)
    : env = SpawningEnv(),
      _steps = steps {
    final probeTool = FakeTool(
      'probe',
      onExecute: (args, ctx) {
        jobs = ctx.services.jobs;
        return const ToolExecutionResult([TextContent('p')]);
      },
    );
    runtime = AgentRuntimeImpl(
      profile: HostProfile.of('embedded-app-desktop').narrowed({
        ...inMemoryJournal,
        HostCapability.fileListing: const CapabilityOff('тест без листинга'),
      }),
      services: AgentCoreServices(
        baseEnv: env,
        gate: FakeGate(),
        logger: RecordingLogger(),
        clock: clock,
        ids: SequentialIdGenerator(),
        sessions: store,
        processProbe: probe,
      ),
      config: CoreConfig(defaultModel: subagentTestModel),
      registry: ToolRegistry()
        ..register(ExecTool())
        ..register(probeTool),
      stream: (ref, context, {CancelToken? cancel}) {
        contexts.add(context);
        return ScriptedStreamFunction.fromJson({
          'steps': [_steps[contexts.length - 1]],
        }, clock: clock).call(ref, context, cancel: cancel);
      },
    );
  }

  final SpawningEnv env;
  final List<Map<String, Object?>> _steps;
  final clock = FakeClock();
  final store = MemorySessionStore();
  final contexts = <LlmContext>[];
  late final AgentRuntimeImpl runtime;
  late AgentSession session;

  /// Менеджер задач сессии: известен после первого вызова пробника `probe`.
  JobManager? jobs;

  Future<void> open() async =>
      session = await runtime.createSession(SessionSpec(cwd: '/proj'));

  String get journal => store.textOf(session.id)!;
}
