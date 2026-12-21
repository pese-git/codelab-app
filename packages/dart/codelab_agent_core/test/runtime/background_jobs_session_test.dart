import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:test/test.dart';

import 'job_recovery_rig.dart';
import 'job_session_rig.dart';

/// Доступ хоста к фоновым задачам сессии `AgentSession.backgroundJobs`
/// (agent-runtime «Доступ хоста к фоновым задачам сессии»; design.md change
/// `stream-background-job-output`, D15; `agent-core/17-9` §17.9.2.2;
/// задача 1.1).
///
/// Красные до задачи 1.2: нет `AgentSession.backgroundJobs`,
/// `SessionBackgroundJobs` (`list`, `slice`, `outputChanged`, `stopByUser`) и
/// `JobKillReason.user` (компиляция).
void main() {
  /// Сессия с одной фоновой задачей, ход закончен.
  Future<JobRig> withJob({List<Object>? more}) async {
    final rig = JobRig(
      steps: [bgStep('npm run dev'), textStep('started'), ...?more],
    );
    await rig.open();
    await rig.run('go');
    return rig;
  }

  test(
    'без фонового режима (jobs.enabled: false) backgroundJobs — null',
    () async {
      final rig = RecoveryRig(MemorySessionStore(), null, [
        textStep('x'),
      ], jobsEnabled: false);

      final session = await rig.runtime.createSession(
        SessionSpec(cwd: '/proj'),
      );

      expect(session.backgroundJobs, isNull);
    },
  );

  test('при включённом режиме backgroundJobs есть, list() — снимки задач '
      'менеджера сессии', () async {
    final rig = await withJob();

    final background = rig.session.backgroundJobs;

    expect(background, isNotNull);
    expect(background!.list().map((j) => j.id), [rig.jobs!.list().single.id]);
  });

  test('срез и сигнал вывода: hello\\nworld\\n, slice с позиции 6; курсор '
      'job_output модели не двигается', () async {
    final rig = await withJob(more: [textStep('ok')]);
    final background = rig.session.backgroundJobs!;
    final id = rig.jobs!.list().single.id;
    final seen = <JobId>[];
    final sub = background.outputChanged.listen(seen.add);

    rig.env.processes.single.emit('hello\nworld\n');
    await pumpEventQueue(times: 30);
    await sub.cancel();

    expect(seen.toSet(), {id});
    final slice = background.slice(id, from: 6, maxBytes: 1024);
    expect(slice.text, 'world\n');
    expect(slice.from, 6);
    expect(slice.total, 12);
    expect((await rig.jobs!.read(id)).from, 0);
  });

  test(
    'срез вытесненной позиции: from больше нуля, текста потери нет',
    () async {
      final rig = await withJob();
      final background = rig.session.backgroundJobs!;
      final id = rig.jobs!.list().single.id;
      // Больше кольца по умолчанию (1 МиБ): начало вытеснено.
      final process = rig.env.processes.single;
      const line = '0123456789abcdef\n'; // 17 байт
      final chunk = line * 4000; // ~68 КиБ
      for (var i = 0; i < 20; i++) {
        process.emit(chunk);
      }
      await pumpEventQueue(times: 30);

      final slice = background.slice(id, from: 0, maxBytes: 64);

      expect(slice.from, greaterThan(0));
      expect(slice.text, isNotEmpty);
      expect(slice.text, isNot(contains('output was')));
    },
  );

  test('остановка пользователем: killed/user, процесс остановлен, следующий '
      'ход получает уведомление ровно один раз; повторный stopByUser — тот '
      'же снимок без действий', () async {
    final rig = await withJob(more: [textStep('ok')]);
    final background = rig.session.backgroundJobs!;
    final id = rig.jobs!.list().single.id;

    final first = await background.stopByUser(id);
    final second = await background.stopByUser(id);

    expect(first.state, JobState.killed);
    expect(first.killedBy, JobKillReason.user);
    expect(second.state, JobState.killed);
    expect(second.killedBy, JobKillReason.user);
    expect(rig.jobs!.pendingNoticeCount, 1);

    await rig.run('дальше');

    final notices = noticesIn(rig.contexts.last);
    expect(notices, hasLength(1));
    expect(notices.single, contains('status="killed"'));
    expect(
      notices.single,
      contains('The background command was stopped by the user.'),
    );
    expect(rig.noticeRecords, 1);
  });

  test(
    'stopByUser завершённой задачи возвращает снимок без действий',
    () async {
      final rig = await withJob();
      final id = rig.jobs!.list().single.id;
      await rig.env.processes.single.exit(exitCode: 0);
      await pumpEventQueue(times: 30);

      final after = await rig.session.backgroundJobs!.stopByUser(id);

      expect(after.state, JobState.exited);
    },
  );
}
