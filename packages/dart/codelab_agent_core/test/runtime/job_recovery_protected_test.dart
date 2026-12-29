import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:test/test.dart';

import '../session/job_lines.dart';
import '../session/journal_lines.dart';
import '../subagents/subagent_rig.dart' show replyStep;
import '../support/fake_process_probe.dart';
import 'job_recovery_rig.dart';

/// Цель восстановления — агент или его предок: ответ пробы
/// `TreeTermination.protectedTarget` (agent-sessions «Восстановление
/// фоновых задач после сбоя»; design.md change `add-background-jobs`, D13.1,
/// D13.6, D13.9, мера 2; решение Q13 и его расширение на предка агента).
///
/// Что проверяется: исход `unknown`, перепроверки нет (`isAlive` и
/// `startTime` после `terminateTree` не вызываются), `job.kill_failed` не
/// пишется, в уведомлении нет фразы с `pid` — иначе модель получила бы pid
/// предка агента (терминал, app) как «возможно, ещё работающую задачу» и
/// могла бы вызвать `kill <pid>`. Для сравнения обычный ответ `attempted`
/// перепроверяется и даёт `killed`.
void main() {
  const sessionId = SessionId('01JB8Q2W6R9T3M5K7N1P4X8Z0C');
  const jobId = 'job_k3f9a1c2';
  final startedAt = DateTime.utc(2026, 10, 21, 8, 2, 0);

  /// Журнал с одной фоновой задачей `pid` 4242 в состоянии `running`.
  String seed() => journal([
    header(cwd: '/proj'),
    user('u1', null),
    answer(
      'a1',
      'u1',
      calls: [
        ('c1', 'exec', {'command': 'npm run dev', 'run_in_background': true}),
      ],
    ),
    jobLine('j1', 'a1', jobId: jobId, status: 'running'),
    toolResult('r1', 'j1', callId: 'c1', tool: 'exec'),
    answer('a2', 'r1', text: 'started'),
  ]);

  late MemorySessionStore store;

  setUp(() => store = MemorySessionStore()..putText(sessionId, seed()));

  Future<RecoveryRig> open(FakeProcessProbe probe) async {
    final rig = RecoveryRig(store, probe, [replyStep('ok')]);
    rig.session = await rig.runtime.loadSession(
      sessionId,
      const SessionHostPorts(),
    );
    return rig;
  }

  String? recoveryOf() =>
      jobLinesOf(store.textOf(sessionId)!).last['recovery'] as String?;

  test('protectedTarget: исход unknown, перепроверки нет, job.kill_failed '
      'нет, в уведомлении нет pid', () async {
    final probe = FakeProcessProbe(answer: TreeTermination.protectedTarget)
      ..alive[4242] = startedAt;

    final rig = await open(probe);
    await rig.session.prompt([const TextContent('go')]);

    expect(probe.terminated, [4242]);
    expect(probe.isAliveCalls, [
      4242,
    ], reason: 'только проверка до завершения, перепроверки нет');
    expect(probe.startTimeCalls, [4242]);
    expect(recoveryOf(), 'unknown');
    expect(rig.logger.eventsOf('job.kill_failed'), isEmpty);
    final notice = _notices(rig.contexts[0]).single;
    expect(notice, isNot(contains('pid')));
    expect(notice, isNot(contains('It may still be running')));
    expect(notice, isNot(contains('terminated during recovery')));
    final recovery = rig.logger.eventsOf('job.recovery').single;
    expect(recovery.fields['action'], 'unknown');
    expect(recovery.fields.toString(), isNot(contains('4242')));
  });

  test('attempted: перепроверка идёт и подтверждает остановку — killed '
      '(для сравнения с protectedTarget)', () async {
    final probe = FakeProcessProbe(answer: TreeTermination.attempted)
      ..alive[4242] = startedAt;

    final rig = await open(probe);

    expect(probe.isAliveCalls, [4242, 4242]);
    expect(recoveryOf(), 'killed');
    expect(rig.logger.eventsOf('job.kill_failed'), isEmpty);
  });
}

/// Тексты уведомлений `<job-notice` в запросе к модели [context].
List<String> _notices(LlmContext context) => [
  for (final m in context.messages.whereType<UserMessage>())
    for (final b in m.content.whereType<TextContent>())
      if (b.text.startsWith('<job-notice')) b.text,
];
