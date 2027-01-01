import 'package:codelab_agent_core/src/loop/agent.dart';
import 'package:codelab_agent_core/src/runtime/session_job_notices.dart';
import 'package:test/test.dart';

import '../loop/loop_harness.dart' show LoopHarness, script;
import 'job_session_rig.dart';

/// Возврат уведомления, которое ход взял, но не записал (design.md change
/// `add-background-jobs`, D8).
///
/// Почему напрямую, а не через `prompt()`: цикл пишет уведомления раньше
/// проверок отмены, и обрыв между «взято» и «записано» через сессию
/// воспроизводимо не вызвать. Остальная доставка — в `job_notice_test.dart`.
void main() {
  test('взятое второй раз не отдаётся, а не записанное ходом после возврата '
      'снова ждёт следующего хода', () async {
    final rig = JobRig(steps: [bgStep('npm run dev'), textStep('started')]);
    await rig.open();
    await rig.run('go');
    await rig.env.processes.single.exit(exitCode: 1);
    await pumpEventQueue(times: 30);
    final harness = await LoopHarness.create(llm: script(const []));
    final notices = SessionJobNotices(
      jobs: rig.jobs!,
      agent: Agent(config: harness.config(), systemPrompt: '', tools: const []),
      clock: rig.clock,
      isClosed: () => false,
    );
    addTearDown(notices.stop);

    final leading = notices.takeLeading();
    expect(leading, hasLength(1));
    expect(notices.takeLeading(), isEmpty, reason: 'already handed over');

    notices.releaseUndelivered(leading);

    expect(notices.takeLeading(), hasLength(1), reason: 'nothing is lost');
  });
}
