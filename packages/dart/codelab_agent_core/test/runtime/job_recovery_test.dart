import 'dart:async';

import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_core/testing.dart';
import 'package:test/test.dart';

import '../session/job_lines.dart';
import '../session/journal_lines.dart';
import '../subagents/subagent_rig.dart' show oneCallStep, replyStep;
import '../support/fake_process_probe.dart';
import '../support/spawning_env.dart';
import 'job_recovery_rig.dart';
import 'job_session_rig.dart' show JobRig, bgStep, noticesIn, textStep;

/// Восстановление фоновых задач после сбоя (agent-sessions «Восстановление
/// фоновых задач после сбоя»; design.md change `add-background-jobs`, D8, D13;
/// `agent-core/17-9` §17.9.9; задача 2.3).
///
/// Первая часть файла (2.3, 2.4a) — исходные сценарии восстановления, записи
/// `interrupted` с исходом `recovery` (D13.6), ожидающие уведомления по журналу
/// и их текст (D13.7), владелец задачи `ownerPid` (D13.8). Часть «Исправления
/// ревью итерации 2» (задача 2.8; D13.5, D13.6, D13.8, D13.9) — сроки по часам
/// теста, недоверенная запись, перепроверка после завершения, повторное
/// открытие открытой сессии, пул из 4, логи без чувствительных полей.
///
/// Журналы собраны вручную (`MemorySessionStore.putText`), чтобы тест не
/// зависел от записи `job` из 2.2: полный ход (user → exec с фоном → запись
/// running → результат → ответ), чтобы не проверять лечение прерванного хода
/// (`add-interrupted-turn-resume`), а только восстановление задач.
void main() {
  const sessionId = SessionId('01JB8Q2W6R9T3M5K7N1P4X8Z0C');
  const jobId = 'job_k3f9a1c2';
  final startedAt = DateTime.utc(2026, 10, 21, 8, 2, 0);

  /// Полный ход с одной фоновой задачей; [tail] — записи `job` после неё.
  /// Первая запись `job` — `running` (с полями [running]), далее [tail].
  String seed({
    String? procStart = '2026-10-21T08:02:00Z',
    String host = 'host-a',
    String kind = 'local',
    int? pid = 4242,
    String jid = jobId,
    String? terminalId,
    int? ownerPid,
    List<String Function(String parent)> tail = const [],
    bool onSideBranch = false,
  }) {
    final lines = <String>[
      header(cwd: '/proj'),
      user('u1', null),
      answer(
        'a1',
        'u1',
        calls: [
          ('c1', 'exec', {'command': 'npm run dev', 'run_in_background': true}),
        ],
      ),
    ];
    if (onSideBranch) {
      // Запись `job` на ветке, не ведущей к текущему листу: задачи
      // принадлежат процессу, а не ветке (D13).
      lines.add(
        jobLine(
          'jside',
          'a1',
          jobId: jid,
          status: 'running',
          procStart: procStart,
          host: host,
          kind: kind,
          pid: pid,
          terminalId: terminalId,
        ),
      );
      lines
        ..add(toolResult('r1', 'a1', callId: 'c1', tool: 'exec'))
        ..add(answer('a2', 'r1', text: 'started'));
      return journal(lines);
    }
    lines
      ..add(
        jobLine(
          'j1',
          'a1',
          jobId: jid,
          status: 'running',
          procStart: procStart,
          host: host,
          kind: kind,
          pid: pid,
          terminalId: terminalId,
          ownerPid: ownerPid,
        ),
      )
      ..add(toolResult('r1', 'j1', callId: 'c1', tool: 'exec'))
      ..add(answer('a2', 'r1', text: 'started'));
    var parent = 'a2';
    var n = 0;
    for (final build in tail) {
      final line = build(parent);
      parent = 'jt${n++}';
      lines.add(line);
    }
    return journal(lines);
  }

  /// Итоговая запись `job` с идентификатором `jt<n>` на ходе [tail].
  String Function(String) settled({
    String status = 'exited',
    int? exitCode = 1,
    bool? notice,
    String? killedBy,
    int? ownerPid,
    String id = 'jt0',
  }) =>
      (parent) => jobLine(
        id,
        parent,
        jobId: jobId,
        status: status,
        exitCode: exitCode,
        notice: notice,
        killedBy: killedBy,
        ownerPid: ownerPid,
        endedAt: '2026-10-21T08:02:08.400Z',
      );

  late MemorySessionStore store;

  /// Значение `recovery` последней записи `job` журнала.
  String? recoveryOf() =>
      jobLinesOf(store.textOf(sessionId)!).last['recovery'] as String?;

  /// Последняя запись `job` журнала.
  Map<String, Object?> lastJob() => jobLinesOf(store.textOf(sessionId)!).last;

  /// Уведомление `left` без подтверждённого времени старта (Q17, D13.7):
  /// фраза без `pid`, чтобы подделанная запись не назвала модели чужой pid.
  void expectUnconfirmedLeft(String notice) {
    expect(notice, contains('It may still be running.'));
    expect(notice, isNot(contains('(pid')));
    expect(notice, isNot(contains('4242')));
  }

  setUp(() => store = MemorySessionStore());

  /// Открывает сессию рантаймом «нового процесса агента» над общим
  /// хранилищем. Каждый вызов — отдельный рантайм со своим пробником.
  Future<RecoveryOpened> open(
    FakeProcessProbe? probe, {
    List<Map<String, Object?>>? steps,
    bool jobsEnabled = true,
    FakeClock? clock,
  }) async {
    final rig = RecoveryRig(
      store,
      probe,
      steps ?? [replyStep('ok')],
      jobsEnabled: jobsEnabled,
      clock: clock,
    );
    rig.session = await rig.runtime.loadSession(
      sessionId,
      const SessionHostPorts(),
    );
    return RecoveryOpened(rig);
  }

  group('Сирота завершается', () {
    test('pid жив и время старта совпадает: завершено дерево этого pid, '
        'дописана interrupted, prompt() получает уведомление с фразой, '
        'задача не перезапущена', () async {
      store.putText(sessionId, seed());
      final probe = FakeProcessProbe(alive: {4242: startedAt});

      final opened = await open(probe);
      await opened.prompt('go');

      expect(probe.terminated, [4242]);
      expect(opened.rig.env.spawnCalls, isEmpty);
      final jobs = jobLinesOf(store.textOf(sessionId)!);
      expect(jobs.map((j) => j['status']), ['running', 'interrupted']);
      expect(jobs.last['jobId'], jobId);
      expect(jobs.last['endedAt'], isA<String>());
      expect(jobs.last['notice'], isNot(false));
      final notices = opened.notices(0);
      expect(notices, hasLength(1));
      expect(notices.single, contains('It was terminated during recovery.'));
      expect(notices.single, contains('Its output is no longer available.'));
      expect(notices.single, isNot(contains('It may still be running')));
      expect(notices.single, isNot(contains('<untrusted-content')));
      expect(jobs.last['recovery'], 'killed');
    });

    test('время старта отличается на доли секунды в пределах той же секунды: '
        'совпадение «с точностью до секунды»', () async {
      store.putText(sessionId, seed());
      final probe = FakeProcessProbe(
        alive: {4242: startedAt.add(const Duration(milliseconds: 600))},
      );

      await open(probe);

      expect(probe.terminated, [4242]);
      expect(recoveryOf(), 'killed');
    });

    test('после перезапуска повторно проба не завершает дерево и второго '
        'уведомления нет', () async {
      store.putText(sessionId, seed());
      final first = FakeProcessProbe(alive: {4242: startedAt});
      final firstOpen = await open(first);
      await firstOpen.prompt('go');
      expect(firstOpen.notices(0), hasLength(1));

      final second = FakeProcessProbe(alive: {4242: startedAt});
      final secondOpen = await open(second);
      await secondOpen.prompt('again');

      expect(second.terminated, isEmpty);
      // В контексте ровно одно уведомление — доставленное первым открытием и
      // восстановленное из журнала; нового не добавлено (D8, «один раз»).
      expect(secondOpen.notices(0), hasLength(1));
      expect(_noticeRecords(store.textOf(sessionId)!), 1);
      expect(jobLinesOf(store.textOf(sessionId)!).map((j) => j['status']), [
        'running',
        'interrupted',
      ]);
    });

    test('запись job на ветке вне текущего листа тоже обрабатывается '
        '(записи по всем веткам)', () async {
      store.putText(sessionId, seed(onSideBranch: true));
      final probe = FakeProcessProbe(alive: {4242: startedAt});

      await open(probe);

      expect(probe.terminated, [4242]);
      expect(
        jobLinesOf(store.textOf(sessionId)!).map((j) => j['status']).last,
        'interrupted',
      );
      expect(recoveryOf(), 'killed');
    });

    test('завершение дерева бросает ошибку: процесс остаётся (left), лог '
        'job.kill_failed без текста ошибки, запись interrupted', () async {
      store.putText(sessionId, seed());
      final probe = FakeProcessProbe(
        alive: {4242: startedAt},
        terminateError: StateError('secret-error-text'),
      );

      final opened = await open(probe);
      await opened.prompt('go');

      expect(probe.terminated, [4242]);
      expect(recoveryOf(), 'left');
      expect(lastJob()['pidConfirmed'], isTrue);
      expect(
        opened.notices(0).single,
        contains('It may still be running (pid 4242).'),
      );
      final failed = opened.rig.logger.eventsOf('job.kill_failed');
      expect(failed, hasLength(1));
      expect(failed.single.fields['job_id'], jobId);
      expect(failed.single.fields.toString(), isNot(contains('secret')));
    });

    test('новая фоновая задача получает id, не совпадающий с jobId '
        'журнала', () async {
      // Первый id `SequentialIdGenerator` менеджера — `job_00000001`.
      const clash = 'job_00000001';
      store.putText(sessionId, seed(jid: clash));

      final opened = await open(
        FakeProcessProbe(),
        steps: [
          oneCallStep('c9', 'exec', {
            'command': 'npm run other',
            'run_in_background': true,
          }),
          replyStep('ok'),
        ],
      );
      await opened.prompt('go');

      final text = opened.rig.contexts.last.messages
          .whereType<ToolResultMessage>()
          .expand((m) => m.content.whereType<TextContent>())
          .map((b) => b.text)
          .join('\n');
      final started = RegExp(r'Started background job (\S+):').firstMatch(text);
      expect(started, isNotNull, reason: 'exec с фоном не запустил задачу');
      expect(started![1], isNot(clash));
    });
  });

  group('Чужой pid не трогается', () {
    test('pid жив, но время старта не совпадает: завершение не вызвано, '
        'уведомление с pid, запись interrupted', () async {
      store.putText(sessionId, seed());
      final probe = FakeProcessProbe(
        alive: {4242: startedAt.add(const Duration(seconds: 5))},
      );

      final opened = await open(probe);
      await opened.prompt('go');

      expect(probe.terminated, isEmpty);
      final notice = opened.notices(0).single;
      expectUnconfirmedLeft(notice);
      expect(notice, isNot(contains('It was terminated during recovery.')));
      expect(
        jobLinesOf(store.textOf(sessionId)!).last['status'],
        'interrupted',
      );
      expect(recoveryOf(), 'left');
      expect(lastJob().containsKey('pidConfirmed'), isFalse);
      expect(opened.rig.logger.eventsOf('job.kill_failed'), isEmpty);
    });

    test('в записи нет procStart: процесс не трогается, фраза без pid '
        '(Q17)', () async {
      store.putText(sessionId, seed(procStart: null));
      final probe = FakeProcessProbe(alive: {4242: startedAt});

      final opened = await open(probe);
      await opened.prompt('go');

      expect(probe.terminated, isEmpty);
      expectUnconfirmedLeft(opened.notices(0).single);
      expect(recoveryOf(), 'left');
      expect(lastJob().containsKey('pidConfirmed'), isFalse);
      expect(opened.rig.logger.eventsOf('job.kill_failed'), isEmpty);
    });

    test('проба не знает время старта живого процесса: не трогается, '
        'фраза без pid, job.kill_failed нет (Q17, «Восстановление без '
        'ps»)', () async {
      store.putText(sessionId, seed());
      final probe = FakeProcessProbe(alive: {4242: null});

      final opened = await open(probe);
      await opened.prompt('go');

      expect(probe.terminated, isEmpty);
      expectUnconfirmedLeft(opened.notices(0).single);
      expect(recoveryOf(), 'left');
      expect(lastJob().containsKey('pidConfirmed'), isFalse);
      expect(opened.rig.logger.eventsOf('job.kill_failed'), isEmpty);
    });

    test('другой хост: проба не вызывалась, исход unknown, фразы про pid '
        'нет (она только для того же хоста)', () async {
      store.putText(sessionId, seed(host: 'host-b'));
      final probe = FakeProcessProbe(host: 'host-a', alive: {4242: startedAt});

      final opened = await open(probe);
      await opened.prompt('go');

      expect(probe.calls, 0);
      final notice = opened.notices(0).single;
      expect(notice, isNot(contains('It may still be running')));
      expect(notice, isNot(contains('It was terminated during recovery.')));
      expect(
        jobLinesOf(store.textOf(sessionId)!).last['status'],
        'interrupted',
      );
      expect(recoveryOf(), 'unknown');
    });
  });

  group('Процесс не жив и терминал клиента', () {
    test('pid не жив: без фразы, запись interrupted, процесс не '
        'завершается', () async {
      store.putText(sessionId, seed());
      final probe = FakeProcessProbe();

      final opened = await open(probe);
      await opened.prompt('go');

      expect(probe.terminated, isEmpty);
      final notice = opened.notices(0).single;
      expect(notice, isNot(contains('It may still be running')));
      expect(notice, isNot(contains('It was terminated during recovery.')));
      expect(notice, isNot(contains('client terminal')));
      expect(notice, contains('stopped being tracked'));
      expect(notice, contains('Its output is no longer available.'));
      expect(
        jobLinesOf(store.textOf(sessionId)!).last['status'],
        'interrupted',
      );
      expect(recoveryOf(), 'gone');
    });

    test('kind terminal: фраза `state is unknown`, проба не вызывалась, '
        'запись interrupted, задача не перезапущена', () async {
      store.putText(
        sessionId,
        seed(
          kind: 'terminal',
          pid: null,
          procStart: null,
          terminalId: 'term_1',
        ),
      );
      final probe = FakeProcessProbe(alive: {4242: startedAt});

      final opened = await open(probe);
      await opened.prompt('go');

      expect(probe.calls, 0);
      expect(opened.rig.env.spawnCalls, isEmpty);
      expect(
        opened.notices(0).single,
        contains('It ran in the client terminal; its state is unknown.'),
      );
      expect(
        jobLinesOf(store.textOf(sessionId)!).last['status'],
        'interrupted',
      );
      expect(recoveryOf(), 'unknown');
    });

    test('рантайм без пробы: открытие не падает, процесс не трогается, '
        'запись interrupted дописана', () async {
      store.putText(sessionId, seed());

      final opened = await open(null);
      await opened.prompt('go');

      expect(
        jobLinesOf(store.textOf(sessionId)!).last['status'],
        'interrupted',
      );
      expect(recoveryOf(), 'unknown');
      expect(opened.rig.env.spawnCalls, isEmpty);
      expect(
        opened.notices(0).single,
        isNot(contains('It may still be running')),
      );
    });
  });

  group('Исход сохраняется до доставки', () {
    test('в журнале interrupted с recovery: killed без job_notice: проба не '
        'вызывалась, новой записи job нет, фраза есть', () async {
      store.putText(
        sessionId,
        seed(
          tail: [
            (parent) => jobLine(
              'jt0',
              parent,
              jobId: jobId,
              status: 'interrupted',
              recovery: 'killed',
              endedAt: '2026-10-21T08:05:00.000Z',
            ),
          ],
        ),
      );
      final probe = FakeProcessProbe(alive: {4242: startedAt});

      final opened = await open(probe);
      await opened.prompt('go');

      expect(probe.calls, 0);
      expect(jobLinesOf(store.textOf(sessionId)!).map((j) => j['status']), [
        'running',
        'interrupted',
      ]);
      final notice = opened.notices(0).single;
      expect(notice, contains('It was terminated during recovery.'));
      expect(notice, contains('Its output is no longer available.'));
    });
  });

  group('Подтверждённый pid в уведомлении (Q17; D13.4, D13.6, D13.7)', () {
    /// Журнал с готовой записью `interrupted` и исходом `left`.
    String reopened({bool? pidConfirmed}) => seed(
      tail: [
        (parent) => jobLine(
          'jt0',
          parent,
          jobId: jobId,
          status: 'interrupted',
          recovery: 'left',
          pidConfirmed: pidConfirmed,
          endedAt: '2026-10-21T08:05:00.000Z',
        ),
      ],
    );

    test('повторное открытие: interrupted/left с pidConfirmed: true — '
        'уведомление с pid', () async {
      store.putText(sessionId, reopened(pidConfirmed: true));
      final probe = FakeProcessProbe(alive: {4242: startedAt});

      final opened = await open(probe);
      await opened.prompt('go');

      expect(probe.calls, 0);
      expect(
        opened.notices(0).single,
        contains('It may still be running (pid 4242).'),
      );
    });

    test('повторное открытие: interrupted/left без pidConfirmed — '
        'уведомление без pid', () async {
      store.putText(sessionId, reopened());
      final probe = FakeProcessProbe(alive: {4242: startedAt});

      final opened = await open(probe);
      await opened.prompt('go');

      expect(probe.calls, 0);
      expectUnconfirmedLeft(opened.notices(0).single);
    });

    // `pidConfirmed` пишется только у подтверждённого `left` (D13.4).
    final outcomes = <String, ({String journal, FakeProcessProbe probe})>{
      'killed': (
        journal: seed(),
        probe: FakeProcessProbe(alive: {4242: startedAt}),
      ),
      'gone': (journal: seed(), probe: FakeProcessProbe()),
      'unknown (другой хост)': (
        journal: seed(host: 'host-b'),
        probe: FakeProcessProbe(alive: {4242: startedAt}),
      ),
      'left (время не совпало)': (
        journal: seed(),
        probe: FakeProcessProbe(
          alive: {4242: startedAt.add(const Duration(seconds: 5))},
        ),
      ),
    };
    for (final entry in outcomes.entries) {
      test(
        '${entry.key}: ключа pidConfirmed в записи interrupted нет',
        () async {
          store.putText(sessionId, entry.value.journal);

          await open(entry.value.probe);

          final last = lastJob();
          expect(last['status'], 'interrupted');
          expect(last.containsKey('pidConfirmed'), isFalse);
        },
      );
    }
  });

  group('Закрытие сессии и следующее открытие', () {
    test('итоговая запись killed/session_close без notice стоит до конца '
        'close(); следующий prompt после loadSession получает уведомление '
        'ровно один раз', () async {
      final rig = JobRig(
        steps: [bgStep('npm run dev'), textStep('ok'), textStep('next')],
      );
      await rig.open();
      await rig.run('go');
      final id = rig.session.id;

      await rig.session.close();

      final jobs = jobLinesOf(rig.store.textOf(id)!);
      expect(jobs.map((j) => j['status']), ['running', 'killed']);
      expect(jobs.last['killedBy'], 'session_close');
      expect(jobs.last.containsKey('notice'), isFalse);

      rig.session = await rig.runtime.loadSession(id, const SessionHostPorts());
      await rig.run('again');

      final notices = noticesIn(rig.contexts.last);
      expect(notices, hasLength(1));
      expect(
        notices.single,
        contains(
          'The background command was stopped because the session was '
          'closed. Its output is no longer available.',
        ),
      );
      expect(rig.noticeRecords, 1);
    });
  });

  group('Уведомление ровно один раз', () {
    test('итоговая запись есть, сообщения job_notice нет: уведомление '
        'доставлено в первом ходе первого открытия и больше никогда; '
        'проба не вызывалась (последняя запись job выигрывает)', () async {
      store.putText(sessionId, seed(tail: [settled()]));
      final first = FakeProcessProbe(alive: {4242: startedAt});

      final firstOpen = await open(first);
      await firstOpen.prompt('go');

      final notices = firstOpen.notices(0);
      expect(notices, hasLength(1));
      expect(notices.single, contains('The background command exited with'));
      expect(first.calls, 0, reason: 'задача уже завершена');
      expect(_noticeRecords(store.textOf(sessionId)!), 1);
      // Восстановление не дописывает interrupted к завершённой задаче.
      expect(jobLinesOf(store.textOf(sessionId)!).map((j) => j['status']), [
        'running',
        'exited',
      ]);

      final second = FakeProcessProbe(alive: {4242: startedAt});
      final secondOpen = await open(second);
      await secondOpen.prompt('again');

      // Уведомление первого открытия лежит в истории; второго нет (D8).
      expect(secondOpen.notices(0), hasLength(1));
      expect(second.calls, 0);
      expect(_noticeRecords(store.textOf(sessionId)!), 1);
    });

    test('итоговая запись с notice: false (остановка моделью): уведомления '
        'нет', () async {
      store.putText(
        sessionId,
        seed(tail: [settled(status: 'killed', exitCode: null, notice: false)]),
      );

      final opened = await open(FakeProcessProbe());
      await opened.prompt('go');

      expect(opened.notices(0), isEmpty);
      expect(_noticeRecords(store.textOf(sessionId)!), 0);
    });
  });

  // Задача 2.4a (решение Q10, D13.8): задачи и уведомления живого владельца
  // восстановление не трогает. Красные до реализации: порт `ProcessProbe` не
  // имеет `pid`, восстановление не знает `ownerPid`. `probe.pid` — pid
  // «этого» процесса агента (4000), `ownerPid` записи — владелец (5000).
  group('Задача живого владельца', () {
    const self = 4000;
    const owner = 5000;

    test('Задача живого владельца не трогается: проверяется только '
        'isAlive(ownerPid), процесс задачи не опрашивается и не '
        'завершается, interrupted нет, уведомления нет, лог owner_alive '
        '(без pid)', () async {
      store.putText(sessionId, seed(ownerPid: owner));
      final probe = FakeProcessProbe(
        pid: self,
        alive: {owner: startedAt, 4242: startedAt},
      );

      final opened = await open(probe);
      await opened.prompt('go');

      expect(probe.isAliveCalls, [owner]);
      expect(probe.startTimeCalls, isEmpty);
      expect(probe.terminated, isEmpty);
      expect(jobLinesOf(store.textOf(sessionId)!).map((j) => j['status']), [
        'running',
      ]);
      expect(opened.notices(0), isEmpty);
      final logs = opened.rig.logger.eventsOf('job.recovery');
      expect(logs, hasLength(1));
      expect(logs.single.fields['action'], 'owner_alive');
      expect(logs.single.fields['job_id'], jobId);
      expect(logs.single.fields.toString(), isNot(contains('$owner')));
      expect(logs.single.fields.toString(), isNot(contains('4242')));
    });

    test('Уведомление живого владельца не дублируется: итоговая exited с '
        'живым ownerPid — без уведомления; после смерти владельца — ровно '
        'одно', () async {
      store.putText(
        sessionId,
        seed(
          tail: [settled(ownerPid: owner)],
          ownerPid: owner,
        ),
      );
      final alive = FakeProcessProbe(
        pid: self,
        alive: {owner: startedAt, 4242: startedAt},
      );

      final first = await open(alive);
      await first.prompt('go');

      expect(alive.isAliveCalls, [owner]);
      expect(alive.terminated, isEmpty);
      expect(first.notices(0), isEmpty);
      expect(_noticeRecords(store.textOf(sessionId)!), 0);

      final dead = FakeProcessProbe(pid: self);
      final second = await open(dead);
      await second.prompt('again');

      expect(second.notices(0), hasLength(1));
      expect(_noticeRecords(store.textOf(sessionId)!), 1);
      expect(dead.terminated, isEmpty);
    });

    test('Владелец умер, его pid унаследован: ownerPid равен pid этого '
        'процесса, но сессия с этим id здесь не открыта — задача '
        'восстанавливается (killed), interrupted несёт ownerPid этого '
        'процесса', () async {
      store.putText(sessionId, seed(ownerPid: self));
      final probe = FakeProcessProbe(pid: self, alive: {4242: startedAt});

      final opened = await open(probe);
      await opened.prompt('go');

      expect(probe.isAliveCalls, isNot(contains(self)));
      expect(probe.terminated, [4242]);
      final jobs = jobLinesOf(store.textOf(sessionId)!);
      expect(jobs.map((j) => j['status']), ['running', 'interrupted']);
      expect(jobs.last['recovery'], 'killed');
      expect(jobs.last['ownerPid'], self);
      expect(opened.notices(0), hasLength(1));
    });

    test('Pid владельца занят чужим процессом: владелец считается живым '
        '(безопасная сторона), время старта владельца не сверяется; после '
        'его смерти задача восстанавливается', () async {
      store.putText(sessionId, seed(ownerPid: owner));
      final foreign = FakeProcessProbe(
        pid: self,
        // Чужой процесс с pid владельца: время старта у него другое.
        alive: {owner: startedAt.add(const Duration(days: 3)), 4242: startedAt},
      );

      final first = await open(foreign);
      await first.prompt('go');

      expect(foreign.terminated, isEmpty);
      expect(foreign.startTimeCalls, isEmpty);
      expect(jobLinesOf(store.textOf(sessionId)!).map((j) => j['status']), [
        'running',
      ]);

      final after = FakeProcessProbe(pid: self, alive: {4242: startedAt});
      await open(after);

      expect(after.terminated, [4242]);
      expect(recoveryOf(), 'killed');
      // У `interrupted` свой владелец — процесс, который восстановил задачу,
      // а не владелец записи `running` (D13.8: `ownerPid` вне списка
      // неизменяемых полей).
      expect(jobLinesOf(store.textOf(sessionId)!).last['ownerPid'], self);
    });

    test('Другой хост владельца: владелец не проверяется, проба не '
        'вызывалась, исход unknown (D13.6)', () async {
      store.putText(sessionId, seed(ownerPid: owner, host: 'host-b'));
      final probe = FakeProcessProbe(
        host: 'host-a',
        pid: self,
        alive: {owner: startedAt, 4242: startedAt},
      );

      final opened = await open(probe);
      await opened.prompt('go');

      expect(probe.calls, 0);
      expect(recoveryOf(), 'unknown');
      expect(
        jobLinesOf(store.textOf(sessionId)!).last['status'],
        'interrupted',
      );
    });

    test('Сессия без фонового режима: interrupted дописана, но ownerPid '
        'в ней нет (уведомление остаётся ожидающим в журнале)', () async {
      store.putText(sessionId, seed());
      final probe = FakeProcessProbe(pid: self, alive: {4242: startedAt});

      await open(probe, jobsEnabled: false);

      final last = jobLinesOf(store.textOf(sessionId)!).last;
      expect(last['status'], 'interrupted');
      expect(last['recovery'], 'killed');
      expect(last.containsKey('ownerPid'), isFalse);
    });

    test('Запись interrupted сессии с менеджером задач несёт ownerPid '
        'этого процесса', () async {
      store.putText(sessionId, seed());
      final probe = FakeProcessProbe(pid: self, alive: {4242: startedAt});

      await open(probe);

      expect(jobLinesOf(store.textOf(sessionId)!).last['ownerPid'], self);
    });
  });

  // ---------------------------------------------------------------------------
  // Задача 2.8: исправления ревью итерации 2 (design.md D13.5, D13.6, D13.8,
  // D13.9; решение Q13). Часы теста двигает `_settle`: сроки пробы — по
  // `FakeClock`, без реального ожидания (PKG-6).
  // ---------------------------------------------------------------------------

  /// Открывает сессию, двигая часы теста до завершения `loadSession`; время
  /// открытия — `clock.elapsed`.
  Future<RecoveryOpened> openTimed(
    FakeProcessProbe? probe,
    FakeClock clock, {
    bool jobsEnabled = true,
  }) => _settle(open(probe, clock: clock, jobsEnabled: jobsEnabled), clock);

  Iterable<String> statuses() =>
      jobLinesOf(store.textOf(sessionId)!).map((j) => j['status']! as String);

  group('Подделанная запись не завершает агента (D13.9, мера 1; Q13)', () {
    const self = 4000;

    // Законной записи с pid init, нулевым, отрицательным или с pid самого
    // агента быть не может: процесс задачи — потомок агента. Проба по такому
    // pid не вызывается вовсе, исход `unknown`, фразы с pid нет (Q13).
    for (final forged in [1, 0, -5, self]) {
      test('running с pid $forged: ни isAlive, ни startTime, ни terminateTree, '
          'исход unknown, в уведомлении нет pid', () async {
        store.putText(sessionId, seed(pid: forged));
        final probe = FakeProcessProbe(pid: self, alive: {forged: startedAt});

        final opened = await open(probe);
        await opened.prompt('go');

        expect(probe.isAliveCalls, isEmpty);
        expect(probe.startTimeCalls, isEmpty);
        expect(probe.terminated, isEmpty);
        expect(statuses(), ['running', 'interrupted']);
        expect(recoveryOf(), 'unknown');
        final notice = opened.notices(0).single;
        expect(notice, isNot(contains('It may still be running')));
        expect(notice, isNot(contains('pid')));
        expect(notice, isNot(contains('terminated during recovery')));
      });
    }
  });

  group('Процесс, игнорирующий SIGTERM (D13.5)', () {
    test('terminateTree возвращается через 5,2 с (пауза пробы до SIGKILL), '
        'процесса после него нет: killed, лога kill_failed нет — внешний '
        'срок 7 с, а не 5 с', () async {
      store.putText(sessionId, seed());
      final clock = FakeClock();
      late final FakeProcessProbe probe;
      probe = FakeProcessProbe(
        alive: {4242: startedAt},
        onTerminate: (pid) async {
          await clock.delay(const Duration(seconds: 5, milliseconds: 200));
          probe.alive.remove(pid);
        },
      );

      final opened = await openTimed(probe, clock);
      await opened.prompt('go');

      expect(recoveryOf(), 'killed');
      expect(opened.rig.logger.eventsOf('job.kill_failed'), isEmpty);
      expect(
        opened.notices(0).single,
        contains('It was terminated during recovery.'),
      );
    });
  });

  group('Зависшее или упавшее завершение: перепроверка (D13.6)', () {
    test('terminateTree не завершается: после 7 с перепроверка находит '
        'процесс с тем же временем старта — left и job.kill_failed', () async {
      store.putText(sessionId, seed());
      final clock = FakeClock();
      final probe = FakeProcessProbe(
        alive: {4242: startedAt},
        onTerminate: (pid) => never<void>(),
      );

      final opened = await openTimed(probe, clock);
      await opened.prompt('go');

      expect(recoveryOf(), 'left');
      expect(lastJob()['pidConfirmed'], isTrue);
      expect(opened.rig.logger.eventsOf('job.kill_failed'), hasLength(1));
      // Проверка до завершения и перепроверка после него.
      expect(probe.isAliveCalls, [4242, 4242]);
      expect(probe.startTimeCalls, [4242, 4242]);
      expect(
        clock.elapsed,
        _between(const Duration(seconds: 7), const Duration(seconds: 9)),
        reason: 'внешний срок завершения — 7 с',
      );
      expect(
        opened.notices(0).single,
        contains('It may still be running (pid 4242).'),
      );
    });

    test('terminateTree не завершается, но процесса уже нет: killed, лога '
        'kill_failed нет', () async {
      store.putText(sessionId, seed());
      final clock = FakeClock();
      late final FakeProcessProbe probe;
      probe = FakeProcessProbe(
        alive: {4242: startedAt},
        onTerminate: (pid) {
          probe.alive.remove(pid);
          return never<void>();
        },
      );

      final opened = await openTimed(probe, clock);

      expect(recoveryOf(), 'killed');
      expect(opened.rig.logger.eventsOf('job.kill_failed'), isEmpty);
    });

    test('terminateTree бросает, но процесса уже нет: killed, лога '
        'kill_failed нет', () async {
      store.putText(sessionId, seed());
      late final FakeProcessProbe probe;
      probe = FakeProcessProbe(
        alive: {4242: startedAt},
        onTerminate: (pid) async {
          probe.alive.remove(pid);
          throw StateError('boom');
        },
      );

      final opened = await open(probe);

      expect(recoveryOf(), 'killed');
      expect(opened.rig.logger.eventsOf('job.kill_failed'), isEmpty);
    });

    test('terminateTree бросает, процесс жив с тем же временем старта: left, '
        'перепроверка была', () async {
      store.putText(sessionId, seed());
      final probe = FakeProcessProbe(
        alive: {4242: startedAt},
        terminateError: StateError('boom'),
      );

      final opened = await open(probe);

      expect(recoveryOf(), 'left');
      expect(lastJob()['pidConfirmed'], isTrue);
      expect(opened.rig.logger.eventsOf('job.kill_failed'), hasLength(1));
      expect(probe.isAliveCalls, [4242, 4242]);
      expect(probe.startTimeCalls, [4242, 4242]);
    });

    // Перепроверка `startTime` при живом `pid`: подтвердить остановку нечем,
    // отсутствие ответа не считается отсутствием процесса (D13.6).
    final recheckStartTime = <String, Future<DateTime?> Function()>{
      'даёт null': () async => null,
      'бросает': () async => throw StateError('ps failed'),
      'зависает больше 5 с': () => never<DateTime?>(),
    };
    for (final entry in recheckStartTime.entries) {
      test('startTime перепроверки ${entry.key} при живом pid: left и '
          'job.kill_failed', () async {
        store.putText(sessionId, seed());
        final clock = FakeClock();
        final probe = FakeProcessProbe(
          alive: {4242: startedAt},
          // Завершение «удалось», а процесс остался в таблице.
          onTerminate: (pid) async {},
        );
        probe.onStartTime = (pid, call) async =>
            call == 1 ? startedAt : await entry.value();

        final opened = await openTimed(probe, clock);

        expect(recoveryOf(), 'left');
        expect(
          lastJob()['pidConfirmed'],
          isTrue,
          reason: 'время старта совпало до завершения: pid подтверждён',
        );
        expect(opened.rig.logger.eventsOf('job.kill_failed'), hasLength(1));
        expect(probe.terminated, [4242]);
      });
    }

    test('isAlive перепроверки бросает, время старта прежнее: left и '
        'job.kill_failed (ошибка — «жив»)', () async {
      store.putText(sessionId, seed());
      late final FakeProcessProbe probe;
      probe = FakeProcessProbe(
        alive: {4242: startedAt},
        onTerminate: (pid) async => probe.alive.remove(pid),
      );
      probe.onIsAlive = (pid, call) async {
        if (call == 1) return true;
        throw StateError('kill -0 failed');
      };
      probe.onStartTime = (pid, call) async => startedAt;

      final opened = await open(probe);

      expect(recoveryOf(), 'left');
      expect(opened.rig.logger.eventsOf('job.kill_failed'), hasLength(1));
    });

    test('isAlive перепроверки false: killed (охранный тест)', () async {
      store.putText(sessionId, seed());
      final probe = FakeProcessProbe(alive: {4242: startedAt});

      final opened = await open(probe);

      expect(recoveryOf(), 'killed');
      expect(probe.isAliveCalls, [4242, 4242]);
      expect(opened.rig.logger.eventsOf('job.kill_failed'), isEmpty);
    });

    test('на pid уже другой процесс (время старта изменилось): killed '
        '(охранный тест)', () async {
      store.putText(sessionId, seed());
      late final FakeProcessProbe probe;
      probe = FakeProcessProbe(
        alive: {4242: startedAt},
        onTerminate: (pid) async {
          probe.alive[pid] = startedAt.add(const Duration(hours: 1));
        },
      );

      final opened = await open(probe);

      expect(recoveryOf(), 'killed');
      expect(opened.rig.logger.eventsOf('job.kill_failed'), isEmpty);
    });
  });

  group('Зависшая проба и ошибки пробы при восстановлении (D13.9, мера 4)', () {
    const self = 4000;
    const owner = 5000;
    const fiveSeconds = Duration(seconds: 5);
    const inTime = Duration(seconds: 6);

    test(
      'isAlive(ownerPid) зависает больше 5 с: владелец считается живым, '
      'процесс задачи не трогается, лог owner_alive, открытие в срок',
      () async {
        store.putText(sessionId, seed(ownerPid: owner));
        final clock = FakeClock();
        final probe = FakeProcessProbe(
          pid: self,
          alive: {4242: startedAt},
          onIsAlive: (pid, call) => never<bool>(),
        );

        final opened = await openTimed(probe, clock);

        expect(clock.elapsed, _between(fiveSeconds, inTime));
        expect(probe.startTimeCalls, isEmpty);
        expect(probe.terminated, isEmpty);
        expect(statuses(), ['running']);
        final logs = opened.rig.logger.eventsOf('job.recovery');
        expect(logs.single.fields['action'], 'owner_alive');
      },
    );

    test('isAlive(ownerPid) бросает: владелец жив, задача не трогается '
        '(охранный тест)', () async {
      store.putText(sessionId, seed(ownerPid: owner));
      final probe = FakeProcessProbe(
        pid: self,
        alive: {4242: startedAt},
        onIsAlive: (pid, call) async => throw StateError('kill failed'),
      );

      final opened = await open(probe);

      expect(probe.startTimeCalls, isEmpty);
      expect(probe.terminated, isEmpty);
      expect(statuses(), ['running']);
      expect(
        opened.rig.logger.eventsOf('job.recovery').single.fields['action'],
        'owner_alive',
      );
    });

    final firstIsAlive = <String, Future<bool> Function()>{
      'зависает больше 5 с': () => never<bool>(),
      'бросает': () async => throw StateError('kill failed'),
    };
    for (final entry in firstIsAlive.entries) {
      test('isAlive(pid) ${entry.key}: ответ «жив», дальше проверка времени '
          'старта', () async {
        store.putText(sessionId, seed());
        final clock = FakeClock();
        late final FakeProcessProbe probe;
        probe = FakeProcessProbe(alive: {4242: startedAt});
        probe.onIsAlive = (pid, call) => call == 1
            ? entry.value()
            : Future.value(probe.alive.containsKey(pid));

        await openTimed(probe, clock);

        expect(
          probe.startTimeCalls,
          isNotEmpty,
          reason:
              'время старта не '
              'проверено: ответ ошибки/срока должен быть «жив»',
        );
        expect(probe.startTimeCalls.first, 4242);
        expect(recoveryOf(), 'killed');
        expect(clock.elapsed, lessThanOrEqualTo(inTime));
      });
    }

    test('startTime(pid) зависает больше 5 с: left, процесс не '
        'завершается, открытие в срок', () async {
      store.putText(sessionId, seed());
      final clock = FakeClock();
      final probe = FakeProcessProbe(
        alive: {4242: startedAt},
        onStartTime: (pid, call) => never<DateTime?>(),
      );

      final opened = await openTimed(probe, clock);
      await opened.prompt('go');

      expect(clock.elapsed, _between(fiveSeconds, inTime));
      expect(probe.terminated, isEmpty);
      expect(recoveryOf(), 'left');
      expectUnconfirmedLeft(opened.notices(0).single);
      expect(lastJob().containsKey('pidConfirmed'), isFalse);
      expect(opened.rig.logger.eventsOf('job.kill_failed'), isEmpty);
    });

    test('startTime(pid) бросает: left без pidConfirmed, процесс не '
        'завершается, job.kill_failed нет (Q17)', () async {
      store.putText(sessionId, seed());
      final probe = FakeProcessProbe(
        alive: {4242: startedAt},
        onStartTime: (pid, call) async => throw StateError('ps failed'),
      );

      final opened = await open(probe);
      await opened.prompt('go');

      expect(probe.terminated, isEmpty);
      expect(recoveryOf(), 'left');
      expect(lastJob().containsKey('pidConfirmed'), isFalse);
      expectUnconfirmedLeft(opened.notices(0).single);
      expect(opened.rig.logger.eventsOf('job.kill_failed'), isEmpty);
    });
  });

  group('Повторное открытие открытой сессии (D13.8)', () {
    // Сессия создана здесь, её фоновая задача жива в памяти первой сессии;
    // запись `running` — как её пишет менеджер: у пробы без pid и без пробы
    // поля `ownerPid` в ней нет. Второй `loadSession` того же id в том же
    // рантайме (повторный `session/load` другого соединения) не должен ни
    // проверять, ни завершать процесс задачи, ни писать `interrupted`.
    Future<void> expectReopenLeavesJobAlone(
      FakeProcessProbe? probe, {
      required bool ownerRecorded,
    }) async {
      final rig = RecoveryRig(store, probe, [
        oneCallStep('bg', 'exec', {
          'command': 'npm run dev',
          'run_in_background': true,
        }),
        replyStep('started'),
        replyStep('again'),
      ]);
      rig.session = await rig.runtime.createSession(SessionSpec(cwd: '/proj'));
      await rig.session.prompt([const TextContent('go')]);
      final id = rig.session.id;
      final running = jobLinesOf(store.textOf(id)!).single;
      expect(running['status'], 'running');
      expect(running.containsKey('ownerPid'), ownerRecorded);
      final before = probe?.calls;

      final second = await rig.runtime.loadSession(
        id,
        const SessionHostPorts(),
      );
      await second.prompt([const TextContent('again')]);

      if (probe != null) {
        expect(probe.calls, before, reason: 'проба не вызывается');
        expect(probe.terminated, isEmpty);
      }
      expect(jobLinesOf(store.textOf(id)!).map((j) => j['status']), [
        'running',
      ]);
      final notices = [
        for (final m in rig.contexts.last.messages.whereType<UserMessage>())
          for (final b in m.content.whereType<TextContent>())
            if (b.text.startsWith('<job-notice')) b.text,
      ];
      expect(notices, isEmpty);
      final logs = rig.logger.eventsOf('job.recovery');
      expect(logs, hasLength(1));
      expect(logs.single.fields['action'], 'owner_alive');
      expect(logs.single.fields['job_id'], running['jobId']);
      expect(
        rig.env.spawnCalls,
        hasLength(1),
        reason: 'задача не запущена заново',
      );
    }

    test(
      'проба с pid: null (Windows): задача первой сессии не трогается',
      () async {
        await expectReopenLeavesJobAlone(
          // pid первого процесса SpawningEnv — 1000.
          FakeProcessProbe(alive: {1000: startedAt}),
          ownerRecorded: false,
        );
      },
    );

    test('без пробы: задача первой сессии не получает interrupted', () async {
      await expectReopenLeavesJobAlone(null, ownerRecorded: false);
    });

    test('проба с pid, ownerPid записи равен pid этого процесса и сессия '
        'открыта: владелец — этот процесс, задача не трогается', () async {
      await expectReopenLeavesJobAlone(
        FakeProcessProbe(pid: 4000, alive: {1000: startedAt}),
        ownerRecorded: true,
      );
    });
  });

  group('Параллельность восстановления (D13.9, мера 5)', () {
    test('10 записей running, проба отвечает по сигналу: одновременно '
        'ровно 4 вызова, все 10 обработаны, interrupted в порядке записей '
        'running', () async {
      const count = 10;
      String id(int i) => 'job_${i.toString().padLeft(8, '0')}';
      final lines = <String>[
        header(cwd: '/proj'),
        user('u1', null),
        answer(
          'a1',
          'u1',
          calls: [
            (
              'c1',
              'exec',
              {'command': 'npm run dev', 'run_in_background': true},
            ),
          ],
        ),
      ];
      var parent = 'a1';
      for (var i = 1; i <= count; i++) {
        lines.add(
          jobLine(
            'j$i',
            parent,
            jobId: id(i),
            status: 'running',
            pid: 4300 + i,
          ),
        );
        parent = 'j$i';
      }
      lines
        ..add(toolResult('r1', parent, callId: 'c1', tool: 'exec'))
        ..add(answer('a2', 'r1', text: 'started'));
      store.putText(sessionId, journal(lines));

      final gates = <Completer<void>>[];
      late final FakeProcessProbe probe;
      probe = FakeProcessProbe(
        alive: {for (var i = 1; i <= count; i++) 4300 + i: startedAt},
      );
      probe.onIsAlive = (pid, call) {
        final gate = Completer<void>();
        gates.add(gate);
        return gate.future.then((_) => probe.alive.containsKey(pid));
      };

      var done = false;
      final opening = open(probe)..then((_) => done = true);
      // Каждый раунд отпускает один (последний) вызов: порядок завершения не
      // совпадает с порядком записей, а освободившееся место занимает
      // следующая задача пула.
      for (var round = 0; !done && round < 200; round++) {
        await pumpEventQueue();
        if (gates.isNotEmpty) gates.removeLast().complete();
      }
      await opening;

      expect(probe.maxInFlight, 4, reason: 'пул восстановления — 4 задачи');
      expect(probe.terminated.toSet(), {
        for (var i = 1; i <= count; i++) 4300 + i,
      });
      final interrupted = [
        for (final j in jobLinesOf(store.textOf(sessionId)!))
          if (j['status'] == 'interrupted') j,
      ];
      expect(interrupted.map((j) => j['jobId']), [
        for (var i = 1; i <= count; i++) id(i),
      ]);
      expect(interrupted.map((j) => j['recovery']), everyElement('killed'));
    });
  });

  // ---------------------------------------------------------------------------
  // Задача 2.11: исправления ревью итерации 2, раунд 2 (design.md D13.5, D13.8,
  // D13.9, меры 7–9). Ответ `protectedTarget` проверяет
  // `job_recovery_protected_test.dart`.
  // ---------------------------------------------------------------------------

  /// Журнал с записями `running` по порядку [records] (у каждой свои `pid`,
  /// время старта и владелец), общим ходом `exec` до них и ответом после.
  String seedMany(
    List<({String jobId, int pid, String? procStart, int? ownerPid})> records,
  ) {
    final lines = <String>[
      header(cwd: '/proj'),
      user('u1', null),
      answer(
        'a1',
        'u1',
        calls: [
          ('c1', 'exec', {'command': 'npm run dev', 'run_in_background': true}),
        ],
      ),
    ];
    var parent = 'a1';
    for (var i = 0; i < records.length; i++) {
      final r = records[i];
      lines.add(
        jobLine(
          'j${i + 1}',
          parent,
          jobId: r.jobId,
          status: 'running',
          pid: r.pid,
          procStart: r.procStart,
          ownerPid: r.ownerPid,
        ),
      );
      parent = 'j${i + 1}';
    }
    lines
      ..add(toolResult('r1', parent, callId: 'c1', tool: 'exec'))
      ..add(answer('a2', 'r1', text: 'started'));
    return journal(lines);
  }

  /// Значения `recovery` записей `interrupted` по порядку журнала.
  List<Object?> recoveries() => [
    for (final j in jobLinesOf(store.textOf(sessionId)!))
      if (j['status'] == 'interrupted') j['recovery'],
  ];

  group('Перебор времени старта: одна попытка на pid (D13.9, мера 8)', () {
    // Подделка перебирает `procStart` у записей с одним `pid`: подходящая
    // запись не первая, и без правила «одна попытка» она бы совпала.
    String jid(int n) => 'job_${n.toString().padLeft(8, '0')}';

    test('три записи с одним pid, подходящее время у второй: проба по '
        'процессу только для первой (left), завершения нет, остальные '
        'unknown без вызовов и без pid', () async {
      store.putText(
        sessionId,
        seedMany([
          (
            jobId: jid(1),
            pid: 4242,
            procStart: '2026-10-21T08:02:05Z',
            ownerPid: null,
          ),
          (
            jobId: jid(2),
            pid: 4242,
            procStart: '2026-10-21T08:02:00Z',
            ownerPid: null,
          ),
          (
            jobId: jid(3),
            pid: 4242,
            procStart: '2026-10-21T08:02:03Z',
            ownerPid: null,
          ),
        ]),
      );
      final probe = FakeProcessProbe(alive: {4242: startedAt});

      final opened = await open(probe);
      await opened.prompt('go');

      expect(probe.terminated, isEmpty);
      expect(probe.isAliveCalls, [4242]);
      expect(probe.startTimeCalls, [4242]);
      expect(statuses().where((s) => s == 'interrupted'), hasLength(3));
      expect(recoveries(), ['left', 'unknown', 'unknown']);
      final notices = opened.notices(0).join('\n');
      expect(
        notices,
        isNot(contains('(pid')),
        reason: 'время старта первой записи не совпало: pid не называется',
      );
      expect(
        RegExp(r'It may still be running\.').allMatches(notices),
        hasLength(1),
        reason: 'фраза left без pid только у первой записи (Q17)',
      );
    });

    test(
      'подходящее время у первой записи: она завершена, остальные с тем '
      'же pid — unknown без вызовов пробы и без pid в уведомлениях',
      () async {
        store.putText(
          sessionId,
          seedMany([
            (
              jobId: jid(1),
              pid: 4242,
              procStart: '2026-10-21T08:02:00Z',
              ownerPid: null,
            ),
            (
              jobId: jid(2),
              pid: 4242,
              procStart: '2026-10-21T08:02:00Z',
              ownerPid: null,
            ),
            (
              jobId: jid(3),
              pid: 4242,
              procStart: '2026-10-21T08:02:09Z',
              ownerPid: null,
            ),
          ]),
        );
        final probe = FakeProcessProbe(alive: {4242: startedAt});

        final opened = await open(probe);
        await opened.prompt('go');

        expect(probe.terminated, [4242]);
        expect(probe.isAliveCalls, [
          4242,
          4242,
        ], reason: 'проверка и перепроверка');
        expect(probe.startTimeCalls, [4242]);
        expect(recoveries(), ['killed', 'unknown', 'unknown']);
        expect(opened.notices(0).join('\n'), isNot(contains('pid')));
      },
    );
  });

  group('Предел записей за открытие (D13.9, мера 8; Q14, Q15)', () {
    const total = 70;
    const limit = 64;
    const self = 4000;
    String jid(int n) => 'job_${n.toString().padLeft(8, '0')}';
    // Один неживой владелец на все записи: предел 64 проверяется отдельно от
    // предела 16 разных владельцев (Q18, D13.8).
    const owner = 9000;
    final records = [
      for (var i = 1; i <= total; i++)
        (jobId: jid(i), pid: 5000 + i, procStart: null, ownerPid: owner),
    ];

    test('70 записей running: обработаны первые 64, остальные 6 остаются '
        'running без вызовов пробы (в том числе isAlive(ownerPid)) и без '
        'записей; один лог job.recovery_skipped без job_id', () async {
      store.putText(sessionId, seedMany(records));
      final probe = FakeProcessProbe(pid: self);

      final opened = await open(probe);

      final interrupted = [
        for (final j in jobLinesOf(store.textOf(sessionId)!))
          if (j['status'] == 'interrupted') j['jobId'],
      ];
      expect(interrupted, [for (var i = 1; i <= limit; i++) jid(i)]);
      expect(statuses().where((s) => s == 'running'), hasLength(total));
      final skippedProcesses = {
        for (var i = limit + 1; i <= total; i++) 5000 + i,
      };
      expect(
        probe.isAliveCalls.where(skippedProcesses.contains),
        isEmpty,
        reason: 'процесс сверх предела не проверяется',
      );
      expect(probe.startTimeCalls.where(skippedProcesses.contains), isEmpty);
      expect(probe.terminated.where(skippedProcesses.contains), isEmpty);
      expect(
        opened.rig.logger.eventsOf('job.recovery'),
        hasLength(limit),
        reason: 'по одной строке на обработанную запись, не на пропущенную',
      );
      final skipped = opened.rig.logger.eventsOf('job.recovery_skipped');
      expect(skipped, hasLength(1));
      expect(skipped.single.level, LogLevel.warning);
      expect(skipped.single.fields['skipped'], total - limit);
      expect(skipped.single.fields['limit'], limit);
      expect(skipped.single.fields['owner_limit'], 16);
      expect(skipped.single.fields.containsKey('job_id'), isFalse);
      expect(
        skipped.single.fields.keys,
        everyElement(
          isIn(const ['session_id', 'skipped', 'limit', 'owner_limit']),
        ),
      );
    });

    test('следующее открытие обрабатывает оставшиеся записи и не пишет '
        'job.recovery_skipped', () async {
      store.putText(sessionId, seedMany(records));
      await open(FakeProcessProbe(pid: self));
      final second = FakeProcessProbe(pid: self);

      final opened = await open(second);

      final interrupted = [
        for (final j in jobLinesOf(store.textOf(sessionId)!))
          if (j['status'] == 'interrupted') j['jobId'],
      ];
      expect(interrupted.toSet(), {for (var i = 1; i <= total; i++) jid(i)});
      expect(second.isAliveCalls.toSet(), {
        for (var i = limit + 1; i <= total; i++) 5000 + i,
        owner,
      }, reason: 'только оставшиеся 6 записей: их процесс и общий владелец');
      expect(opened.rig.logger.eventsOf('job.recovery_skipped'), isEmpty);
    });
  });

  group(
    'Невалидный ownerPid и предел владельцев (Q18; D13.8, D13.9, мера 8)',
    () {
      const self = 4000;
      String jid(int n) => 'job_${n.toString().padLeft(8, '0')}';

      Set<String> interruptedIds() => {
        for (final j in jobLinesOf(store.textOf(sessionId)!))
          if (j['status'] == 'interrupted') j['jobId']! as String,
      };

      for (final invalid in [0, 1]) {
        test('ownerPid $invalid: проба по владельцу не вызывается, задача '
            'восстановлена', () async {
          store.putText(sessionId, seed(ownerPid: invalid));
          // Процесс с таким pid «жив»: прежний код счёл бы владельца живым.
          final probe = FakeProcessProbe(
            pid: self,
            alive: {invalid: startedAt, 4242: startedAt},
          );

          final opened = await open(probe);

          expect(probe.isAliveCalls.where((p) => p <= 1), isEmpty);
          expect(probe.startTimeCalls.where((p) => p <= 1), isEmpty);
          expect(statuses(), ['running', 'interrupted']);
          expect(recoveryOf(), 'killed');
          expect(probe.terminated, [4242]);
          expect(
            opened.rig.logger
                .eventsOf('job.recovery')
                .map((e) => e.fields['action']),
            ['killed'],
          );
        });
      }

      test('70 записей живого ownerPid и 3 записи без владельца в конце: один '
          'isAlive(ownerPid), три записи обработаны, предела нет', () async {
        const owner = 7000;
        store.putText(
          sessionId,
          seedMany([
            for (var i = 1; i <= 70; i++)
              (jobId: jid(i), pid: 5000 + i, procStart: null, ownerPid: owner),
            for (var i = 71; i <= 73; i++)
              (jobId: jid(i), pid: 5000 + i, procStart: null, ownerPid: null),
          ]),
        );
        final probe = FakeProcessProbe(pid: self, alive: {owner: startedAt});

        final opened = await open(probe);

        expect(probe.isAliveCalls.where((p) => p == owner), hasLength(1));
        expect(interruptedIds(), {jid(71), jid(72), jid(73)});
        expect(
          statuses().where((s) => s == 'running'),
          hasLength(73),
          reason: 'записи живого владельца не тронуты',
        );
        expect(
          opened.rig.logger.eventsOf('job.recovery_skipped'),
          isEmpty,
          reason: 'owner_alive в предел 64 не входит',
        );
        expect(
          opened.rig.logger
              .eventsOf('job.recovery')
              .where((e) => e.fields['action'] == 'owner_alive'),
          hasLength(70),
        );
      });

      test('20 разных неживых ownerPid: isAlive только для первых 16, '
          'четыре записи остаются running, один лог job.recovery_skipped с '
          'owner_limit', () async {
        store.putText(
          sessionId,
          seedMany([
            for (var i = 1; i <= 20; i++)
              (
                jobId: jid(i),
                pid: 5000 + i,
                procStart: null,
                ownerPid: 8000 + i,
              ),
          ]),
        );
        final probe = FakeProcessProbe(pid: self);

        final opened = await open(probe);

        // Пул из 4 может переставить вызовы: сравниваются множества.
        final owners = probe.isAliveCalls.where((p) => p >= 8000).toList();
        expect(owners, hasLength(16));
        expect(owners.toSet(), {for (var i = 1; i <= 16; i++) 8000 + i});
        expect(
          probe.isAliveCalls.where((p) => p > 5016 && p < 8000),
          isEmpty,
          reason: 'процессы записей за пределом не проверяются',
        );
        expect(interruptedIds(), {for (var i = 1; i <= 16; i++) jid(i)});
        expect(statuses().where((s) => s == 'running'), hasLength(20));
        final skipped = opened.rig.logger.eventsOf('job.recovery_skipped');
        expect(skipped, hasLength(1));
        expect(skipped.single.level, LogLevel.warning);
        expect(skipped.single.fields['skipped'], 4);
        expect(skipped.single.fields['limit'], 64);
        expect(skipped.single.fields['owner_limit'], 16);
        expect(skipped.single.fields.containsKey('job_id'), isFalse);
      });

      test('следующее открытие обрабатывает записи за пределом владельцев '
          'и не пишет job.recovery_skipped', () async {
        store.putText(
          sessionId,
          seedMany([
            for (var i = 1; i <= 20; i++)
              (
                jobId: jid(i),
                pid: 5000 + i,
                procStart: null,
                ownerPid: 8000 + i,
              ),
          ]),
        );
        await open(FakeProcessProbe(pid: self));

        final opened = await open(FakeProcessProbe(pid: self));

        expect(interruptedIds(), {for (var i = 1; i <= 20; i++) jid(i)});
        expect(opened.rig.logger.eventsOf('job.recovery_skipped'), isEmpty);
      });
    },
  );

  group('Открытие во время закрытия (D13.5, D13.8)', () {
    const self = 4000;
    final steps = [
      oneCallStep('bg', 'exec', {
        'command': 'npm run dev',
        'run_in_background': true,
      }),
      replyStep('started'),
      replyStep('again'),
    ];

    /// Сессия с фоновой задачей, чей `kill()` ждёт `finishKill()` теста.
    Future<(RecoveryRig, SpawningEnv, FakeProcessProbe)> started(
      SessionStore sessions,
    ) async {
      final env = SpawningEnv(hangingKills: {0});
      // pid первого процесса `SpawningEnv` — 1000.
      final probe = FakeProcessProbe(pid: self, alive: {1000: startedAt});
      final rig = RecoveryRig(sessions, probe, steps, env: env);
      rig.session = await rig.runtime.createSession(SessionSpec(cwd: '/proj'));
      await rig.session.prompt([const TextContent('go')]);
      // Упавший тест не оставляет `close()` без ответа процесса.
      addTearDown(env.processes.single.finishKill);
      expect(
        jobLinesOf(store.textOf(rig.session.id)!).single['ownerPid'],
        self,
        reason: 'владелец записан: ветка «pid владельца равен pid процесса»',
      );
      return (rig, env, probe);
    }

    List<String> statusesOf(SessionId id) => [
      for (final j in jobLinesOf(store.textOf(id)!)) j['status']! as String,
    ];

    test('loadSession того же id не завершается до конца close(): проба по '
        'процессу задачи не вызывается, interrupted и уведомления о задаче '
        'нет, итог — killed/session_close', () async {
      final (rig, env, probe) = await started(store);
      final id = rig.session.id;
      final callsBefore = probe.calls;
      final closing = rig.session.close();
      await pumpEventQueue(times: 30);
      expect(env.processes.single.killCalls, 1, reason: 'close() ждёт kill()');
      var loaded = false;
      final loading = rig.runtime
          .loadSession(id, const SessionHostPorts())
          .then((s) {
            loaded = true;
            return s;
          });

      await pumpEventQueue(times: 30);
      expect(loaded, isFalse, reason: 'закрытие ещё идёт');
      expect(probe.calls, callsBefore, reason: 'проба не вызывалась');

      await env.processes.single.finishKill();
      await closing;
      final second = await loading.timeout(const Duration(seconds: 5));
      await second.prompt([const TextContent('again')]);

      expect(probe.calls, callsBefore);
      expect(probe.terminated, isEmpty);
      expect(statusesOf(id), ['running', 'killed']);
      expect(jobLinesOf(store.textOf(id)!).last['killedBy'], 'session_close');
      // Итог закрытия — обычное уведомление D13.7 (как в «Закрытие сессии и
      // следующее открытие»), а не уведомление восстановления: фраз про
      // восстановление нет.
      final notices = noticesIn(rig.contexts.last);
      expect(notices, hasLength(1));
      expect(
        notices.single,
        contains('stopped because the session was closed'),
      );
      expect(notices.single, isNot(contains('recovery')));
      expect(
        rig.logger.eventsOf('job.recovery'),
        isEmpty,
        reason: 'у закрытой сессии нет записей running',
      );
    });

    test('close() начался, когда loadSession уже прошёл ожидание закрытия и '
        'открывает журнал: для этого открытия сессия — живой владелец '
        '(owner_alive), задача не трогается', () async {
      final gated = GatedOpenStore(store);
      final (rig, env, probe) = await started(gated);
      final id = rig.session.id;
      final callsBefore = probe.calls;
      gated.holdOpen();
      var loaded = false;
      final loading = rig.runtime
          .loadSession(id, const SessionHostPorts())
          .then((s) {
            loaded = true;
            return s;
          });
      await pumpEventQueue(times: 30);
      expect(loaded, isFalse, reason: 'открытие журнала ещё не завершено');

      // Закрытие начато уже после ожидания и до проверки владельца.
      final closing = rig.session.close();
      await pumpEventQueue(times: 30);
      expect(env.processes.single.killCalls, 1);
      gated.releaseOpen();
      await loading.timeout(const Duration(seconds: 5));

      expect(probe.calls, callsBefore, reason: 'задача не опрашивается');
      expect(probe.terminated, isEmpty);
      expect(statusesOf(id), ['running'], reason: 'interrupted не пишется');
      final logs = rig.logger.eventsOf('job.recovery');
      expect(logs, hasLength(1));
      expect(logs.single.fields['action'], 'owner_alive');

      await env.processes.single.finishKill();
      await closing;
      expect(statusesOf(id), ['running', 'killed']);
    });
  });

  group('Зависшая проба при перепроверке и проверке владельца (D13.9, '
      'меры 4, 7)', () {
    const self = 4000;
    const owner = 5000;

    // `isAlive` перепроверки не отвечает за 5 с — ответ «жив», решает время
    // старта: прежнее — процесс остался (left), другое — pid занят чужим
    // (killed).
    final recheck = <String, ({DateTime start, String action, int failed})>{
      'то же время старта': (start: startedAt, action: 'left', failed: 1),
      'другое время старта': (
        start: startedAt.add(const Duration(hours: 1)),
        action: 'killed',
        failed: 0,
      ),
    };
    for (final entry in recheck.entries) {
      test('isAlive перепроверки зависает: ${entry.key} → '
          '${entry.value.action}', () async {
        store.putText(sessionId, seed());
        final clock = FakeClock();
        final probe = FakeProcessProbe(
          alive: {4242: startedAt},
          onTerminate: (pid) async {},
        );
        probe.onIsAlive = (pid, call) =>
            call == 1 ? Future.value(true) : never<bool>();
        probe.onStartTime = (pid, call) async =>
            call == 1 ? startedAt : entry.value.start;

        final opened = await openTimed(probe, clock);

        expect(recoveryOf(), entry.value.action);
        expect(
          opened.rig.logger.eventsOf('job.kill_failed'),
          hasLength(entry.value.failed),
        );
        expect(probe.startTimeCalls, [4242, 4242]);
      });
    }

    test('проверка владельца не вызывает startTime: зависающий startTime не '
        'задерживает owner_alive, счётчик вызовов — 0', () async {
      store.putText(sessionId, seed(ownerPid: owner));
      final clock = FakeClock();
      final probe = FakeProcessProbe(
        pid: self,
        alive: {owner: startedAt, 4242: startedAt},
        onStartTime: (pid, call) => never<DateTime?>(),
      );

      final opened = await openTimed(probe, clock);

      expect(probe.startTimeCalls, isEmpty);
      expect(clock.elapsed, Duration.zero);
      expect(
        opened.rig.logger.eventsOf('job.recovery').single.fields['action'],
        'owner_alive',
      );
    });
  });

  group('Логи восстановления без чувствительных полей (D9, D13.6, D13.9)', () {
    const self = 4000;
    const owner = 5000;
    // Каждый исход: журнал, проба, ожидаемый `action` у `job.recovery`.
    final scenarios =
        <
          String,
          ({String journal, FakeProcessProbe Function() probe, String action})
        >{
          'killed': (
            journal: seed(),
            probe: () => FakeProcessProbe(alive: {4242: startedAt}),
            action: 'killed',
          ),
          'left (завершение не удалось)': (
            journal: seed(),
            probe: () => FakeProcessProbe(
              alive: {4242: startedAt},
              terminateError: StateError('secret-error-text'),
            ),
            action: 'left',
          ),
          'gone': (
            journal: seed(),
            probe: () => FakeProcessProbe(),
            action: 'gone',
          ),
          'unknown': (
            journal: seed(host: 'host-b'),
            probe: () => FakeProcessProbe(alive: {4242: startedAt}),
            action: 'unknown',
          ),
          'owner_alive': (
            journal: seed(ownerPid: owner),
            probe: () => FakeProcessProbe(
              pid: self,
              alive: {owner: startedAt, 4242: startedAt},
            ),
            action: 'owner_alive',
          ),
        };
    for (final entry in scenarios.entries) {
      test('${entry.key}: поля только из session_id, job_id, action; ни '
          'команды, ни cwd, ни pid', () async {
        store = MemorySessionStore()..putText(sessionId, entry.value.journal);

        final opened = await open(entry.value.probe());

        final recovery = opened.rig.logger.eventsOf('job.recovery');
        expect(recovery, hasLength(1));
        expect(recovery.single.fields['action'], entry.value.action);
        final logs = [
          ...recovery,
          ...opened.rig.logger.eventsOf('job.kill_failed'),
        ];
        for (final log in logs) {
          expect(
            log.fields.keys,
            everyElement(isIn(const ['session_id', 'job_id', 'action'])),
          );
          expect(log.fields['job_id'], jobId);
          final text = '${log.fields}';
          for (final secret in [
            'npm run dev',
            '/proj',
            '4242',
            '$owner',
            '$self',
            'secret-error-text',
          ]) {
            expect(text, isNot(contains(secret)));
          }
        }
      });
    }
  });
}

