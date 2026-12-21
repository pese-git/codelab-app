import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_core/src/jobs/job_recovery.dart'
    show OwnerLiveness, pendingJobNotices, recoverOrphans;
import 'package:codelab_agent_core/testing.dart';
import 'package:test/test.dart';

import '../session/job_lines.dart';
import '../session/journal_lines.dart';
import '../support/fake_process_probe.dart';

/// Бюджет проверяемых владельцев и уведомления без восстановления (Q18;
/// design.md change `add-background-jobs`, D13.8, D13.9 мера 8, задача 2.14).
///
/// Почему отдельный файл: проверка идёт на уровне `recoverOrphans` и
/// `pendingJobNotices` с ОБЩИМ `OwnerLiveness` — так бюджет разных `ownerPid`
/// делят восстановление и постановка уведомлений одного открытия.
///
/// Что проверяется: итоговая запись с `ownerPid` за бюджетом в 16 владельцев
/// считается «не проверенной» — уведомление не ставится, `isAlive` по этому
/// владельцу не вызывается; первые 16 владельцев получают уведомления.
void main() {
  const sessionId = SessionId('01JB8Q2W6R9T3M5K7N1P4X8Z0C');
  const self = 4000;
  const budget = 16;
  String jid(int n) => 'job_${n.toString().padLeft(8, '0')}';

  /// Журнал из [count] итоговых записей `exited`, у каждой свой неживой
  /// владелец `8000 + n`.
  SessionSnapshot settledSnapshot(int count) {
    var parent = 'u1';
    final lines = [header(cwd: '/proj'), user('u1', null)];
    for (var i = 1; i <= count; i++) {
      lines.add(
        jobLine(
          'j$i',
          parent,
          jobId: jid(i),
          status: 'exited',
          exitCode: 1,
          ownerPid: 8000 + i,
          endedAt: '2026-10-21T08:02:08.400Z',
        ),
      );
      parent = 'j$i';
    }
    return parseSessionLines(journal(lines), id: sessionId).snapshot;
  }

  OwnerLiveness liveness(FakeProcessProbe probe) => OwnerLiveness(
    probe: probe,
    ownerSessionOpen: () => false,
    clock: FakeClock(start: DateTime.utc(2026, 10, 21, 8)),
  );

  test('17 итоговых записей с разными неживыми владельцами: уведомления '
      'только у первых 16, isAlive по 17-му не вызывается', () async {
    final probe = FakeProcessProbe(pid: self);
    final snapshot = settledSnapshot(budget + 1);

    final notices = await pendingJobNotices(snapshot, owner: liveness(probe));

    expect(notices.map((n) => n.id), [
      for (var i = 1; i <= budget; i++) jid(i),
    ]);
    expect(probe.isAliveCalls.toSet(), {
      for (var i = 1; i <= budget; i++) 8000 + i,
    });
    expect(probe.isAliveCalls, isNot(contains(8000 + budget + 1)));
  });

  test('бюджет общий для recoverOrphans и pendingJobNotices: 16 владельцев '
      'израсходованы записями running, итоговая запись 17-го владельца '
      'уведомления не получает', () async {
    var parent = 'u1';
    final lines = [header(cwd: '/proj'), user('u1', null)];
    for (var i = 1; i <= budget; i++) {
      lines.add(
        jobLine(
          'j$i',
          parent,
          jobId: jid(i),
          status: 'running',
          pid: 5000 + i,
          procStart: null,
          ownerPid: 8000 + i,
        ),
      );
      parent = 'j$i';
    }
    lines.add(
      jobLine(
        'jx',
        parent,
        jobId: jid(99),
        status: 'exited',
        exitCode: 1,
        ownerPid: 8000 + budget + 1,
        endedAt: '2026-10-21T08:02:08.400Z',
      ),
    );
    final snapshot = parseSessionLines(journal(lines), id: sessionId).snapshot;
    final probe = FakeProcessProbe(pid: self);
    final owner = liveness(probe);

    await recoverOrphans(
      snapshot: snapshot,
      probe: probe,
      owner: owner,
      clock: FakeClock(start: DateTime.utc(2026, 10, 21, 8)),
      logger: RecordingLogger(),
    );
    final notices = await pendingJobNotices(snapshot, owner: owner);

    expect(
      notices.map((n) => n.id),
      isNot(contains(jid(99))),
      reason:
          'владелец за бюджетом не проверен: уведомление ждёт следующего '
          'открытия',
    );
    expect(probe.isAliveCalls, isNot(contains(8000 + budget + 1)));
  });

  test(
    'восстановленный JobSnapshot: pid только у left с pidConfirmed (Q17)',
    () async {
      final text = journal([
        header(cwd: '/proj'),
        user('u1', null),
        jobLine(
          'j1',
          'u1',
          jobId: jid(1),
          status: 'interrupted',
          recovery: 'left',
          pidConfirmed: true,
          endedAt: '2026-10-21T08:05:00.000Z',
        ),
        jobLine(
          'j2',
          'j1',
          jobId: jid(2),
          status: 'interrupted',
          recovery: 'left',
          endedAt: '2026-10-21T08:05:01.000Z',
        ),
      ]);
      final snapshot = parseSessionLines(text, id: sessionId).snapshot;

      final notices = await pendingJobNotices(
        snapshot,
        owner: liveness(FakeProcessProbe(pid: self)),
        recoveredJobIds: {jid(1), jid(2)},
      );

      final byId = {for (final n in notices) n.id: n.job};
      expect(byId[jid(1)]!.pid, 4242);
      expect(byId[jid(2)]!.pid, isNull);
      expect(byId[jid(2)]!.recovery, JobRecovery.left);
    },
  );
}
