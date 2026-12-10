import 'package:codelab_agent_core/codelab_agent_core.dart';
// Прямая сборка рантайма над общим хранилищем: второе открытие сессии — это
// второй рантайм над теми же записями («процесс агента перезапущен»). Шов
// тестов, а не публичный API (PKG-5).
import 'package:codelab_agent_core/src/runtime/agent_runtime.dart'
    show AgentRuntimeImpl;
import 'package:codelab_agent_core/src/tools/builtin/exec.dart' show ExecTool;
import 'package:codelab_agent_core/src/tools/registry.dart' show ToolRegistry;
import 'package:codelab_agent_core/testing.dart';
import 'package:test/test.dart';

import '../host/core_harness.dart' show inMemoryJournal;
import '../permissions/fake_gate.dart';
import '../session/job_lines.dart';
import '../session/journal_lines.dart';
import '../subagents/subagent_rig.dart' show oneCallStep, replyStep;
import '../support/fake_process_probe.dart';
import '../support/models.dart';
import '../support/spawning_env.dart';
import 'job_session_rig.dart' show JobRig, bgStep, noticesIn, textStep;

/// Восстановление фоновых задач после сбоя (agent-sessions «Восстановление
/// фоновых задач после сбоя»; design.md change `add-background-jobs`, D8, D13;
/// `agent-core/17-9` §17.9.9; задача 2.3).
///
/// Красные до задачи 2.4: нет порта `ProcessProbe` и `AgentCoreServices.
/// processProbe` (компиляция); затем — восстановления после `loadSession`,
/// записи `interrupted` с исходом `recovery` (D13.6), ожидающих уведомлений по
/// журналу и их текста (D13.7). Задача 2.4a (`ownerPid`, Q10) ждёт решения и
/// здесь не покрыта.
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

  setUp(() => store = MemorySessionStore());

  /// Открывает сессию рантаймом «нового процесса агента» над общим
  /// хранилищем. Каждый вызов — отдельный рантайм со своим пробником.
  Future<_Opened> open(
    FakeProcessProbe? probe, {
    List<Map<String, Object?>>? steps,
    bool jobsEnabled = true,
  }) async {
    final rig = _Rig(
      store,
      probe,
      steps ?? [replyStep('ok')],
      jobsEnabled: jobsEnabled,
    );
    rig.session = await rig.runtime.loadSession(
      sessionId,
      const SessionHostPorts(),
    );
    return _Opened(rig);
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
      expect(notice, contains('It may still be running (pid 4242).'));
      expect(notice, isNot(contains('It was terminated during recovery.')));
      expect(
        jobLinesOf(store.textOf(sessionId)!).last['status'],
        'interrupted',
      );
      expect(recoveryOf(), 'left');
    });

    test('в записи нет procStart: процесс не трогается, фраза с pid', () async {
      store.putText(sessionId, seed(procStart: null));
      final probe = FakeProcessProbe(alive: {4242: startedAt});

      final opened = await open(probe);
      await opened.prompt('go');

      expect(probe.terminated, isEmpty);
      expect(
        opened.notices(0).single,
        contains('It may still be running (pid 4242).'),
      );
      expect(recoveryOf(), 'left');
    });

    test('проба не знает время старта живого процесса: не трогается, '
        'фраза с pid', () async {
      store.putText(sessionId, seed());
      final probe = FakeProcessProbe(alive: {4242: null});

      final opened = await open(probe);
      await opened.prompt('go');

      expect(probe.terminated, isEmpty);
      expect(
        opened.notices(0).single,
        contains('It may still be running (pid 4242).'),
      );
      expect(recoveryOf(), 'left');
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
}

int _noticeRecords(String journalText) =>
    RegExp(r'"origin":"job_notice"').allMatches(journalText).length;

/// Рантайм «нового процесса агента» над общим хранилищем и пробой.
///
/// Почему не `JobRig`: тому нужен один скрипт на создаваемую сессию и своё
/// хранилище, а здесь сессия открывается из заранее собранного журнала
/// (`loadSession`), и общий `JobRig` не должен получать порт, которого ещё
/// нет (его тесты компилируются в итерации 2 до реализации).
final class _Rig {
  _Rig(
    MemorySessionStore store,
    FakeProcessProbe? probe,
    List<Map<String, Object?>> steps, {
    bool jobsEnabled = true,
  }) : env = SpawningEnv() {
    runtime = AgentRuntimeImpl(
      profile: HostProfile.of('embedded-app-desktop').narrowed({
        ...inMemoryJournal,
        HostCapability.fileListing: const CapabilityOff('тест без листинга'),
      }),
      services: AgentCoreServices(
        baseEnv: env,
        gate: FakeGate(),
        logger: logger,
        clock: clock,
        ids: SequentialIdGenerator(),
        sessions: store,
        processProbe: probe,
      ),
      config: CoreConfig(
        defaultModel: subagentTestModel,
        jobs: JobsConfig(enabled: jobsEnabled),
      ),
      registry: ToolRegistry()..register(ExecTool()),
      stream: (ref, context, {CancelToken? cancel}) {
        contexts.add(context);
        // Последний шаг повторяется: часть тестов делает больше ходов.
        final step = steps[(contexts.length - 1).clamp(0, steps.length - 1)];
        return ScriptedStreamFunction.fromJson({
          'steps': [step],
        }, clock: clock).call(ref, context, cancel: cancel);
      },
    );
  }

  final SpawningEnv env;
  final clock = FakeClock();
  final logger = RecordingLogger();
  final contexts = <LlmContext>[];
  late final AgentRuntimeImpl runtime;
  late AgentSession session;
}

final class _Opened {
  _Opened(this.rig);

  final _Rig rig;

  Future<TurnResult> prompt(String text) =>
      rig.session.prompt([TextContent(text)]);

  /// Тексты уведомлений `<job-notice` в [request]-м запросе к модели.
  List<String> notices(int request) => [
    for (final m in rig.contexts[request].messages.whereType<UserMessage>())
      for (final b in m.content.whereType<TextContent>())
        if (b.text.startsWith('<job-notice')) b.text,
  ];
}
