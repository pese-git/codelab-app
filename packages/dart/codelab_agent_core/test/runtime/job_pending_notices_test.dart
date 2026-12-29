import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_core/src/jobs/job_recovery.dart'
    show OwnerLiveness, pendingJobNotices;
import 'package:codelab_agent_core/testing.dart' show FakeClock;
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
/// Параметр `recoveredJobIds` — `jobId` записей `interrupted` этого открытия
/// (D13.7): они проверку владельца не проходят.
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
  /// «владелец жив» у любой записи журнала, независимо от `ownerPid`, `host`
  /// и пробы (design.md change `add-background-jobs`, D13.8).
  OwnerLiveness liveness() => OwnerLiveness(
    probe: FakeProcessProbe(pid: self),
    ownerSessionOpen: () => true,
    clock: FakeClock(start: DateTime.utc(2026, 10, 21, 8)),
  );

  Future<List<JobNotice>> pending({Set<String>? recoveredJobIds}) async {
    return pendingJobNotices(
      snapshot(),
      owner: liveness(),
      recoveredJobIds: recoveredJobIds ?? const {},
    );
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

  test('итоговая запись lost без доставленного job_notice: восстановление '
      'даёт уведомление со статусом lost (D15.4, D13.7)', () async {
    final text = journal([
      header(cwd: '/proj'),
      user('u1', null),
      jobLine(
        'j1',
        'u1',
        jobId: 'job_cccccccc',
        status: 'lost',
        kind: 'terminal',
        pid: null,
        terminalId: 'term_1',
        endedAt: '2026-10-21T08:05:00.000Z',
      ),
    ]);

    final notices = await pendingJobNotices(
      parseSessionLines(text, id: sessionId).snapshot,
      // Владельца нет: запись прошлого процесса, чьё уведомление не дошло.
      owner: OwnerLiveness(
        probe: FakeProcessProbe(pid: self),
        ownerSessionOpen: () => false,
        clock: FakeClock(start: DateTime.utc(2026, 10, 21, 8)),
      ),
      recoveredJobIds: const {},
    );

    expect(notices.single.id, 'job_cccccccc');
    expect(notices.single.job.state, JobState.lost);
    expect(notices.single.job.terminalId, 'term_1');
  });
}
