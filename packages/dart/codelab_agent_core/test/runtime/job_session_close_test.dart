import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:test/test.dart';

import '../subagents/subagent_rig.dart' show multiCallStep;
import '../support/spawning_env.dart';
import 'job_session_rig.dart';

/// Закрытие сессии, отмена хода и удаление при фоновых задачах (agent-runtime
/// «Фоновые команды сессии»; design.md change `add-background-jobs`, D4, D5;
/// задача 1.19).
///
/// Часть сценариев зелёная сразу: `closeAll()` в `close()` вошёл в 1.18, а
/// `JobManager` разрешает гонки сам (1.10). Тесты фиксируют поведение сессии,
/// чтобы 1.20 его не сломала.
void main() {
  Map<String, Object?> twoBackground() => multiCallStep([
    ('bg1', 'exec', {'command': 'npm run dev', 'run_in_background': true}),
    ('bg2', 'exec', {'command': 'npm run watch', 'run_in_background': true}),
    ('pr', 'probe', const {}),
  ]);

  group('Закрытие сессии останавливает задачи', () {
    test('kill() вызван у обеих параллельно, close() ждёт упрямую не больше '
        '5 с, у неё job.kill_timeout, обе killed', () async {
      final rig = JobRig(
        env: SpawningEnv(hangingKills: {1}),
        steps: [twoBackground(), textStep('started')],
      );
      await rig.open();
      await rig.run('go');
      final jobs = rig.jobs!;
      expect(jobs.list().map((j) => j.state), [
        JobState.running,
        JobState.running,
      ]);
      // После `close()` менеджер задач не держит (D6 change
      // `bound-background-job-memory`), итоговые снимки — из событий.
      final ids = [for (final j in jobs.list()) j.id];

      var closed = false;
      final closing = rig.session.close().then((_) => closed = true);
      await pumpEventQueue(times: 30);

      // Параллельность: упрямая вторая не задерживает остановку первой.
      expect(rig.env.processes.map((p) => p.killCalls), [1, 1]);
      expect(closed, isFalse, reason: 'вторая ещё не ответила на kill');

      await rig.clock.elapse(const Duration(seconds: 5));
      await closing;

      expect(closed, isTrue);
      final settled = rig.events.whereType<JobSettled>().map((e) => e.job);
      expect(settled.map((j) => j.id), unorderedEquals(ids));
      for (final job in settled) {
        expect(job.state, JobState.killed);
        expect(job.killedBy, JobKillReason.sessionClose);
      }
      final timeouts = rig.logger.eventsOf('job.kill_timeout');
      expect(timeouts, hasLength(1));
      expect(timeouts.single.level, LogLevel.warning);
      expect(timeouts.single.fields['job_id'], ids[1]);
    });

    test('закрытие не ставит уведомлений', () async {
      final rig = JobRig(steps: [bgStep('npm run dev'), textStep('ok')]);
      await rig.open();
      await rig.run('go');

      await rig.session.close();

      expect(rig.jobs!.pendingNoticeCount, 0);
    });

    test('логи job.* несут session_id и не несут команды, cwd и вывода '
        '(«Вывод без маскирования, логи без команды»)', () async {
      final rig = JobRig(
        steps: [bgStep("printf 'token=sk-test0000\\n'"), textStep('ok')],
      );
      await rig.open();
      await rig.run('go');
      rig.env.processes.single.emit('token=sk-test0000\n');
      await pumpEventQueue(times: 30);

      await rig.session.close();

      final records = [
        for (final r in rig.logger.records)
          if (r.event.startsWith('job.')) r,
      ];
      expect(
        records.map((r) => r.event),
        containsAll(['job.start', 'job.end']),
      );
      for (final r in records) {
        expect(r.fields['session_id'], rig.session.id.value);
        expect(r.fields.keys, isNot(contains('command')));
        expect(r.fields.keys, isNot(contains('cwd')));
        final dump = r.fields.values.join(' ');
        expect(dump, isNot(contains('printf')));
        expect(dump, isNot(contains('sk-test0000')));
        expect(dump, isNot(contains('/proj')));
      }
    });
  });

  group('Закрытие освобождает вывод (bound-background-job-memory, D6)', () {
    test('две завершённые и одна работающая: после close() менеджер пуст, '
        'журнал тот же', () async {
      final rig = JobRig(
        steps: [
          multiCallStep([
            ('b1', 'exec', {'command': 'one', 'run_in_background': true}),
            ('b2', 'exec', {'command': 'two', 'run_in_background': true}),
            ('b3', 'exec', {'command': 'three', 'run_in_background': true}),
            ('pr', 'probe', const {}),
          ]),
          textStep('ok'),
        ],
      );
      await rig.open();
      await rig.run('go');
      final jobs = rig.jobs!;
      final ids = [for (final j in jobs.list()) j.id];
      expect(ids, hasLength(3));
      rig.env.processes[0].emit('first output\n');
      await rig.env.processes[0].exit(exitCode: 0);
      await rig.env.processes[1].exit(exitCode: 1);
      await pumpEventQueue(times: 30);

      await rig.session.close();

      expect(jobs.list(), isEmpty);
      for (final id in ids) {
        expect(jobs.lookup(id), isNull);
        expect(rig.journal, contains('"jobId":"$id"'));
      }
      final settled = rig.events.whereType<JobSettled>().map((e) => e.job);
      expect(settled.map((j) => j.state).toSet(), {
        JobState.exited,
        JobState.killed,
      });
    });
  });

  group('Отмена хода не трогает задачу', () {
    test('session.cancel() завершает ход cancelled, задача running, kill() '
        'не вызывался', () async {
      final rig = JobRig(
        steps: [bgStep('npm run dev'), textStep('never', delayMs: 1000)],
      );
      await rig.open();
      final turn = rig.run('go');
      await rig.untilRequests(2);

      await rig.session.cancel();
      final result = await turn;

      expect(result.reason, TurnEndReason.cancelled);
      expect(rig.jobs!.list().single.state, JobState.running);
      expect(rig.env.processes.single.killCalls, 0);
    });
  });

  group('Гонка spawn и закрытия', () {
    test('spawn завершился после начала close(): процесс остановлен и '
        'отпущен, задача не зарегистрирована, exec — failed с текстом '
        'закрытия', () async {
      final rig = JobRig(steps: [bgStep('npm run dev'), textStep('ok')]);
      rig.env.holdSpawns();
      await rig.open();
      final turn = rig.run('go');
      await rig.env.untilSpawns(1);

      final closing = rig.session.close();
      await pumpEventQueue(times: 30);
      rig.env.releaseSpawns();
      await closing;
      await turn;

      final process = rig.env.processes.single;
      expect(process.killCalls, 1);
      expect(process.releaseCalls, 1);
      final finished = rig.events.whereType<ToolCallFinished>().singleWhere(
        (e) => e.toolCallId == 'bg',
      );
      expect(finished.outcome, ToolOutcome.failed);
      expect(
        finished.content.whereType<TextContent>().map((b) => b.text).join(),
        contains(
          'Background commands are not available: the session is closing.',
        ),
      );
      // Менеджер сессии создан, но задач не хранит.
      final jobs = rig.jobs;
      if (jobs != null) expect(jobs.list(), isEmpty);
    });
  });

  group('Удаление открытой сессии с задачей', () {
    test('простаивающая сессия с running-задачей: удаление не sessionBusy, '
        'процесс остановлен, журнал удалён', () async {
      final rig = JobRig(steps: [bgStep('npm run dev'), textStep('ok')]);
      await rig.open();
      await rig.run('go');
      final id = rig.session.id;
      expect(rig.jobs!.list().single.state, JobState.running);

      await rig.runtime.deleteSession('/proj', id);

      expect(rig.env.processes.single.killCalls, 1);
      expect(
        rig.events.whereType<JobSettled>().single.job.state,
        JobState.killed,
      );
      expect(rig.jobs!.list(), isEmpty, reason: 'closed manager holds nothing');
      expect(rig.store.textOf(id), isNull);
    });
  });
}