int _noticeRecords(String journalText) =>
    RegExp(r'"origin":"job_notice"').allMatches(journalText).length;

/// Двигает часы теста, пока [future] не завершится: `elapse(1 с)` и оборот
/// очереди событий. Один `elapse(7 с)` не годится: таймеры следующих фаз
/// (перепроверка, срок 5 с) создаются только после предыдущих.
///
/// Потолок — [limit] по часам теста: зависание реализации превращается в
/// падение теста, а не в ожидание таймаута раннера. Время завершения читается
/// из `clock.elapsed`.
Future<T> _settle<T>(
  Future<T> future,
  FakeClock clock, {
  Duration limit = const Duration(seconds: 120),
}) async {
  var done = false;
  Object? error;
  StackTrace? stack;
  T? value;
  future.then(
    (v) {
      done = true;
      value = v;
    },
    onError: (Object e, StackTrace s) {
      done = true;
      error = e;
      stack = s;
    },
  );
  while (!done && clock.elapsed < limit) {
    await pumpEventQueue();
    if (done) break;
    await clock.elapse(const Duration(seconds: 1));
  }
  if (!done) {
    fail('не завершилось за ${limit.inSeconds} с по часам теста');
  }
  if (error != null) Error.throwWithStackTrace(error!, stack!);
  return value as T;
}

/// Длительность между [low] и [high] включительно (`inInclusiveRange` работает
/// только с числами).
Matcher _between(Duration low, Duration high) =>
    allOf(greaterThanOrEqualTo(low), lessThanOrEqualTo(high));
