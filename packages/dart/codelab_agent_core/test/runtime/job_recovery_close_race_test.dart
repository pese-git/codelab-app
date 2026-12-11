import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:test/test.dart';

import '../session/job_lines.dart';
import '../subagents/subagent_rig.dart' show oneCallStep, replyStep;
import '../support/fake_process_probe.dart';
import '../support/spawning_env.dart';
import 'job_recovery_rig.dart';
import 'job_session_rig.dart' show noticesIn;

/// Гонка `close()` и `loadSession` одного id (agent-sessions «Восстановление
/// фоновых задач после сбоя»; design.md change `add-background-jobs`, D13.8,
/// «Гонка `close()` и `loadSession`»; задача 2.14).
///
/// Почему отдельный файл: обычный `GatedOpenStore` задерживает само чтение
/// журнала, и `close()` успевает дописать итог ДО чтения — снимок тогда не
/// содержит `running`, и сирот нет при любом предикате. Здесь
/// `GatedOpenStore(readFirst: true)` читает журнал сразу, а ответ задерживает:
/// снимок остаётся с `running`, хотя `close()` потом и начинается, и
/// завершается.
///
/// Что проверяется: ответ «открыта другая сессия» фиксируется сразу после
/// ожидания закрытий, до чтения журнала; закрытие, начатое и завершённое
/// после этого, не превращает задачу закрытой сессии в сироту.
void main() {
  const self = 4000;
  final startedAt = DateTime.utc(2026, 10, 21, 8, 2, 0);
  final steps = [
    oneCallStep('bg', 'exec', {
      'command': 'npm run dev',
      'run_in_background': true,
    }),
    replyStep('started'),
    replyStep('again'),
  ];

  test('close() начат и завершён после того, как open отдал снимок с '
      'running: owner_alive, проба не вызывается, interrupted и уведомления '
      'восстановления нет', () async {
    final memory = MemorySessionStore();
    final gated = GatedOpenStore(memory, readFirst: true);
    final env = SpawningEnv(hangingKills: {0});
    // pid первого процесса `SpawningEnv` — 1000.
    final probe = FakeProcessProbe(pid: self, alive: {1000: startedAt});
    final rig = RecoveryRig(gated, probe, steps, env: env);
    rig.session = await rig.runtime.createSession(SessionSpec(cwd: '/proj'));
    await rig.session.prompt([const TextContent('go')]);
    // Упавший тест не оставляет `close()` без ответа процесса.
    addTearDown(env.processes.single.finishKill);
    final id = rig.session.id;
    List<String> statuses() => [
      for (final j in jobLinesOf(memory.textOf(id)!)) j['status']! as String,
    ];
    final callsBefore = probe.calls;

    gated.holdOpen();
    var loaded = false;
    final loading = rig.runtime.loadSession(id, const SessionHostPorts()).then((
      s,
    ) {
      loaded = true;
      return s;
    });
    await gated.snapshotRead;
    expect(loaded, isFalse, reason: 'ответ open задержан');
    expect(gated.readStatuses, [
      'running',
    ], reason: 'снимок прочитан до закрытия: в нём только running');

    // Закрытие начато и завершено уже после чтения журнала.
    final closing = rig.session.close();
    await pumpEventQueue(times: 30);
    expect(env.processes.single.killCalls, 1);
    await env.processes.single.finishKill();
    await closing;
    expect(statuses(), ['running', 'killed']);
    gated.releaseOpen();
    final second = await loading.timeout(const Duration(seconds: 5));
    await second.prompt([const TextContent('again')]);

    expect(probe.calls, callsBefore, reason: 'проба по задаче не вызывается');
    expect(probe.terminated, isEmpty);
    expect(statuses(), ['running', 'killed'], reason: 'interrupted нет');
    final logs = rig.logger.eventsOf('job.recovery');
    expect(logs, hasLength(1));
    expect(logs.single.fields['action'], 'owner_alive');
    expect(
      noticesIn(rig.contexts.last),
      isEmpty,
      reason: 'уведомления восстановления нет: итог закрытия — не сирота',
    );
  });
}
