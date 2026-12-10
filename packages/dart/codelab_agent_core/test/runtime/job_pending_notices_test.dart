import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_core/src/jobs/job_recovery.dart'
    show OwnerLiveness, pendingJobNotices;
import 'package:test/test.dart';

import '../session/job_lines.dart';
import '../session/journal_lines.dart';
import '../support/fake_process_probe.dart';

/// Уведомления `interrupted` этого открытия и проверка владельца
/// (design.md change `add-background-jobs`, D13.7, D13.8; задача 2.8).
///
/// Почему отдельный файл: при открытой в рантайме другой сессии с тем же id
/// запись `interrupted` по D13.8 не пишется вовсе, поэтому ветку «запись
/// этого открытия с `ownerPid == probe.pid`» нельзя собрать через
/// `loadSession`; проверка идёт на уровне `pendingJobNotices`.
///
/// ШОВ (нужно решение реализации 2.9): у `pendingJobNotices` должен появиться
/// именованный параметр с `jobId` записей `interrupted`, дописанных этим
/// открытием, — здесь он назван `recoveredJobIds` (`Set<String>`). Имя в
/// design.md/tasks.md не зафиксировано; вызов идёт через `Function.apply`,
/// чтобы файл компилировался до появления параметра. После 2.9 замените на
/// типизированный вызов и, при другом имени, поправьте его здесь.
void main() {
  const sessionId = SessionId('01JB8Q2W6R9T3M5K7N1P4X8Z0C');
  const self = 4000;
  const thisOpening = 'job_aaaaaaaa';
  const stranger = 'job_bbbbbbbb';

  /// Журнал с двумя `interrupted` (`ownerPid` — этот процесс): одна из них
  /// записана этим открытием, вторая — прошлым процессом с тем же pid.
  SessionSnapshot snapshot() {
    final text = journal([
      header(cwd: '/proj'),
      user('u1', null),
      jobLine(
        'j1',
        'u1',
        jobId: thisOpening,
        status: 'interrupted',
        recovery: 'killed',
        ownerPid: self,
        endedAt: '2026-10-21T08:05:00.000Z',
      ),
      jobLine(
        'j2',
        'j1',
        jobId: stranger,
        status: 'interrupted',
        recovery: 'killed',
        ownerPid: self,
        endedAt: '2026-10-21T08:05:01.000Z',
      ),
    ]);
    return parseSessionLines(text, id: sessionId).snapshot;
  }

  /// Другая сессия с тем же id открыта в рантайме: для `OwnerLiveness` это
  /// «владелец жив» у любой записи с `ownerPid == probe.pid`.
  OwnerLiveness liveness() => OwnerLiveness(
    probe: FakeProcessProbe(pid: self),
    ownerSessionOpen: () => true,
  );

  Future<List<JobNotice>> pending({Set<String>? recoveredJobIds}) async {
    final result =
        await Function.apply(
              pendingJobNotices,
              [snapshot()],
              {#owner: liveness(), #recoveredJobIds: ?recoveredJobIds},
            )
            as List<JobNotice>;
    return result;
  }

  test('без перечня id запись с ownerPid этого процесса и открытой другой '
      'сессией считается записью живого владельца: уведомлений нет '
      '(охранный тест D13.8)', () async {
    expect(await pending(), isEmpty);
  });

  test('запись interrupted этого открытия проверку владельца не проходит: '
      'уведомление стоит в очереди открываемой сессии; чужая запись с тем же '
      'ownerPid по-прежнему отфильтрована', () async {
    final notices = await pending(recoveredJobIds: {thisOpening});

    expect(notices.map((n) => n.id), [thisOpening]);
    expect(notices.single.restored, isTrue);
    expect(notices.single.job.recovery, JobRecovery.killed);
  });
}
